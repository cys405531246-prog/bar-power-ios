import Foundation

let now = Date(timeIntervalSince1970:1800000000)
func show(_ label: String, _ b: MeterBook, _ f: MeterFloor = .one, at when: Date = now) {
    let forecast = MeterMath.forecast(book:b,floor:f,now:when)
    let q = PowerNotice.scheduled(PowerNotice.plan(book:b,now:when),limit:64).filter { $0.floor == f }
    let future = q.filter { $0.kind == .futureUrgent }
    let other = q.filter { $0.kind != .futureUrgent }
    print("QA",label,"balance",forecast.shownBalance ?? -1,"daily",forecast.rate?.daily ?? -1,"state",forecast.level,"paymentRecords",b.topUps(f).count,"prebook",future.count,"triggers",other.map { [$0.key,String($0.delay/3600),String($0.repeats)] })
}
var baseline = MeterBook()
baseline.readings=[.init(floor:.one,date:now.addingTimeInterval(-86400),balance:168),.init(floor:.one,date:now,balance:72),.init(floor:.two,date:now,balance:90)]
show("urgent",baseline)
let paidTime=now.addingTimeInterval(3600)
let cash=Recharge.payment(floor:.one,date:paidTime,amount:400,actual:nil,price:0.8)
let cashOnly=baseline.recording(cash)
show("cash-only",cashOnly,at:paidTime)
show("untouched-second",cashOnly,.two,at:paidTime)
show("cash-after-6h",cashOnly,at:paidTime.addingTimeInterval(21600))
let marker=Recharge(floor:.one,date:now.addingTimeInterval(300),amount:nil,addedKWh:nil)
let marked=baseline.recording(marker)
let double=marked.recording(cash)
show("mark-then-home-cash",double,at:paidTime)
var matched=cash
matched.id=marker.id
show("mark-then-complete",marked.recording(matched),at:paidTime)
show("mark-then-home-day-10",double,at:paidTime.addingTimeInterval(864000))
let same=Recharge.payment(floor:.one,date:now,amount:400,actual:nil,price:0.8)
show("same-time",baseline.recording(same))
let offset=Recharge.payment(floor:.one,date:now.addingTimeInterval(1),amount:400,actual:nil,price:0.8)
show("one-second-later",baseline.recording(offset),at:now.addingTimeInterval(1))
for str in ["1,000","1,000.00","1,250","1250","0,8","1，000"] {
    print("QA parse",str,AmountParser.value(str) ?? -1)
}
var b=MeterBook()
let third=MeterProfile(name:"Shop C",price:1.36)
b=b.withProfile(third)!
for id in b.floors {
    b.readings += [.init(floor:id,date:now.addingTimeInterval(-86400),balance:540),.init(floor:id,date:now,balance:480)]
}
for (idx,id) in b.floors.enumerated(){show("three-\(idx)",b,id)}
var first=MeterBook()
first.readings=[.init(floor:.one,date:now,balance:500)]
show("stale",first)
var raised=MeterBook()
raised.readings=[.init(floor:.one,date:now.addingTimeInterval(-86400),balance:760),.init(floor:.one,date:now,balance:660)]
print("QA costs",MeterMath.monthlyCost(book:raised,floors:[.one],now:now),MeterMath.monthlyCost(book:raised.withProfile(.init(id:.one,name:"A",price:1.4))!,floors:[.one],now:now))
var threshold=MeterBook()
threshold.readings=[.init(floor:.one,date:now.addingTimeInterval(-86400),balance:240),.init(floor:.one,date:now,balance:180)]
show("warning-48h",threshold)
var session=EntrySession<Int>()
for t in 1...100 {
    let a=session.begin(.one,at:now)
    let b=session.begin(.two,at:now)
    let c=session.begin(.one,at:now)
    _=session.attach(t,to:.one,token:a)
    _=session.attach(t+1,to:.one,token:c)
    _=session.attach(t+2,to:.two,token:b)
    session.finish(.two,token:b,values:["123"])
    session.finish(.one,token:c,values:["456"])
    session.finish(.one,token:a,values:["789"])
    precondition(session[.one].photo==t+1 && session[.two].photo==t+2)
    precondition(session.records([.one,.two])!.map(\.balance)==[456.0,123.0])
}
print("QA interleaved-photo 100 cycles OK")
