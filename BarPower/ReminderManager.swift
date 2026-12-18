import SwiftUI
import UserNotifications
import UIKit

struct ReminderAction: Equatable {
    enum Kind: Equatable { case paid, read }
    var kind: Kind
    var floor: MeterFloor
}

@MainActor
final class ReminderBridge: ObservableObject {
    static let shared = ReminderBridge()
    @Published var action: ReminderAction?
}

final class ReminderDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ReminderDelegate()

    static func configure() {
        let paid = UNNotificationAction(identifier: "MARK_PAID", title: "已交费", options: [.foreground])
        let read = UNNotificationAction(identifier: "NEW_READING", title: "更新电量", options: [.foreground])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: "POWER_ALERT", actions: [paid, read], intentIdentifiers: []),
            UNNotificationCategory(identifier: "POWER_READING", actions: [read], intentIdentifiers: [])
        ])
        UNUserNotificationCenter.current().delegate = shared
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let raw = response.notification.request.content.userInfo["floor"] as? String
        if let raw, let floor = MeterFloor(rawValue: raw) {
            if response.actionIdentifier == "MARK_PAID" {
                // Stop this floor immediately; the foreground app records the payment.
                let urgentIDs = (0..<28).map { "power.\(floor.rawValue).futureUrgent.\($0)" }
                center.removePendingNotificationRequests(withIdentifiers: urgentIDs + [
                    "power.\(floor.rawValue).urgentHourly",
                    "power.\(floor.rawValue).urgentNow",
                    "power.\(floor.rawValue).warning",
                    "power.\(floor.rawValue).warningNow",
                    "power.\(floor.rawValue).stale"
                ])
                Task { @MainActor in ReminderBridge.shared.action = ReminderAction(kind: .paid, floor: floor) }
            } else if response.actionIdentifier == "NEW_READING" || response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                Task { @MainActor in ReminderBridge.shared.action = ReminderAction(kind: .read, floor: floor) }
            }
        }
        completionHandler()
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        ReminderDelegate.configure()
        return true
    }
}

@MainActor
final class ReminderManager: ObservableObject {
    @Published private(set) var authorization: UNAuthorizationStatus = .notDetermined
    @Published private(set) var scheduleError: String?
    private var refreshTask: Task<Void, Never>?
    private let center = UNUserNotificationCenter.current()

    var statusText: String {
        switch authorization {
        case .authorized, .provisional, .ephemeral: return "已允许"
        case .denied: return "系统通知已关闭"
        case .notDetermined: return "尚未授权"
        @unknown default: return "未知"
        }
    }

    func requestPermission(book: MeterBook) async {
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            authorization = await center.notificationSettings().authorizationStatus
        } catch {
            scheduleError = error.localizedDescription
        }
        refresh(book)
    }

    func refresh(_ book: MeterBook) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            await self.rebuild(book)
        }
    }

    func dismissDeliveredFloor(_ floor: MeterFloor) {
        let prefix = "power.\(floor.rawValue)."
        Task {
            let delivered = await center.deliveredNotifications()
            center.removeDeliveredNotifications(withIdentifiers: delivered.filter { $0.request.identifier.hasPrefix(prefix) }.map { $0.request.identifier })
        }
    }

    func sendTest() async {
        let c = UNMutableNotificationContent()
        c.title = "电力管家 · 测试通知"
        c.body = "如果你收到此通知，本机电费提醒已开启。"
        c.sound = .default
        do {
            try await center.add(UNNotificationRequest(identifier: "power.test", content: c,
                                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)))
        } catch { scheduleError = error.localizedDescription }
    }

    private func content(floor: MeterFloor, title: String, body: String, paidAction: Bool) -> UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        c.title = "\(floor.name)｜\(title)"
        c.body = body
        c.sound = .default
        c.categoryIdentifier = paidAction ? "POWER_ALERT" : "POWER_READING"
        c.threadIdentifier = "power.\(floor.rawValue)"
        c.userInfo = ["floor": floor.rawValue]
        return c
    }

    private func request(_ id: String, floor: MeterFloor, title: String, body: String, seconds: TimeInterval, repeats: Bool = false, paidAction: Bool = true) -> UNNotificationRequest {
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(repeats ? 60 : 1, seconds), repeats: repeats)
        return UNNotificationRequest(identifier: "power.\(floor.rawValue).\(id)", content: content(floor: floor, title: title, body: body, paidAction: paidAction), trigger: trigger)
    }

    private func rebuild(_ book: MeterBook) async {
        authorization = await center.notificationSettings().authorizationStatus
        guard !Task.isCancelled else { return }
        let old = await center.pendingNotificationRequests()
        let oldPower = old.filter { $0.identifier.hasPrefix("power.") && $0.identifier != "power.test" }
        let oldIDs = Set(oldPower.map(\.identifier))
        guard !Task.isCancelled else { return }
        guard book.settings.notificationEnabled, [.authorized, .provisional, .ephemeral].contains(authorization) else {
            center.removePendingNotificationRequests(withIdentifiers: oldPower.map(\.identifier))
            return
        }
        scheduleError = nil
        let now = Date()
        let s = book.settings
        var wanted: [UNNotificationRequest] = []
        var keep: Set<String> = []
        for floor in MeterFloor.allCases {
            let prefix = "power.\(floor.rawValue)."
            let f = MeterMath.forecast(book: book, floor: floor, now: now)
            if f.pendingAfterPayment {
                // Do not resume low-balance warnings after payment without a fresh balance.
                if let paid = book.lastRecharge(floor) {
                    let wait = max(60, paid.date.addingTimeInterval(86400).timeIntervalSince(now))
                    if oldIDs.contains(prefix + "stale"), wait <= 60 {
                        keep.insert(prefix + "stale")
                    } else {
                        wanted.append(request("stale", floor: floor, title: "请补拍电表", body: "已记录缴费，请录入充值后的剩余电量，重新计算预警。", seconds: wait, paidAction: false))
                    }
                }
                continue
            }
            guard let reading = f.reading else { continue }
            let warningText = "电量偏低，请尽快核对电表并安排充值。若已充值，点「已交费」停止旧提醒。"
            let urgentText = "电量可能临近用尽，请立即核对并充值。点「已交费」停止此轮提醒。"
            if f.level == .urgent {
                let repeatingID = prefix + "urgentHourly"
                if oldIDs.contains(repeatingID) {
                    keep.insert(repeatingID)
                } else {
                    wanted.append(request("urgentNow", floor: floor, title: "紧急电量预警", body: urgentText, seconds: 2))
                    wanted.append(request("urgentHourly", floor: floor, title: "紧急电量预警", body: urgentText, seconds: 3600, repeats: true))
                }
            } else {
                if f.level == .warning {
                    if oldPower.contains(where: { $0.identifier == prefix + "warning" && ($0.trigger?.repeats ?? false) }) {
                        keep.insert(prefix + "warning")
                    } else {
                        wanted.append(request("warningNow", floor: floor, title: "低电量预警", body: warningText, seconds: 2))
                        wanted.append(request("warning", floor: floor, title: "低电量预警", body: warningText, seconds: 24 * 3600, repeats: true))
                    }
                } else if let hours = MeterMath.hoursUntilThreshold(forecast: f, kWh: s.warningKWh, days: s.warningDays) {
                    wanted.append(request("warning", floor: floor, title: "预计低电量", body: "按最近耗电速度推算，可能已进入缴费预警范围。请核对电表。", seconds: max(60, hours * 3600)))
                }
                if let hours = MeterMath.hoursUntilThreshold(forecast: f, kWh: s.urgentKWh, days: s.urgentDays) {
                    // iOS cannot reliably launch arbitrary background code at a future instant.
                    // Pre-schedule 28 hourly alerts. Once the app is opened in the urgent state,
                    // these are replaced by an unlimited recurring hourly request.
                    for i in 0..<28 {
                        wanted.append(request("futureUrgent.\(i)", floor: floor, title: "预计紧急电量", body: urgentText + "（基于历史读数估算）",
                                              seconds: max(60, hours * 3600) + Double(i * 3600)))
                    }
                }
            }
            let staleAt = reading.date.addingTimeInterval(s.staleHours * 3600)
            let wait = max(60, staleAt.timeIntervalSince(now))
            if oldIDs.contains(prefix + "stale"), wait <= 60 {
                keep.insert(prefix + "stale")
            } else {
                wanted.append(request("stale", floor: floor, title: "更新电表读数", body: "已有一段时间未抄表。拍照或手动输入最新剩余电量，提高断电预测准确度。", seconds: wait, paidAction: false))
            }
        }
        guard !Task.isCancelled else { return }
        center.removePendingNotificationRequests(withIdentifiers: oldPower.filter { !keep.contains($0.identifier) }.map(\.identifier))
        // No more than 64 outstanding iOS local notification requests.
        let maxNew = max(0, 64 - keep.count - old.filter { !$0.identifier.hasPrefix("power.") || $0.identifier == "power.test" }.count)
        for item in wanted.prefix(maxNew) {
            guard !Task.isCancelled else { return }
            do { try await center.add(item) }
            catch { scheduleError = error.localizedDescription }
        }
    }
}
