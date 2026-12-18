import Foundation
let t = Date(timeIntervalSince1970: 1799996400)
let rates = [0.53, 0.7546, 0.8, 1.0, 1.25, 2.35]
var histories = 0
for k in 0..<150 {
    let rate = Double(1 + k%12)
    let base = 1250.0
    var b = MeterBook()
    let m = MeterProfile(name:"TEMP-SHOP",price:rates[k%6])
    b = b.withProfile(m)!
    b.readings = [.init(floor:.two,date:t,balance:80),
                  .init(floor:m.id,date:t.addingTimeInterval(-86400),balance:base+24*rate),
                  .init(floor:m.id,date:t,balance:base)]
    var total = 0.0
    for h in 1...6 {
        let d = t.addingTimeInterval(3600 * Double(h))
        let p = rates[(h+k)%6]
        b = b.withProfile(.init(id:m.id,name:m.name,price:p))!
        let cash = Double((h+k)*11) / 10.0
        var credit = Recharge.payment(floor:m.id,date:d,amount:cash,actual:nil,price:p,note:"DO-NOT-EXPORT")
        total += cash/p
        if h%2==1 {
            b = b.recording(.init(floor:m.id,date:d,amount:nil,addedKWh:nil,markerPrice:p))
            credit.id = b.incompletePayment(m.id)!.id
        }
        b = b.recording(credit).recording(credit)
        let f = MeterMath.forecast(book:b,floor:m.id,now:d)
        precondition(abs(f.estimatedBalance! - (base + total - Double(h)*rate)) < 1e-7)
        precondition(b.recharges.count == h && !f.pendingAfterPayment)
        precondition(PowerNotice.plan(book:b,now:d).contains { $0.floor == .two && $0.repeats && $0.delay == 3600 })
        histories += 1
    }
    let closing = t.addingTimeInterval(86400)
    b.readings.append(.init(floor:m.id,date:closing,balance:base+total-rate*24))
    let restored = try JSONDecoder().decode(MeterBook.self,from:JSONEncoder().encode(b))
    precondition(restored == b && restored.validated())
    let f = MeterMath.forecast(book:restored,floor:m.id,now:closing)
    precondition(f.credited == 0 && abs(f.rate!.daily - rate*24)<1e-7)
    let plain = try DiagnosticReport(book:b,trail:DiagnosticTrail(),metadata:[:],details:false,now:closing).encoded()
    let json = String(decoding:plain,as:UTF8.self)
    precondition(!json.contains("TEMP-SHOP") && !json.contains("DO-NOT-EXPORT") && !json.contains(m.id.rawValue))
}
print("QA histories=\(histories) credit updates, 150 backup restores and 150 private reports OK")
for count in 2...20 {
    var b=MeterBook()
    if count > 2 { for i in 2..<count { b=b.withProfile(.init(name:"M-\(i)",price:0.9))! } }
    for id in b.floors {
        b.readings.append(.init(floor:id,date:t,balance:52))
    }
    let notices=PowerNotice.scheduled(PowerNotice.plan(book:b,now:t),limit:63)
    precondition(Set(notices.map(\.id)).count == notices.count)
    precondition(notices.filter { $0.delay == 3600 && $0.repeats }.count == count)
}
print("QA simultaneous urgent alerts for 2 through 20 meters OK")
