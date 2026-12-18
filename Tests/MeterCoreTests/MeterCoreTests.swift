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
