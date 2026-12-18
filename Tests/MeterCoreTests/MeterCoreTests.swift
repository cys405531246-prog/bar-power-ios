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
        for floor in MeterFloor.allCases {
            b.readings += [.init(floor:floor,date:t.addingTimeInterval(-86400),balance:550),
                           .init(floor:floor,date:t,balance:450)]
        }
        let notices = PowerNotice.plan(book:b,now:t)
        XCTAssertLessThanOrEqual(notices.count,62)
        XCTAssertEqual(Set(notices.map(\.id)).count,notices.count)
        for floor in MeterFloor.allCases {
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
