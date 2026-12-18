import SwiftUI
import UserNotifications
import UIKit

struct ReminderAction: Equatable {
    enum Kind: Equatable { case paid, read }
    var kind: Kind
    var floor: MeterFloor
    var readingID: String? = nil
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
                // The app checks that the notification belongs to the current
                // reading and commits the payment before retiring its alerts.
                let source = response.notification.request.content.userInfo["readingID"] as? String
                Task { @MainActor in
                    Diagnostics.shared.note("notice.paymentTapped",floor)
                    ReminderBridge.shared.action = ReminderAction(kind: .paid, floor: floor, readingID: source)
                }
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
    private var latestBook: MeterBook?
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
            Diagnostics.shared.note("notice.permission",nil,authorization.rawValue)
        } catch {
            scheduleError = error.localizedDescription
        }
        refresh(latestBook ?? book)
    }

    func refresh(_ book: MeterBook) {
        latestBook = book
        let prior = refreshTask
        prior?.cancel()
        refreshTask = Task { [weak self] in
            // Serialize outstanding UNUserNotificationCenter writes. A payment
            // should never race an older task that is still adding requests.
            await prior?.value
            guard let self, !Task.isCancelled else { return }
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
            Diagnostics.shared.note("notice.testQueued")
        } catch { Diagnostics.shared.note("notice.testError",nil,(error as NSError).code); scheduleError = error.localizedDescription }
    }

    private func content(floor: MeterFloor, name: String, title: String, body: String, paidAction: Bool) -> UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        c.title = "\(name)｜\(title)"
        c.body = body
        c.sound = .default
        c.categoryIdentifier = paidAction ? "POWER_ALERT" : "POWER_READING"
        c.threadIdentifier = "power.\(floor.rawValue)"
        c.userInfo = ["floor": floor.rawValue]
        return c
    }

    private func request(for item: PowerNotice, source: String, name: String) -> UNNotificationRequest {
        let title: String
        let body: String
        switch item.kind {
        case .warning:
            title = "低电量预警"
            body = "余量或可用天数已到预警线，请核对电表并安排充值。"
        case .urgent:
            title = "紧急电量预警"
            body = "按最新抄表和耗电估算，电量可能即将用尽。充值后长按通知，点「已交费」。"
        case .futureWarning:
            title = "预计电量偏低"
            body = "按以往耗电速度推算，可能已到预警线。请核对电表并安排充值。"
        case .futureUrgent:
            title = "预计电量即将用尽"
            body = "请尽快查看实际余量。已充值可长按通知，点「已交费」停止这块表的提醒。"
        case .update:
            title = "该抄表了"
            body = "请拍照或手动输入最新剩余电量，校准用电预测。"
        case .afterPayment:
            title = "请补拍缴费后的电表"
            body = "已停止旧预警，请补填交费金额或更新余量。"
        }
        let c = content(floor: item.floor, name:name, title: title, body: body, paidAction: item.allowsPayment)
        c.userInfo = ["floor":item.floor.rawValue, "readingID":source,"meterName":name]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval:item.delay, repeats:item.repeats)
        return UNNotificationRequest(identifier:item.id, content:c, trigger:trigger)
    }

    private func rebuild(_ book: MeterBook) async {
        let status = await center.notificationSettings().authorizationStatus
        guard !Task.isCancelled else { return }
        authorization = status
        let old = await center.pendingNotificationRequests()
        guard !Task.isCancelled else { return }
        let managed = old.filter { $0.identifier.hasPrefix("power.") && $0.identifier != "power.test" }
        let enabled = book.settings.notificationEnabled && [.authorized,.provisional,.ephemeral].contains(status)
        let capacity = max(0, 64 - max(1,old.count - managed.count))
        let plan = enabled ? PowerNotice.plan(book:book, now:Date()) : []
        let notices = PowerNotice.scheduled(plan,limit:capacity)
        Diagnostics.shared.note(enabled ? "notice.planned" : "notice.disabled",nil,notices.count)
        let desired = Set(notices.map(\.id))
        let obsolete = managed.filter { !desired.contains($0.identifier) }.map(\.identifier)
        if !obsolete.isEmpty { center.removePendingNotificationRequests(withIdentifiers: obsolete) }
        let stale = await center.deliveredNotifications()
        guard !Task.isCancelled else { return }
        let dismissed = stale.filter { shown in
            let c = shown.request.content
            guard let key = c.userInfo["floor"] as? String, let floor = MeterFloor(rawValue:key) else { return false }
            return !enabled || book.pendingReadingAfterPayment(floor)
                || (c.userInfo["readingID"] as? String) != book.alertSource(floor)
                || (c.userInfo["meterName"] as? String) != book.settings.name(floor)
                || (c.categoryIdentifier == "POWER_ALERT" && !notices.contains { $0.floor == floor && ($0.kind == .warning || $0.kind == .urgent) })
        }.map { $0.request.identifier }
        if !dismissed.isEmpty { center.removeDeliveredNotifications(withIdentifiers:dismissed) }
        scheduleError = nil
        guard enabled else { return }

        let existing = Dictionary(uniqueKeysWithValues: managed.map { ($0.identifier,$0) })
        if notices.count < plan.count {
            scheduleError = "已优先安排各表近期预警。多表共享预排额度，请在收到提醒后打开 App 续排。"
        }
        let sources = Dictionary(uniqueKeysWithValues:book.floors.map { ($0,book.alertSource($0)) })
        for item in notices {
            guard !Task.isCancelled else { return }
            let source = sources[item.floor] ?? ""
            let name = book.settings.name(item.floor)
            let prefix = "power.\(item.floor.rawValue)."
            let stampKey = prefix + "lastWarning"
            if item.key == "warningNow" && UserDefaults.standard.string(forKey:stampKey) == source &&
                Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey:stampKey+".date") < 86400 {
                continue
            }
            if item.key == "urgentNow" || item.key == "warningNow" {
                let recent = stale.contains { shown in
                    let id = shown.request.identifier
                    let matched = item.kind == .urgent
                        ? id.hasPrefix(prefix+"futureUrgent.") || id == prefix+"urgentHourly"
                        : id.hasPrefix(prefix+"warningDay.") || id == prefix+"forecastWarning" || id == prefix+"warning"
                    return matched && (shown.request.content.userInfo["readingID"] as? String) == source
                        && Date().timeIntervalSince(shown.date) < (item.kind == .urgent ? 3500 : 86000)
                }
                if recent { continue }
                let ongoing = prefix + (item.key == "urgentNow" ? "urgentHourly" : "warning")
                if let previous = existing[ongoing], previous.trigger?.repeats == true,
                   (previous.content.userInfo["readingID"] as? String) == source, (previous.content.userInfo["meterName"] as? String) == name { continue }
            }
            if let previous = existing[item.id],
               previous.trigger?.repeats == item.repeats,
               (previous.content.userInfo["readingID"] as? String) == source, (previous.content.userInfo["meterName"] as? String) == name {
                if item.repeats, let trigger = previous.trigger as? UNTimeIntervalNotificationTrigger,
                   abs(trigger.timeInterval - item.delay) < 0.5 { continue }
                if let oldTrigger = previous.trigger as? UNTimeIntervalNotificationTrigger,
                   let when = oldTrigger.nextTriggerDate(), abs(when.timeIntervalSinceNow - item.delay) < 10 { continue }
            }
            // Identical request IDs update in place, leaving other floors' timers intact.
            do {
                try await center.add(request(for:item,source:source,name:name))
                if item.key == "warningNow" {
                    UserDefaults.standard.set(source,forKey:stampKey)
                    UserDefaults.standard.set(Date().timeIntervalSince1970,forKey:stampKey+".date")
                }
            }
            catch { Diagnostics.shared.note("notice.scheduleFailed",item.floor,(error as NSError).code); scheduleError = error.localizedDescription }
        }
    }
}
