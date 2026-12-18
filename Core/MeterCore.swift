import Foundation

enum MeterFloor: String, Codable, CaseIterable, Identifiable {
    case one, two
    var id: String { rawValue }
    var name: String { self == .one ? "一楼" : "二楼" }
}

enum ReadingSource: String, Codable {
    case manual, photo, recharge
    var label: String {
        switch self {
        case .manual: return "手动"
        case .photo: return "拍照识别"
        case .recharge: return "缴费后抄表"
        }
    }
}

struct MeterReading: Codable, Identifiable, Equatable {
    var id = UUID()
    var floor: MeterFloor
    var date: Date
    var balance: Double
    var source: ReadingSource = .manual
}

struct Recharge: Codable, Identifiable, Equatable {
    var id = UUID()
    var floor: MeterFloor
    var date: Date
    var amount: Double?
    var addedKWh: Double?
    var note: String = ""
}

struct MeterSettings: Codable, Equatable {
    var pricePerKWh = 0.8
    var warningKWh = 200.0
    var warningDays = 3.0
    var urgentKWh = 100.0
    var urgentDays = 1.0
    var staleHours = 72.0
    var notificationEnabled = true
    var openHour = 19
    var closeHour = 2
    var timeZoneIdentifier = "Asia/Shanghai"

    var businessCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .current
        return calendar
    }
    var operatingHoursPerDay: Double {
        let hours = (closeHour - openHour + 24) % 24
        return Double(hours == 0 ? 24 : hours)
    }
    func isOperating(at date: Date) -> Bool {
        let h = businessCalendar.component(.hour, from: date)
        if openHour == closeHour { return true }
        if openHour < closeHour { return h >= openHour && h < closeHour }
        return h >= openHour || h < closeHour
    }
}

struct MeterBook: Codable, Equatable {
    var readings: [MeterReading] = []
    var recharges: [Recharge] = []
    var settings = MeterSettings()

    func reads(_ floor: MeterFloor) -> [MeterReading] {
        readings.filter { $0.floor == floor }.sorted { $0.date < $1.date }
    }
    func topUps(_ floor: MeterFloor) -> [Recharge] {
        recharges.filter { $0.floor == floor }.sorted { $0.date < $1.date }
    }
    func lastReading(_ floor: MeterFloor) -> MeterReading? { reads(floor).last }
    func lastRecharge(_ floor: MeterFloor) -> Recharge? { topUps(floor).last }

    func pendingReadingAfterPayment(_ floor: MeterFloor) -> Bool {
        guard let paid = lastRecharge(floor) else { return false }
        guard let read = lastReading(floor) else { return true }
        return paid.date > read.date
    }

    func validated() -> Bool {
        let s = settings
        return readings.allSatisfy { $0.balance.isFinite && $0.balance >= 0 && $0.balance <= 1_000_000 } &&
            recharges.allSatisfy {
                ($0.amount.map { $0.isFinite && $0 >= 0 } ?? true) &&
                ($0.addedKWh.map { $0.isFinite && $0 >= 0 } ?? true)
            } &&
            [s.pricePerKWh, s.warningKWh, s.warningDays, s.urgentKWh, s.urgentDays, s.staleHours].allSatisfy { $0.isFinite && $0 >= 0 } &&
            s.warningKWh >= s.urgentKWh && s.warningDays >= s.urgentDays &&
            s.staleHours >= 1 && (0...23).contains(s.openHour) && (0...23).contains(s.closeHour) &&
            Set(readings.map(\.id)).count == readings.count && Set(recharges.map(\.id)).count == recharges.count
    }
}

struct PowerInterval: Identifiable, Equatable {
    var id: UUID { end.id }
    let start: MeterReading
    let end: MeterReading
    let used: Double
    let hours: Double
    let operatingHours: Double
    var closedHours: Double { max(0, hours - operatingHours) }
}

struct UsageRate: Equatable {
    let averageHourly: Double
    let operatingHourly: Double?
    let closedHourly: Double?
    let sampleHours: Double
    let sampleCount: Int
    let settings: MeterSettings

    var split: Bool { operatingHourly != nil && closedHourly != nil }
    var daily: Double {
        guard let op = operatingHourly, let closed = closedHourly else { return averageHourly * 24 }
        let hours = settings.operatingHoursPerDay
        return op * hours + closed * (24 - hours)
    }
    var tentative: Bool { sampleHours < 24 && !split }

    // A day is a full business cycle. Solve the final partial day using
    // opening hours rather than spreading the entire load evenly.
    func hoursToUse(_ amount: Double, from date: Date) -> Double {
        guard amount > 0, daily > 0 else { return 0 }
        if !split { return amount / daily * 24 }
        let cycles = max(0, ceil(amount / daily) - 1)
        let left = amount - cycles * daily
        var low = 0.0, high = 24.0
        for _ in 0..<19 {
            let mid = (low + high) / 2
            let cost = energy(from: date, to: date.addingTimeInterval(mid * 3600))
            if cost + 1e-8 >= left { high = mid } else { low = mid }
        }
        return cycles * 24 + high
    }

    func energy(from start: Date, to end: Date) -> Double {
        guard end > start else { return 0 }
        let hrs = end.timeIntervalSince(start) / 3600
        guard let op = operatingHourly, let closed = closedHourly else { return averageHourly * hrs }
        // Integrate within reasonable bounds; full days have the same duty cycle.
        let fullDays = floor(hrs / 24)
        let remainderStart = start.addingTimeInterval(fullDays * 86400)
        let remHrs = max(0, end.timeIntervalSince(remainderStart) / 3600)
        let opHrs = MeterMath.operatingHours(from: remainderStart, to: end, settings: settings)
        return fullDays * daily + op * opHrs + closed * max(0, remHrs - opHrs)
    }
}

enum AlertLevel: String, Equatable { case unknown, normal, warning, urgent, awaitingReading }

struct MeterForecast {
    let floor: MeterFloor
    let reading: MeterReading?
    let rate: UsageRate?
    let estimatedBalance: Double?
    let daysLeft: Double?
    let level: AlertLevel
    let ageHours: Double?
    let pendingAfterPayment: Bool

    var shownBalance: Double? {
        pendingAfterPayment ? nil : (estimatedBalance ?? reading?.balance)
    }
    var projectedEmpty: Date? {
        guard let daysLeft else { return nil }
        return generatedAt.addingTimeInterval(daysLeft * 86400)
    }
    var generatedAt = Date()
}

enum MeterMath {
    static func operatingHours(from start: Date, to end: Date, settings: MeterSettings) -> Double {
        guard end > start else { return 0 }
        let hours = end.timeIntervalSince(start) / 3600
        let wholeDays = floor(hours / 24)
        var total = wholeDays * settings.operatingHoursPerDay
        var cursor = start.addingTimeInterval(wholeDays * 86400)
        let cal = settings.businessCalendar
        while cursor < end {
            let next = min(end, cal.dateInterval(of: .hour, for: cursor)?.end ?? cursor.addingTimeInterval(3600))
            guard next > cursor else { break }
            if settings.isOperating(at: cursor) { total += next.timeIntervalSince(cursor) / 3600 }
            cursor = next
        }
        return min(hours, max(0, total))
    }

    static func intervals(book: MeterBook, floor: MeterFloor) -> [PowerInterval] {
        let readings = book.reads(floor)
        let topUps = book.topUps(floor)
        guard readings.count >= 2 else { return [] }
        return zip(readings, readings.dropFirst()).compactMap { start, end in
            let hours = end.date.timeIntervalSince(start.date) / 3600
            guard hours >= 1.0 / 60.0 else { return nil }
            let paid = topUps.filter { $0.date > start.date && $0.date <= end.date }
            // Never infer energy across a recharge of unknown quantity.
            guard paid.allSatisfy({ $0.addedKWh != nil }) else { return nil }
            let added = paid.compactMap(\.addedKWh).reduce(0, +)
            let used = start.balance + added - end.balance
            // A balance increase without recorded recharge is not consumption.
            guard used >= -0.02, used.isFinite else { return nil }
            return PowerInterval(start: start, end: end, used: max(0, used),
                                 hours: hours, operatingHours: operatingHours(from: start.date, to: end.date, settings: book.settings))
        }
    }

    static func rate(book: MeterBook, floor: MeterFloor, now: Date = Date()) -> UsageRate? {
        // Anchor the training window to the last measurement. An older estimate
        // should become visibly stale, never jump back up to the old reading.
        guard let latest = book.lastReading(floor) else { return nil }
        let cut = min(now, latest.date).addingTimeInterval(-14 * 86400)
        let recent = intervals(book: book, floor: floor).filter { $0.end.date >= cut && $0.end.date <= now }
        let totalH = recent.map(\.hours).reduce(0, +)
        let totalE = recent.map(\.used).reduce(0, +)
        guard totalH >= 2, totalE > 0 else { return nil }
        // Fit hourly rates by duration-weighted regression. A few minutes of
        // cleanup past closing should not disqualify a full evening sample.
        let opH = recent.map(\.operatingHours).reduce(0, +)
        let clH = totalH - opH
        let mean = totalE / totalH
        let fraction = opH / totalH
        var openRate: Double?, closedRate: Double?
        if opH >= 2 && clH >= 2 {
            var variance = 0.0, covariance = 0.0
            for interval in recent {
                let share = interval.operatingHours / interval.hours - fraction
                variance += interval.hours * share * share
                covariance += (interval.used - interval.hours * mean) * share
            }
            // Insufficient contrast between intervals makes the fit unstable.
            if variance / totalH >= 0.02 {
                let slope = covariance / variance
                let off = mean - slope * fraction
                let on = off + slope
                if off >= -0.0001 && on >= -0.0001 {
                    openRate = max(0, on)
                    closedRate = max(0, off)
                }
            }
        }
        return UsageRate(averageHourly: mean, operatingHourly: openRate, closedHourly: closedRate,
                         sampleHours: totalH, sampleCount: recent.count, settings: book.settings)
    }

    static func forecast(book: MeterBook, floor: MeterFloor, now: Date = Date()) -> MeterForecast {
        let r = book.lastReading(floor)
        let rate = Self.rate(book: book, floor: floor, now: now)
        let paid = book.pendingReadingAfterPayment(floor)
        let age = r.map { max(0, now.timeIntervalSince($0.date) / 3600) }
        let est: Double? = paid ? nil : r.flatMap { read in rate.map { max(0, read.balance - $0.energy(from: read.date, to: now)) } }
        let balance: Double? = paid ? nil : (est ?? r?.balance)
        let days: Double?
        if let amount = balance, let rate, rate.daily > 0 {
            days = rate.hoursToUse(amount, from: now) / 24
        } else { days = nil }
        let s = book.settings
        let level: AlertLevel
        if paid { level = .awaitingReading }
        else if let b = balance {
            if b <= s.urgentKWh || (days.map { $0 <= s.urgentDays } ?? false) { level = .urgent }
            else if b <= s.warningKWh || (days.map { $0 <= s.warningDays } ?? false) { level = .warning }
            else { level = .normal }
        } else { level = .unknown }
        return MeterForecast(floor: floor, reading: r, rate: rate, estimatedBalance: est,
                             daysLeft: days, level: level, ageHours: age, pendingAfterPayment: paid, generatedAt: now)
    }

    /// Approximate wait using the current daily model, not an assertion of live meter balance.
    static func hoursUntilThreshold(forecast: MeterForecast, kWh: Double, days: Double) -> Double? {
        guard let balance = forecast.shownBalance, let rate = forecast.rate, rate.daily > 0 else { return nil }
        let toBalance = rate.hoursToUse(max(0, balance - kWh), from: forecast.generatedAt)
        let toReserve = max(0, (forecast.daysLeft ?? 0) * 24 - days * 24)
        return min(toBalance, toReserve)
    }

    static func monthlyUsed(book: MeterBook, floor: MeterFloor, now: Date = Date()) -> Double {
        guard let month = book.settings.businessCalendar.dateInterval(of: .month, for: now) else { return 0 }
        return intervals(book: book, floor: floor).reduce(0) { sum, interval in
            let start = max(month.start, interval.start.date)
            let end = min(month.end, interval.end.date)
            let overlap = max(0, end.timeIntervalSince(start) / 3600)
            return sum + interval.used * overlap / interval.hours
        }
    }
}

enum AmountParser {
    static func value(_ input: String) -> Double? {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "，", with: ".")
            .replacingOccurrences(of: "。", with: ".")
            .replacingOccurrences(of: ",", with: ".")
        guard !s.isEmpty, s.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
              let v = Double(s), v.isFinite, v >= 0, v <= 1_000_000 else { return nil }
        return v
    }
}

/// Platform independent plan so payment suppression, timing and the pending
/// notification budget can be checked in unit tests before packaging.
struct PowerNotice: Equatable {
    enum Kind { case warning, urgent, futureWarning, futureUrgent, update, afterPayment }
    let floor: MeterFloor
    let key: String
    let kind: Kind
    let delay: Double
    let repeats: Bool
    var id: String { "power.\(floor.rawValue).\(key)" }
    var allowsPayment: Bool { kind != .update && kind != .afterPayment }

    static func plan(book: MeterBook, now: Date) -> [PowerNotice] {
        let s = book.settings
        guard s.notificationEnabled else { return [] }
        var result: [PowerNotice] = []
        for floor in MeterFloor.allCases {
            func put(_ key: String, _ kind: Kind, _ delay: Double, repeatEvery: Bool = false) {
                guard delay.isFinite else { return }
                result.append(PowerNotice(floor: floor, key: key, kind: kind, delay: max(2,delay), repeats: repeatEvery))
            }
            // Reopening the app after the first due date must not generate a
            // fresh overdue reminder a minute after every launch.
            func nextDue(since date: Date, period: Double) -> Double {
                let age = max(0, now.timeIntervalSince(date))
                return max(2, period - age.truncatingRemainder(dividingBy: period))
            }
            let f = MeterMath.forecast(book: book, floor: floor, now: now)
            if f.pendingAfterPayment, let charge = book.lastRecharge(floor) {
                put("paidReload", .afterPayment, nextDue(since: charge.date, period: 86400))
                continue
            }
            guard let reading = f.reading else { continue }
            if f.level == .urgent {
                put("urgentNow", .urgent, 2)
                put("urgentHourly", .urgent, 3600, repeatEvery: true)
                continue
            }
            let urgent = MeterMath.hoursUntilThreshold(forecast: f, kWh: s.urgentKWh, days: s.urgentDays)
            if f.level == .warning {
                put("warningNow", .warning, 2)
                put("warning", .warning, 86400, repeatEvery: true)
            } else if let warning = MeterMath.hoursUntilThreshold(forecast: f, kWh: s.warningKWh, days: s.warningDays),
                      warning + 0.05 < (urgent ?? .infinity) {
                put("forecastWarning", .futureWarning, warning * 3600)
            }
            if let hours = urgent {
                for index in 0..<28 {
                    put("futureUrgent.\(index)", .futureUrgent, (hours + Double(index)) * 3600)
                }
            }
            let period = s.staleHours * 3600
            let next = nextDue(since: reading.date, period: period)
            if next + 3600 < (urgent ?? .infinity) * 3600 {
                put("stale", .update, next)
            }
        }
        return result.sorted { $0.delay == $1.delay ? $0.id < $1.id : $0.delay < $1.delay }
    }
}
