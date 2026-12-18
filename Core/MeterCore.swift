import Foundation

// Keep the old single-string storage for compatibility. New meters get a
// permanent UUID, so renaming never moves a photo, a payment or a reminder.
struct MeterFloor: RawRepresentable, Codable, Hashable, Identifiable {
    let rawValue: String
    init?(rawValue: String) {
        guard rawValue == "one" || rawValue == "two" || UUID(uuidString: rawValue) != nil else { return nil }
        self.rawValue = rawValue
    }
    init() { rawValue = UUID().uuidString }
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = Self(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in:container,debugDescription:"Invalid meter ID")
        }
        self = value
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
    static let one = Self(rawValue: "one")!
    static let two = Self(rawValue: "two")!
    var id: String { rawValue }
}

struct MeterProfile: Identifiable, Codable, Equatable {
    var id = MeterFloor()
    var name: String
    var price: Double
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
    // Snapshot the price only for amount-derived credit. Manual kWh always wins.
    var conversionPrice: Double? = nil
    var markerPrice: Double? = nil

    var isBlankMarker: Bool { amount == nil && addedKWh == nil }
    // A manual/photo measurement at the same instant is pre-payment. An
    // explicit post-payment balance already includes that credit.
    func follows(_ reading: MeterReading) -> Bool {
        date > reading.date || (date == reading.date && reading.source != .recharge)
    }

    static func payment(floor: MeterFloor, date: Date, amount: Double?, actual: Double?,
                        price: Double, note: String = "") -> Self {
        let calculated = actual == nil && price.isFinite && price > 0
            ? amount.flatMap { $0 > 0 ? $0 / price : nil } : nil
        return Self(floor:floor, date:date, amount:amount, addedKWh:actual ?? calculated,
                    note:note, conversionPrice:calculated == nil ? nil : price)
    }

}

struct MeterSettings: Codable, Equatable {
    var pricePerKWh = 0.8 // Legacy single-price backup field.
    var meters: [MeterProfile]? = nil
    var quietWhenForecasting: Bool? = nil

    var profiles: [MeterProfile] {
        meters ?? [.init(id:.one, name:"一楼", price:pricePerKWh),
                   .init(id:.two, name:"二楼", price:pricePerKWh)]
    }
    func profile(_ floor: MeterFloor) -> MeterProfile? { profiles.first { $0.id == floor } }
    func name(_ floor: MeterFloor) -> String { profile(floor)?.name ?? "未命名电表" }
    func price(_ floor: MeterFloor) -> Double { profile(floor)?.price ?? 0 }
    var floors: [MeterFloor] { profiles.map(\.id) }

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
        // At identical timestamps there is only one useful balance. Prefer
        // an explicitly confirmed post-credit reading over the pre-credit one.
        var perDate: [Date:MeterReading] = [:]
        for r in readings where r.floor == floor {
            if perDate[r.date]?.source != .recharge || r.source == .recharge { perDate[r.date] = r }
        }
        return perDate.values.sorted { $0.date < $1.date }
    }
    func topUps(_ floor: MeterFloor) -> [Recharge] {
        recharges.filter { $0.floor == floor }.sorted { $0.date < $1.date }
    }
    func lastReading(_ floor: MeterFloor) -> MeterReading? { reads(floor).last }
    func lastRecharge(_ floor: MeterFloor) -> Recharge? { topUps(floor).last }

    var floors: [MeterFloor] { settings.floors }
    func unmeasuredPayments(_ floor: MeterFloor) -> [Recharge] {
        guard let last = lastReading(floor) else { return topUps(floor) }
        return topUps(floor).filter { $0.follows(last) }
    }
    func pendingReadingAfterPayment(_ floor: MeterFloor) -> Bool {
        let charges = unmeasuredPayments(floor)
        return !charges.isEmpty && (lastReading(floor) == nil || charges.contains { $0.addedKWh == nil })
    }
    func incompletePayment(_ floor: MeterFloor) -> Recharge? {
        unmeasuredPayments(floor).last { $0.addedKWh == nil }
    }

    func possibleDuplicate(_ marker: Recharge) -> Recharge? {
        guard marker.isBlankMarker, unmeasuredPayments(marker.floor).contains(marker) else { return nil }
        return unmeasuredPayments(marker.floor).last { $0.date >= marker.date && $0.addedKWh != nil }
    }

    func alertSource(_ floor: MeterFloor) -> String {
        // An edit keeps the UUID. Include the revision of the actual values
        // so an earlier notification cannot silence a later alert.
        var pieces: [String] = []
        if let r = lastReading(floor) {
            pieces.append(r.id.uuidString)
            pieces.append(String(r.date.timeIntervalSinceReferenceDate.bitPattern))
            pieces.append(String(r.balance.bitPattern))
        }
        for c in unmeasuredPayments(floor) {
            pieces.append(c.id.uuidString)
            pieces.append(String(c.date.timeIntervalSinceReferenceDate.bitPattern))
            pieces.append(String((c.addedKWh ?? -1).bitPattern))
        }
        return pieces.joined(separator:"/")
    }

    func canAcknowledge(_ floor: MeterFloor, source: String?, now: Date) -> Bool {
        guard settings.notificationEnabled, floors.contains(floor), lastReading(floor) != nil,
              source == alertSource(floor) else { return false }
        let level = MeterMath.forecast(book:self,floor:floor,now:now).level
        return level == .warning || level == .urgent
    }

    // Explicitly completing a marker preserves its ID and payment time.
    // A fresh payment with a different ID is never silently merged.
    func recording(_ charge: Recharge, measuredBalance: Double? = nil) -> Self {
        var copy = self
        copy.recharges.removeAll { $0.id == charge.id }
        copy.recharges.append(charge)
        if let b = measuredBalance {
            if let i = copy.readings.lastIndex(where: {
                $0.floor == charge.floor && $0.source == .recharge && $0.date == charge.date
            }) {
                copy.readings[i].balance = b
            } else {
                copy.readings.append(MeterReading(floor:charge.floor,date:charge.date,balance:b,source:.recharge))
            }
        }
        return copy
    }
    func withProfile(_ profile: MeterProfile) -> Self? {
        var copy = self
        var items = settings.profiles
        var candidate = profile
        candidate.name = candidate.name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard candidate.price > 0, candidate.price <= 1_000_000,
              !candidate.name.isEmpty, candidate.name.count <= 32 else { return nil }
        if let i = items.firstIndex(where: { $0.id == profile.id }) { items[i] = candidate }
        else { items.append(candidate) }
        copy.settings.meters = items
        return copy.validated() ? copy : nil
    }

    func validated() -> Bool {
        let s = settings
        let profiles = s.profiles
        let allowed = Set(profiles.map(\.id))
        guard !allowed.isEmpty, allowed.count == profiles.count,
              Set(profiles.map { $0.name.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() }).count == profiles.count,
              profiles.allSatisfy({ !$0.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && $0.price.isFinite && $0.price >= 0 }),
              readings.allSatisfy({ allowed.contains($0.floor) }),
              recharges.allSatisfy({ allowed.contains($0.floor) && ($0.conversionPrice.map { $0.isFinite && $0 > 0 } ?? true) && ($0.markerPrice.map { $0.isFinite && $0 > 0 } ?? true) }) else { return false }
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

    var credited = 0.0
    var unadjustedTotal: Double? {
        guard !pendingAfterPayment, rate == nil, credited > 0, let r = reading else { return nil }
        return r.balance + credited
    }
    var shownBalance: Double? {
        pendingAfterPayment ? nil : (estimatedBalance ?? unadjustedTotal ?? reading?.balance)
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
            let paid = topUps.filter { $0.follows(start) && !$0.follows(end) }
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
        // Back-dated payment previews must not use later readings.
        var snapshot = book
        snapshot.readings.removeAll { $0.floor == floor && $0.date > now }
        snapshot.recharges.removeAll { $0.floor == floor && $0.date > now }
        let r = snapshot.lastReading(floor)
        let rate = Self.rate(book: snapshot, floor: floor, now: now)
        let paid = snapshot.pendingReadingAfterPayment(floor)
        let age = r.map { max(0, now.timeIntervalSince($0.date) / 3600) }
        let charges = snapshot.unmeasuredPayments(floor)
        let credited = charges.compactMap(\.addedKWh).reduce(0,+)
        var est: Double?
        if !paid, let read = r, let rate {
            var value = read.balance
            var cursor = read.date
            for event in charges {
                value = max(0, value - rate.energy(from:cursor, to:event.date)) + (event.addedKWh ?? 0)
                cursor = event.date
            }
            est = max(0, value - rate.energy(from:cursor, to:now))
        }
        // With one reading we can show a subtotal, never claim a live balance or duration.
        let balance: Double? = paid ? nil : (est ?? r.map { $0.balance + credited })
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
            else { level = (rate == nil && credited > 0) ? .unknown : .normal }
        } else { level = .unknown }
        return MeterForecast(floor: floor, reading: r, rate: rate, estimatedBalance: est,
                             daysLeft: days, level: level, ageHours: age, pendingAfterPayment: paid, credited: credited, generatedAt: now)
    }

    /// Approximate wait using the current daily model, not an assertion of live meter balance.
    static func hoursUntilThreshold(forecast: MeterForecast, kWh: Double, days: Double) -> Double? {
        guard let balance = forecast.shownBalance, let rate = forecast.rate, rate.daily > 0 else { return nil }
        let toBalance = rate.hoursToUse(max(0, balance - kWh), from: forecast.generatedAt)
        let toReserve = max(0, (forecast.daysLeft ?? 0) * 24 - days * 24)
        return min(toBalance, toReserve)
    }

    static func monthlyCost(book: MeterBook, floors: [MeterFloor], now: Date = Date()) -> Double {
        floors.reduce(0.0) { total, id in
            total + monthlyUsed(book:book,floor:id,now:now) * book.settings.price(id)
        }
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
        parse(input, monetary:false, unitPrice:false)
    }
    static func money(_ input: String) -> Double? {
        parse(input, monetary:true, unitPrice:false)
    }
    static func price(_ input: String) -> Double? {
        parse(input, monetary:false, unitPrice:true)
    }
    private static func parse(_ input: String, monetary: Bool, unitPrice: Bool) -> Double? {
        var s = input.trimmingCharacters(in:.whitespacesAndNewlines)
            .replacingOccurrences(of:"，",with:",")
            .replacingOccurrences(of:"。",with:".")
            .replacingOccurrences(of:"．",with:".")
        if monetary {
            if s.first == "¥" || s.first == "￥" { s.removeFirst() }
            if s.last == "元" { s.removeLast() }
            s = s.trimmingCharacters(in:.whitespaces)
        }
        guard !s.isEmpty, s.count <= 40,
              s.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 || $0 == 44 }) else { return nil }
        let parts = s.components(separatedBy:".")
        guard parts.count <= 2 else { return nil }
        if s.contains(",") {
            let groups = parts[0].components(separatedBy:",")
            let grouped = !unitPrice && groups.count >= 2 && (1...3).contains(groups[0].count)
                && groups[0].first != "0" && groups.dropFirst().allSatisfy { $0.count == 3 }
            if grouped {
                guard parts.count == 1 || !parts[1].contains(",") else { return nil }
                s = s.replacingOccurrences(of:",",with:"")
            } else {
                // A single comma may be a decimal separator. Never reinterpret
                // broken thousands groups or ambiguous pasted prices silently.
                guard parts.count == 1, groups.count == 2, !groups[0].isEmpty,
                      !groups[1].isEmpty, groups[1].count <= 2 || groups[0] == "0" else { return nil }
                s = groups.joined(separator:".")
            }
        }
        if monetary, let dot = s.firstIndex(of:"."), s[s.index(after:dot)...].count > 2 { return nil }
        guard let value = Double(s), value.isFinite, value >= 0, value <= 1_000_000 else { return nil }
        return value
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
        for floor in book.floors {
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
            let warning = MeterMath.hoursUntilThreshold(forecast:f,kWh:s.warningKWh,days:s.warningDays)
            let untilUrgent = (urgent ?? .infinity) * 3600
            let warningDelay = f.level == .warning ? 0.0 : (warning ?? .infinity) * 3600
            if f.level == .warning && urgent == nil {
                put("warningNow", .warning, 2)
                put("warning", .warning, 86400, repeatEvery:true)
            } else if warningDelay + 60 < untilUrgent {
                // No repeating daily task that can outlive its escalation date.
                if f.level == .warning { put("warningNow",.warning,2) }
                else { put("forecastWarning",.futureWarning,warningDelay) }
                let anchor = book.unmeasuredPayments(floor).last?.date ?? reading.date
                let nextDaily = f.level == .warning ? nextDue(since:anchor,period:86400) : warningDelay + 86400
                for day in 0..<7 {
                    let delay = nextDaily + Double(day) * 86400
                    guard delay + 60 < untilUrgent else { break }
                    if delay > 3600 { put("warningDay.\(day)",.futureWarning,delay) }
                }
            }
            if let hours = urgent {
                for index in 0..<28 {
                    put("futureUrgent.\(index)", .futureUrgent, (hours + Double(index)) * 3600)
                }
            }
            let period = s.staleHours * 3600
            let next = nextDue(since: reading.date, period: period)
            let skipRoutine = s.quietWhenForecasting == true && f.rate != nil && f.rate?.tentative == false
            if !skipRoutine && (f.level == .normal || f.level == .unknown) {
                let limit = min(warningDelay,untilUrgent)
                if f.rate == nil && abs(next-period) < 60 {
                    put("stale",.update,period,repeatEvery:true)
                } else {
                    for n in 0..<4 {
                        let delay = next + Double(n)*period
                        if delay + 3600 >= limit { break }
                        put(n == 0 ? "stale" : "stale.\(n)",.update,delay)
                    }
                }
            }
        }
        return result.sorted { $0.delay == $1.delay ? $0.id < $1.id : $0.delay < $1.delay }
    }
}

// Separate a photo's origin from whichever tab is visible when loading or OCR finishes.
struct EntryDraft<Photo> {
    var photo: Photo?
    var value = ""
    var date = Date()
    var source: ReadingSource = .manual
    var token: UUID?
    var candidates: [String] = []
    var issue: String?
    var parsed: Double? { AmountParser.value(value) }
    var started: Bool { !value.isEmpty || photo != nil || token != nil }
}
struct EntrySession<Photo> {
    private var drafts: [MeterFloor:EntryDraft<Photo>] = [:]
    subscript(_ floor: MeterFloor) -> EntryDraft<Photo> {
        get { drafts[floor] ?? EntryDraft<Photo>() }
        set { drafts[floor] = newValue }
    }
    mutating func begin(_ floor: MeterFloor, at date: Date?) -> UUID {
        let token = UUID()
        self[floor] = EntryDraft<Photo>(date:date ?? self[floor].date,source:.photo,token:token)
        return token
    }
    mutating func attach(_ photo: Photo, to floor: MeterFloor, token: UUID) -> Bool {
        guard token == self[floor].token else { return false }
        self[floor].photo = photo
        return true
    }
    mutating func finish(_ floor: MeterFloor, token: UUID, values: [String]) {
        guard token == self[floor].token else { return }
        self[floor].token = nil
        self[floor].candidates = values
        self[floor].value = values.first ?? ""
        if values.isEmpty {
            self[floor].source = .manual
            self[floor].issue = "无法可靠识别，请重新选图或手动输入。"
        }
    }
    func pending(_ floors: [MeterFloor]) -> [MeterFloor] { floors.filter { self[$0].started } }
    func records(_ floors: [MeterFloor]) -> [MeterReading]? {
        var result: [MeterReading] = []
        for floor in pending(floors) {
            let item = self[floor]
            guard item.token == nil, let value = item.parsed else { return nil }
            result.append(.init(floor:floor,date:item.date,balance:value,source:item.source))
        }
        return result.isEmpty ? nil : result
    }
}

extension PowerNotice {
    // Budget for the entire phone. Reserve an alarm per meter before more
    // hourly follow-ups. A busier meter must not starve another meter.
    static func scheduled(_ plan: [PowerNotice], limit: Int) -> [PowerNotice] {
        let capacity = max(0,limit)
        if plan.count <= capacity { return plan }
        func rank(_ item: PowerNotice) -> Int {
            if item.repeats && item.kind == .urgent { return 0 }
            if item.repeats && item.kind == .warning { return 1 }
            if item.kind == .urgent || item.kind == .warning { return 2 }
            if item.kind == .futureUrgent && item.key != "futureUrgent.0" {
                return 10 + (Int(item.key.split(separator:".").last.map(String.init) ?? "") ?? 28)
            }
            if item.kind == .futureUrgent { return 3 }
            if item.key.hasPrefix("stale.") { return 45 }
            if item.key.hasPrefix("warningDay.") { return 43 }
            if item.kind == .futureWarning { return 4 }
            return 5
        }
        return Array(plan.sorted {
            let lhs = rank($0), rhs = rank($1)
            if lhs != rhs { return lhs < rhs }
            if $0.delay == $1.delay { return $0.id < $1.id }
            return $0.delay < $1.delay
        }.prefix(capacity))
    }
}

// Diagnostics deliberately use a whitelist of fields, not a redacted backup.
// Notes, image data, raw OCR text, file paths and meter IDs never enter the export.
struct DiagnosticEvent: Codable {
    let time: Date
    let code: String
    let meter: MeterFloor?
    let count: Int?
}

struct DiagnosticTrail: Codable {
    private(set) var events: [DiagnosticEvent] = []
    static let limit = 240
    mutating func record(_ code: String, meter: MeterFloor? = nil, count: Int? = nil, at time: Date = Date()) {
        events.append(.init(time:time,code:code,meter:meter,count:count))
        if events.count > Self.limit { events.removeFirst(events.count - Self.limit) }
    }
}

struct DiagnosticReport: Encodable {
    struct Event: Encodable {
        let time: Date
        let code: String
        let meter: String?
        let count: Int?
    }
    struct Reading: Encodable {
        let meter: String
        let time: Date
        let balance: Double
        let source: String
    }
    struct Credit: Encodable {
        let meter: String
        let time: Date
        let amount: Double?
        let added: Double?
        let price: Double?
        let blank: Bool
    }
    struct Status: Encodable {
        let meter: String
        let level: String
        let readings: Int
        let payments: Int
        let intervals: Int
        let sampleHours: Double?
        let awaitingPaymentInfo: Bool
        let possibleDuplicate: Bool
        let stale: Bool
        let price: Double?
        let estimatedBalance: Double?
        let daily: Double?
    }
    struct Notice: Encodable {
        let meter: String
        let kind: String
        let date: Date?
        let recurring: Bool
    }
    struct Ledger: Encodable {
        let readings: [Reading]
        let payments: [Credit]
    }

    let schema = "BarPower-Diagnostics-1"
    let generatedAt: Date
    let metadata: [String:String]
    let meters: [Status]
    let events: [Event]
    let ledger: Ledger?
    let plan: [Notice]
    var pending: [Notice] = []
    var delivered: [Notice] = []

    static func alias(_ floor: MeterFloor?, in book: MeterBook) -> String? {
        guard let floor else { return nil }
        guard let i = book.floors.firstIndex(of:floor) else { return "removed" }
        return "meter-\(i+1)"
    }
    init(book: MeterBook, trail: DiagnosticTrail, metadata: [String:String],
         details: Bool, now: Date = Date()) {
        generatedAt = now
        let s = book.settings
        let settings = ["enabled":String(s.notificationEnabled),
                        "normalKWh":String(s.warningKWh), "normalDays":String(s.warningDays),
                        "urgentKWh":String(s.urgentKWh),"urgentDays":String(s.urgentDays),
                        "staleHours":String(s.staleHours),"quiet":String(s.quietWhenForecasting ?? false),
                        "openHour":String(s.openHour),"closeHour":String(s.closeHour),
                        "timeZone":s.timeZoneIdentifier,"includesLedger":String(details)]
        self.metadata = metadata.merging(settings) { _,new in new }
        func alias(_ f: MeterFloor) -> String { DiagnosticReport.alias(f,in:book) ?? "unknown" }
        events = trail.events.map { Event(time:$0.time,code:$0.code,
                                           meter:DiagnosticReport.alias($0.meter,in:book),count:$0.count) }
        meters = book.floors.map { id in
            let f = MeterMath.forecast(book:book,floor:id,now:now)
            let marker = book.incompletePayment(id)
            let duplicate = marker.flatMap { book.possibleDuplicate($0) } != nil
            return Status(meter:alias(id),level:f.level.rawValue,readings:book.reads(id).count,
                          payments:book.topUps(id).count,intervals:f.rate?.sampleCount ?? 0,
                          sampleHours:f.rate?.sampleHours,awaitingPaymentInfo:marker != nil,
                          possibleDuplicate:duplicate,stale:(f.ageHours ?? 0) >= s.staleHours,
                          price:details ? s.price(id) : nil,
                          estimatedBalance:details ? f.estimatedBalance : nil,
                          daily:details ? f.rate?.daily : nil)
        }
        let notices = PowerNotice.scheduled(PowerNotice.plan(book:book,now:now),limit:63)
        plan = notices.map { Notice(meter:alias($0.floor),kind:$0.key,
                                    date:now.addingTimeInterval($0.delay),recurring:$0.repeats) }
        if details {
            ledger = Ledger(readings:book.readings.map { Reading(meter:alias($0.floor),time:$0.date,
                              balance:$0.balance,source:$0.source.rawValue) },
                            payments:book.recharges.map { Credit(meter:alias($0.floor),time:$0.date,
                              amount:$0.amount,added:$0.addedKWh,price:$0.conversionPrice ?? $0.markerPrice,
                              blank:$0.isBlankMarker) })
        } else { ledger = nil }
    }
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        return try encoder.encode(self)
    }
}
