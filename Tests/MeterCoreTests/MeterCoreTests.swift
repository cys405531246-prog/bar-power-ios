import XCTest
@testable import MeterCore

final class MeterCoreTests: XCTestCase {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    func testConsumptionAndForecast() {
        var b = MeterBook()
        b.readings = [
            .init(floor: .one, date: t, balance: 500),
            .init(floor: .one, date: t.addingTimeInterval(86400), balance: 400)
        ]
        let f = MeterMath.forecast(book: b, floor: .one, now: t.addingTimeInterval(86400 * 2))
        XCTAssertEqual(f.rate?.daily ?? -1, 100, accuracy: 0.001)
        XCTAssertEqual(f.estimatedBalance ?? -1, 300, accuracy: 0.001)
        XCTAssertEqual(f.daysLeft ?? -1, 3, accuracy: 0.001)
        XCTAssertEqual(f.level, .warning)
        XCTAssertEqual(MeterMath.forecast(book: b, floor: .two, now: t).level, .unknown)
    }
    func testRechargeAndPaidSuppression() {
        var b = MeterBook()
        let after = t.addingTimeInterval(86400)
        b.readings = [.init(floor: .two, date: t, balance: 80),
                      .init(floor: .two, date: after, balance: 250)]
        b.recharges = [.init(floor: .two, date: t.addingTimeInterval(3600), amount: 200, addedKWh: 250)]
        XCTAssertEqual(MeterMath.intervals(book: b, floor: .two).first?.used ?? -1, 80, accuracy: 0.001)
        b.recharges.append(.init(floor: .two, date: after.addingTimeInterval(3600), amount: nil, addedKWh: nil))
        let f = MeterMath.forecast(book: b, floor: .two, now: after.addingTimeInterval(7200))
        XCTAssertEqual(f.level, .awaitingReading)
        XCTAssertNil(f.shownBalance)
    }
    func testUnreportedRechargeNotNegative() {
        var b = MeterBook()
        b.readings = [.init(floor: .one, date: t, balance: 50),
                      .init(floor: .one, date: t.addingTimeInterval(86400), balance: 800)]
        XCTAssertTrue(MeterMath.intervals(book: b, floor: .one).isEmpty)
    }
    func testUrgentFromMeasuredBalanceAndThreshold() {
        var b = MeterBook()
        b.readings = [.init(floor: .one, date: t, balance: 85)]
        let f = MeterMath.forecast(book: b, floor: .one, now: t)
        XCTAssertEqual(f.level, .urgent)
        XCTAssertNil(f.rate)
        XCTAssertEqual(f.shownBalance, 85)
    }
    func testBusinessHoursAcrossMidnight() {
        let settings = MeterSettings()
        let cal = settings.businessCalendar
        let start = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 19))!
        let end = start.addingTimeInterval(8 * 3600)
        XCTAssertEqual(MeterMath.operatingHours(from: start, to: end, settings: settings), 7, accuracy: 0.001)
    }
    func testParserAndValidation() {
        XCTAssertEqual(AmountParser.value("0456.78"), 456.78)
        XCTAssertNil(AmountParser.value("-1"))
        XCTAssertNil(AmountParser.value("NaN"))
        XCTAssertTrue(MeterBook().validated())
    }
}

extension MeterCoreTests {
    func testHourlyActionsStayIndependentAfterPayment() {
        var b = MeterBook()
        b.readings = [.init(floor: .one, date: t, balance: 70), .init(floor: .two, date: t, balance: 100)]
        let initial = PowerNotice.plan(book:b,now:t)
        XCTAssertEqual(initial.filter { $0.repeats && $0.delay == 3600 }.count,2)
        let paid = t.addingTimeInterval(60)
        b.recharges = [.init(floor: .one,date:paid,amount:nil,addedKWh:nil)]
        let updated = PowerNotice.plan(book:b,now:paid)
        XCTAssertFalse(updated.contains { $0.floor == .one && $0.allowsPayment })
        XCTAssertTrue(updated.contains { $0.floor == .one && $0.kind == .afterPayment && $0.delay == 86400 })
        XCTAssertTrue(updated.contains { $0.floor == .two && $0.repeats && $0.delay == 3600 })
        b.readings.append(.init(floor:.one,date:paid.addingTimeInterval(60),balance:500))
        XCTAssertEqual(MeterMath.forecast(book:b,floor:.one,now:paid.addingTimeInterval(60)).level, .normal)
        XCTAssertTrue(MeterMath.intervals(book:b,floor:.one).isEmpty)
        b.settings.notificationEnabled = false
        XCTAssertTrue(PowerNotice.plan(book:b,now:paid).isEmpty)
    }

    func testFutureScheduleBudgetAndFirstTrigger() {
        var b = MeterBook()
        for floor in b.floors {
            b.readings += [.init(floor:floor,date:t.addingTimeInterval(-86400),balance:550),
                           .init(floor:floor,date:t,balance:450)]
        }
        let notices = PowerNotice.plan(book:b,now:t)
        XCTAssertLessThanOrEqual(notices.count,62)
        XCTAssertEqual(Set(notices.map(\.id)).count,notices.count)
        for floor in b.floors {
            let future = notices.filter { $0.floor == floor && $0.kind == .futureUrgent }
            XCTAssertEqual(future.count,28)
            XCTAssertEqual(future.first?.delay ?? -1,84*3600,accuracy:0.01)
            XCTAssertEqual(future.last?.delay ?? -1,111*3600,accuracy:0.01)
            XCTAssertEqual(notices.first { $0.floor == floor && $0.kind == .futureWarning }?.delay ?? -1,36*3600,accuracy:0.01)
        }
    }

    func testMixedOvernightIntervalsAndThresholdTiming() {
        var b = MeterBook()
        let start = b.settings.businessCalendar.date(from: DateComponents(year:2026,month:1,day:1,hour:19))!
        // Seven hours open at 10 kWh/h; one hour of cleanup at 1 kWh/h.
        b.readings = [.init(floor:.one,date:start,balance:307),
                      .init(floor:.one,date:start.addingTimeInterval(8*3600),balance:236),
                      .init(floor:.one,date:start.addingTimeInterval(24*3600),balance:220)]
        let now = start.addingTimeInterval(24*3600)
        let f = MeterMath.forecast(book:b,floor:.one,now:now)
        XCTAssertEqual(f.rate?.operatingHourly ?? -1,10,accuracy:0.0001)
        XCTAssertEqual(f.rate?.closedHourly ?? -1,1,accuracy:0.0001)
        XCTAssertEqual(f.rate?.daily ?? -1,87,accuracy:0.0001)
        XCTAssertEqual(f.rate?.hoursToUse(20,from:now) ?? -1,2,accuracy:0.001)
        XCTAssertEqual(f.rate?.hoursToUse(74,from:now) ?? -1,11,accuracy:0.001)
        XCTAssertEqual(MeterMath.hoursUntilThreshold(forecast:f,kWh:200,days:0) ?? -1,2,accuracy:0.001)
    }

    func testAgingEstimateCannotRevertToStaleHighBalance() {
        var b=MeterBook()
        b.readings=[.init(floor:.two,date:t, balance:510),.init(floor:.two,date:t.addingTimeInterval(86400), balance:480)]
        let f=MeterMath.forecast(book:b,floor:.two,now:t.addingTimeInterval(17*86400))
        XCTAssertEqual(f.shownBalance,0)
        XCTAssertEqual(f.level,.urgent)
    }

    func testOneReadingDoesNotInventConsumption() {
        var b=MeterBook()
        b.readings=[.init(floor:.one,date:t,balance:900)]
        let f=MeterMath.forecast(book:b,floor:.one,now:t.addingTimeInterval(172800))
        XCTAssertNil(f.estimatedBalance)
        XCTAssertNil(f.daysLeft)
        XCTAssertEqual(PowerNotice.plan(book:b,now:t).map(\.kind),[.update])
        XCTAssertNil(AmountParser.value("1e3"))
    }
}

extension MeterCoreTests {
    func testLegacyJSONAndNamedMeterRoundTrip() throws {
        let old = """
        {"settings":{"pricePerKWh":0.92,"warningKWh":200,"warningDays":3,"urgentKWh":100,"urgentDays":1,"staleHours":72,"openHour":19,"closeHour":2,"notificationEnabled":true,"timeZoneIdentifier":"Asia/Shanghai"},"readings":[{"id":"\(UUID().uuidString)","floor":"one","date":123456789,"balance":990,"source":"photo"}],"recharges":[]}
        """
        var b = try JSONDecoder().decode(MeterBook.self,from:Data(old.utf8))
        XCTAssertTrue(b.validated())
        XCTAssertEqual(b.floors,[.one,.two])
        XCTAssertEqual(b.settings.price(.two),0.92)
        var third = MeterProfile(name:"南门店",price:1.2)
        b = try XCTUnwrap(b.withProfile(third))
        XCTAssertNil(b.withProfile(.init(name:" 南门店 ",price:1)))
        XCTAssertNil(b.withProfile(.init(name:"零",price:0)))
        b.readings.append(.init(floor:third.id,date:t,balance:88))
        third.name = "东门"
        b = try XCTUnwrap(b.withProfile(third))
        XCTAssertEqual(b.settings.name(third.id),"东门")
        XCTAssertEqual(b.lastReading(third.id)?.balance,88)
        XCTAssertEqual(b.lastReading(.one)?.balance,990)
        let restored = try JSONDecoder().decode(MeterBook.self,from:JSONEncoder().encode(b))
        XCTAssertEqual(restored,b)
        XCTAssertTrue(PowerNotice.plan(book:restored,now:t).contains { $0.floor == third.id && $0.repeats && $0.delay == 3600 })
    }
    func testIndependentImageAndLateResults() throws {
        var session = EntrySession<String>()
        let first = session.begin(.one,at:t)
        XCTAssertTrue(session.attach("A",to:.one,token:first))
        XCTAssertNil(session[.two].photo)
        let stale = session.begin(.two,at:t)
        let current = session.begin(.two,at:t.addingTimeInterval(30))
        XCTAssertFalse(session.attach("stale",to:.two,token:stale))
        XCTAssertTrue(session.attach("B",to:.two,token:current))
        session.finish(.two,token:current,values:["234.56"])
        XCTAssertNil(session.records([.one,.two]))
        session.finish(.one,token:first,values:["789.01"])
        session.finish(.two,token:stale,values:["9999"])
        let readings = try XCTUnwrap(session.records([.one,.two]))
        XCTAssertEqual(readings.map(\.balance),[789.01,234.56])
        XCTAssertEqual(readings.map(\.date),[t,t.addingTimeInterval(30)])
        XCTAssertEqual(session[.one].photo,"A")
        XCTAssertEqual(session[.two].photo,"B")
        session[.one] = EntryDraft()
        XCTAssertEqual(session.records([.one,.two])?.map(\.floor),[.two])
    }
    func testCashForecastAndRepricingWithoutArtificialReadings() throws {
        var b = MeterBook()
        b = try XCTUnwrap(b.withProfile(.init(id:.two,name:"西厅",price:1.25)))
        for floor in b.floors {
            b.readings += [.init(floor:floor,date:t.addingTimeInterval(-86400),balance:140),
                           .init(floor:floor,date:t,balance:92)]
        }
        let paid = t.addingTimeInterval(3600)
        for floor in b.floors {
            b = b.recording(.payment(floor:floor,date:paid,amount:400,actual:nil,price:b.settings.price(floor)))
        }
        XCTAssertEqual(b.readings.count,4)
        XCTAssertEqual(b.lastRecharge(.one)?.addedKWh,500)
        XCTAssertEqual(b.lastRecharge(.two)?.addedKWh,320)
        b = try XCTUnwrap(b.withProfile(.init(id:.one,name:"前台",price:1.5)))
        XCTAssertEqual(b.lastRecharge(.one)?.conversionPrice,0.8)
        let now = t.addingTimeInterval(6*3600)
        let west = MeterMath.forecast(book:b,floor:.two,now:now)
        XCTAssertEqual(west.estimatedBalance,400)
        XCTAssertEqual(west.level,.normal)
        XCTAssertEqual(west.daysLeft ?? 0,400.0/48.0,accuracy:0.001)
        XCTAssertEqual(MeterMath.forecast(book:b,floor:.one,now:now).estimatedBalance,580)
        XCTAssertFalse(PowerNotice.plan(book:b,now:now).contains { $0.kind == .urgent })
        let second = now.addingTimeInterval(3600)
        b = b.recording(.payment(floor:.two,date:second,amount:400,actual:301,price:1.25))
        XCTAssertEqual(MeterMath.forecast(book:b,floor:.two,now:second).estimatedBalance,699)
        b.readings.append(.init(floor:.two,date:t.addingTimeInterval(86400),balance:665))
        XCTAssertEqual(MeterMath.intervals(book:b,floor:.two).last?.used,48)
        XCTAssertEqual(MeterMath.forecast(book:b,floor:.two,now:t.addingTimeInterval(86400)).credited,0)
        XCTAssertEqual(MeterMath.forecast(book:b,floor:.two,now:now).estimatedBalance,400)
    }
    func testUnknownPaymentIsResolvableWithoutDoubleCounting() throws {
        var b = MeterBook()
        b.readings = [.init(floor:.one,date:t,balance:40)]
        let d = t.addingTimeInterval(7200)
        let unknown = Recharge(floor:.one,date:d,amount:nil,addedKWh:nil)
        b = b.recording(unknown)
        XCTAssertTrue(b.pendingReadingAfterPayment(.one))
        var fixed = Recharge.payment(floor:.one,date:d,amount:100,actual:nil,price:0.8)
        fixed.id = unknown.id
        b = b.recording(fixed)
        XCTAssertEqual(b.recharges.count,1)
        let f = MeterMath.forecast(book:b,floor:.one,now:d)
        XCTAssertNil(f.estimatedBalance)
        XCTAssertEqual(f.unadjustedTotal,165)
        XCTAssertNil(f.daysLeft)
        XCTAssertEqual(f.level,.warning)
        XCTAssertNil(Recharge.payment(floor:.one,date:d,amount:100,actual:nil,price:0).addedKWh)
        b = b.recording(fixed,measuredBalance:154)
        XCTAssertEqual(MeterMath.forecast(book:b,floor:.one,now:d).shownBalance,154)
        XCTAssertEqual(MeterMath.intervals(book:b,floor:.one).first?.used,11)
    }
    func testManyMetersHaveFairPrebookingAndCosts() throws {
        var b = MeterBook()
        for i in 1...4 { b = try XCTUnwrap(b.withProfile(.init(name:"表\(i)",price:Double(i)))) }
        let now = b.settings.businessCalendar.date(from:DateComponents(year:2026,month:12,day:12,hour:12))!
        for meter in b.floors {
            b.readings += [.init(floor:meter,date:now.addingTimeInterval(-86400),balance:600),
                           .init(floor:meter,date:now,balance:500)]
        }
        let plan = PowerNotice.plan(book:b,now:now)
        let budget = PowerNotice.scheduled(plan,limit:63)
        XCTAssertEqual(budget.count,63)
        for m in b.floors {
            XCTAssertTrue(budget.contains { $0.floor == m && $0.key == "futureUrgent.0" })
        }
        XCTAssertEqual(MeterMath.monthlyCost(book:b,floors:b.floors,now:now),1160,accuracy:0.001)
        b.settings.quietWhenForecasting = true
        XCTAssertFalse(PowerNotice.plan(book:b,now:now).contains { $0.kind == .update })
        b.readings.append(.init(floor:.one,date:now.addingTimeInterval(90),balance:70))
        let short = PowerNotice.scheduled(PowerNotice.plan(book:b,now:now.addingTimeInterval(90)),limit:1)
        XCTAssertEqual(short.first?.key,"urgentHourly")
    }
}

extension MeterCoreTests {
    func testPastedMoneyAndAmbiguousGroupings() {
        for str in ["1,000","1，000","￥1,000.00","¥ 1,000 元","1000"] {
            XCTAssertEqual(AmountParser.money(str),1000)
        }
        XCTAssertEqual(AmountParser.value("2,345.67"),2345.67)
        XCTAssertEqual(AmountParser.money("1,250.05"),1250.05)
        XCTAssertEqual(AmountParser.price("0,8"),0.8)
        XCTAssertEqual(AmountParser.price("0.8389"),0.8389)
        XCTAssertNil(AmountParser.price("1,000"))
        for str in ["1,2,3","1.000,00","1,000,00","-1,000","1.234","1.1.2","1,20.33","0,000.99"] {
            XCTAssertNil(AmountParser.money(str))
        }
    }

    func testNotificationMarkerCompletedOnceFromDashboard() throws {
        var b=MeterBook()
        b.readings=[.init(floor:.one,date:t.addingTimeInterval(-86400),balance:168),
                    .init(floor:.one,date:t,balance:72),.init(floor:.two,date:t,balance:90)]
        let d=t.addingTimeInterval(3600)
        let tag=b.alertSource(.one)
        XCTAssertTrue(b.canAcknowledge(.one,source:tag,now:d))
        b=b.recording(.init(floor:.one,date:d,amount:nil,addedKWh:nil,markerPrice:0.8))
        XCTAssertFalse(b.canAcknowledge(.one,source:tag,now:d))
        let pending=try XCTUnwrap(b.incompletePayment(.one))
        XCTAssertNil(b.incompletePayment(.two))
        b=try XCTUnwrap(b.withProfile(.init(id:.one,name:"Primary",price:1.2)))
        var payment=Recharge.payment(floor:pending.floor,date:pending.date,amount:400,actual:nil,
                                      price:pending.markerPrice ?? b.settings.price(.one))
        payment.id=pending.id
        b=b.recording(payment).recording(payment)
        XCTAssertEqual(b.recharges.count,1)
        XCTAssertNil(b.incompletePayment(.one))
        XCTAssertEqual(MeterMath.forecast(book:b,floor:.one,now:d).shownBalance,568)
        XCTAssertEqual(MeterMath.forecast(book:b,floor:.one,now:d.addingTimeInterval(21600)).shownBalance,544)
        let q=PowerNotice.plan(book:b,now:d)
        XCTAssertTrue(q.contains { $0.kind == .futureUrgent && $0.floor == .one })
        XCTAssertTrue(q.contains { $0.kind == .urgent && $0.repeats && $0.floor == .two })
        XCTAssertFalse(q.contains { $0.kind == .afterPayment })
    }

    func testLegacyMarkerAndCashNotMergedWithoutConfirmation() {
        var b=MeterBook()
        b.readings=[.init(floor:.one,date:t,balance:70)]
        let marker = Recharge(floor:.one,date:t.addingTimeInterval(2),amount:nil,addedKWh:nil)
        let paid=Recharge.payment(floor:.one,date:t.addingTimeInterval(10),amount:50,actual:nil,price:1)
        b=b.recording(marker).recording(paid)
        XCTAssertEqual(b.possibleDuplicate(marker)?.id,paid.id)
        XCTAssertEqual(b.recharges.count,2)
        XCTAssertEqual(b.incompletePayment(.one)?.id,marker.id)
        XCTAssertNil(b.possibleDuplicate(paid))
        b.recharges.removeAll { $0.id == marker.id }
        XCTAssertFalse(b.pendingReadingAfterPayment(.one))
        XCTAssertEqual(MeterMath.forecast(book:b,floor:.one,now:paid.date).shownBalance,120)
    }

    func testSameInstantPaymentAndBalanceOrder() {
        var b=MeterBook()
        b.readings=[.init(floor:.one,date:t.addingTimeInterval(-86400),balance:168),
                    .init(floor:.one,date:t,balance:72,source:.photo)]
        let charge=Recharge.payment(floor:.one,date:t,amount:400,actual:nil,price:0.8)
        let cash=b.recording(charge)
        XCTAssertEqual(MeterMath.forecast(book:cash,floor:.one,now:t).shownBalance,572)
        XCTAssertEqual(MeterMath.rate(book:cash,floor:.one,now:t)?.daily,96)
        let actual=cash.recording(charge,measuredBalance:572).recording(charge,measuredBalance:572)
        XCTAssertEqual(actual.readings.count,3)
        XCTAssertEqual(MeterMath.forecast(book:actual,floor:.one,now:t).shownBalance,572)
        XCTAssertEqual(MeterMath.rate(book:actual,floor:.one,now:t)?.daily,96)
        var following=cash
        following.readings.append(.init(floor:.one,date:t.addingTimeInterval(86400),balance:476))
        XCTAssertEqual(MeterMath.intervals(book:following,floor:.one).map(\.used),[96,96])
    }

    func testEditedReadingInvalidatesExistingAlert() {
        var b=MeterBook()
        b.readings=[.init(floor:.one,date:t,balance:55)]
        let old=b.alertSource(.one)
        b.readings[0].balance=87
        XCTAssertFalse(b.canAcknowledge(.one,source:old,now:t))
        XCTAssertTrue(b.canAcknowledge(.one,source:b.alertSource(.one),now:t))
        b.readings[0].balance=890
        XCTAssertFalse(b.canAcknowledge(.one,source:b.alertSource(.one),now:t))
    }

    func testNoDailyOverlapAfterEscalation() {
        var b=MeterBook()
        b.readings=[.init(floor:.one,date:t.addingTimeInterval(-86400),balance:250),
                    .init(floor:.one,date:t,balance:200)]
        let plan=PowerNotice.plan(book:b,now:t)
        let daily=plan.filter { $0.kind == .warning || $0.kind == .futureWarning }
        XCTAssertEqual(daily.count,2)
        XCTAssertTrue(daily.allSatisfy { !$0.repeats && $0.delay < 48*3600 })
        XCTAssertEqual(plan.first { $0.kind == .futureUrgent }?.delay,48*3600)
        XCTAssertFalse(plan.contains { $0.kind == .update })
    }

    func testRedactedAndDetailedDiagnostics() throws {
        var b=MeterBook()
        b=try XCTUnwrap(b.withProfile(.init(id:.one,name:"NEVER_PRINT_TEST_STORE",price:0.8375)))
        b.readings=[.init(floor:.one,date:t,balance:9834.12)]
        let c=Recharge.payment(floor:.one,date:t.addingTimeInterval(300),amount:7385.25,actual:nil,price:0.8375,note:"NEVER_PRINT_NOTE")
        b=b.recording(c)
        var trail=DiagnosticTrail()
        for i in 0..<300 { trail.record("photo.selected",meter:.one,count:i,at:t) }
        XCTAssertEqual(trail.events.count,240)
        XCTAssertEqual(trail.events.first?.count,60)
        for detailed in [false,true] {
            let report=DiagnosticReport(book:b,trail:trail,metadata:["version":"test"],details:detailed,now:t.addingTimeInterval(600))
            let data=try report.encoded()
            let text=String(decoding:data,as:UTF8.self)
            let object=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
            XCTAssertEqual(object["ledger"] != nil,detailed)
            XCTAssertTrue(text.contains("meter-1"))
            for s in ["NEVER_PRINT",c.id.uuidString,b.readings[0].id.uuidString] { XCTAssertFalse(text.contains(s)) }
            for s in ["7385.25","9834.12","0.8375"] { XCTAssertEqual(text.contains(s),detailed) }
            XCTAssertThrowsError(try JSONDecoder().decode(MeterBook.self,from:data))
        }
    }
}
