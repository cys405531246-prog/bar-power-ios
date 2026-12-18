import SwiftUI
import UserNotifications
import UIKit

private enum RootSheet: Identifiable {
    case reading(MeterFloor)
    case recharge(MeterFloor)
    case edit(MeterReading)
    var id: String {
        switch self {
        case .reading(let floor): return "reading-" + floor.rawValue
        case .recharge(let floor): return "recharge-" + floor.rawValue
        case .edit(let reading): return "edit-" + reading.id.uuidString
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: MeterStore
    @EnvironmentObject private var reminders: ReminderManager
    @EnvironmentObject private var bridge: ReminderBridge
    @State private var selectedTab = 0
    @State private var sheet: RootSheet?
    @State private var paidFloor: MeterFloor?

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                DashboardView(onRead: { sheet = .reading($0) }, onPaid: { sheet = .recharge($0) })
            }
            .tabItem { Label("总览", systemImage: "bolt.circle") }.tag(0)
            NavigationStack { UsageView() }.tabItem { Label("用电", systemImage: "chart.bar.xaxis") }.tag(1)
            NavigationStack {
                HistoryView(onNew: { sheet = .reading($0) }, onEdit: { sheet = .edit($0) })
            }.tabItem { Label("记录", systemImage: "clock.arrow.circlepath") }.tag(2)
            NavigationStack { SettingsView() }.tabItem { Label("设置", systemImage: "gearshape") }.tag(3)
        }
        .tint(PowerTheme.mint)
        .sheet(item: $sheet) { selection in
            NavigationStack {
                switch selection {
                case .reading(let floor): ReadingForm(initialFloor: floor)
                case .recharge(let floor): RechargeForm(initialFloor: floor)
                case .edit(let reading): ReadingForm(initialFloor: reading.floor, existing: reading)
                }
            }
        }
        .onChange(of: bridge.action, initial: true) { _, action in
            guard let action else { return }
            bridge.action = nil
            selectedTab = 0
            switch action.kind {
            case .paid:
                // Ignore taps on an old alert after an intervening payment
                // or a newer reading, without silencing the other meter.
                guard !store.book.pendingReadingAfterPayment(action.floor),
                      let reading = store.book.lastReading(action.floor),
                      action.readingID == nil || action.readingID == reading.id.uuidString else {
                    reminders.dismissDeliveredFloor(action.floor)
                    return
                }
                if store.addRecharge(floor: action.floor, amount: nil, addedKWh: nil, afterBalance: nil, note: "通知中标记已交费") {
                    reminders.dismissDeliveredFloor(action.floor)
                    paidFloor = action.floor
                }
            case .read:
                sheet = .reading(action.floor)
            }
        }
        .onChange(of: store.book.readings.count) { old, new in
            if old == 0 && new > 0 && store.book.settings.notificationEnabled && reminders.authorization == .notDetermined {
                Task { await reminders.requestPermission(book: store.book) }
            }
        }
        .alert("已记录缴费", isPresented: Binding(
            get: { paidFloor != nil },
            set: { if !$0 { paidFloor = nil } }
        ), presenting: paidFloor) { floor in
            Button("更新剩余电量") { paidFloor = nil; sheet = .reading(floor) }
            Button("稍后抄表", role: .cancel) { paidFloor = nil }
        } message: { floor in
            Text("\(floor.name)的旧低电量提醒已停止。请补拍缴费后的电表，以便重新预测。")
        }
    }
}

struct DashboardView: View {
    @EnvironmentObject private var store: MeterStore
    @EnvironmentObject private var reminders: ReminderManager
    let onRead: (MeterFloor) -> Void
    let onPaid: (MeterFloor) -> Void
    private let columns = [GridItem(.adaptive(minimum: 315), spacing: 14, alignment: .top)]

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 60)) { context in
            let now = context.date
            let forecasts = MeterFloor.allCases.map { MeterMath.forecast(book: store.book, floor: $0, now: now) }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("电力总览").font(.largeTitle.bold())
                            Text("一楼与二楼独立监控").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(PowerTheme.mint)
                            .padding(13)
                            .background(PowerTheme.mint.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    }
                    if forecasts.contains(where: { $0.level == .urgent }) {
                        HStack(spacing: 11) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(PowerTheme.critical)
                            Text("存在紧急电量预警，请优先充值").font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                        .padding(14).background(PowerTheme.critical.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    }
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(forecasts, id: \.floor) { forecast in
                            MeterCard(forecast: forecast, settings: store.book.settings,
                                      onRead: { onRead(forecast.floor) }, onPaid: { onPaid(forecast.floor) })
                        }
                    }
                    notificationPanel
                    Panel {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("本月用电", systemImage: "chart.bar")
                                    .font(.headline)
                                Spacer()
                                Text("按抄表区间统计").font(.caption).foregroundStyle(.secondary)
                            }
                            HStack {
                                let total = MeterFloor.allCases.map { MeterMath.monthlyUsed(book: store.book, floor: $0, now: now) }.reduce(0, +)
                                StatCell(label: "累计耗电", value: total.kwhText, unit: "度")
                                Divider()
                                StatCell(label: "估算电费", value: (total * store.book.settings.pricePerKWh).moneyText)
                            }
                            Text("每层至少抄表两次。充值度数未知时跳过该区间。")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: 1000)
                .frame(maxWidth: .infinity)
            }
            .background(PowerTheme.background)
        }
        .navigationBarHidden(true)
    }

    private var notificationPanel: some View {
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "bell.badge").foregroundStyle(PowerTheme.mint)
                        .font(.title2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("电费提醒").font(.headline)
                        Text(store.book.settings.notificationEnabled ? reminders.statusText : "已关闭").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if reminders.authorization == .denied && store.book.settings.notificationEnabled {
                        Link("去设置", destination: URL(string: UIApplication.openSettingsURLString)!)
                    } else if reminders.authorization == .notDetermined && store.book.settings.notificationEnabled {
                        Button("开启") { Task { await reminders.requestPermission(book: store.book) } }
                            .buttonStyle(.borderedProminent)
                    }
                }
                Text("普通预警：\(store.book.settings.warningKWh.kwhText) 度 / \(store.book.settings.warningDays.kwhText) 天；紧急预警：\(store.book.settings.urgentKWh.kwhText) 度 / \(store.book.settings.urgentDays.kwhText) 天，每小时提醒。")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = reminders.scheduleError {
                    Text("通知调度：\(error)").font(.caption2).foregroundStyle(PowerTheme.critical)
                }
            }
        }
    }
}

struct MeterCard: View {
    let forecast: MeterForecast
    let settings: MeterSettings
    let onRead: () -> Void
    let onPaid: () -> Void
    var tint: Color { PowerTheme.tint(forecast.level) }

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Label(forecast.floor.name, systemImage: forecast.floor == .one ? "1.circle.fill" : "2.circle.fill")
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Text(PowerTheme.label(forecast.level))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(tint.opacity(0.12), in: Capsule())
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(forecast.shownBalance?.kwhText ?? "—")
                            .font(.system(size: 40, weight: .semibold, design: .rounded))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                        Text("度").font(.subheadline).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    if forecast.pendingAfterPayment {
                        Text("缴费已记录，请更新充值后读数").foregroundStyle(.secondary).font(.caption)
                    } else if let read = forecast.reading {
                        Text(forecast.estimatedBalance == nil ? "最近实测 · \(read.date.meterDateText)" : "估算余额 · 实测 \(read.balance.kwhText) 度 / \(read.date.meterDateText)")
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2)
                    } else {
                        Text("拍摄电表或手动录入首次余额").font(.caption).foregroundStyle(.secondary)
                    }
                    if let age = forecast.ageHours, age >= settings.staleHours && !forecast.pendingAfterPayment {
                        Label("读数已过期，预测仅供参考", systemImage: "clock.badge.exclamationmark")
                            .font(.caption2).foregroundStyle(PowerTheme.warning)
                    }
                }
                Divider()
                HStack(alignment: .top, spacing: 10) {
                    StatCell(label: "预计可用", value: forecast.daysLeft.map { $0.kwhText } ?? "—", unit: "天")
                    Divider()
                    StatCell(label: "日均耗电", value: forecast.rate.map { $0.daily.kwhText } ?? "—", unit: "度")
                }
                if let date = forecast.projectedEmpty {
                    Text("预计用尽：\(date.meterDateText)").font(.caption).foregroundStyle(tint)
                }
                if !forecast.pendingAfterPayment, let rate = forecast.rate {
                    if rate.split {
                        Text("营业 \(rate.operatingHourly?.kwhText ?? "—") 度/时 · 闭店 \(rate.closedHourly?.kwhText ?? "—") 度/时")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else if rate.tentative {
                        Text("短时样本（\(rate.sampleHours.kwhText) 小时），全天预测可能偏高或偏低")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 10) {
                    Button(action: onRead) {
                        Label("拍照 / 录入", systemImage: "camera.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 7)
                    }
                    .buttonStyle(.borderedProminent).tint(PowerTheme.mint)
                    Button(action: onPaid) {
                        Label("已交费", systemImage: "checkmark.circle")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 7)
                    }
                    .buttonStyle(.bordered).tint(PowerTheme.mint)
                }
            }
        }
    }
}
