import SwiftUI
import UserNotifications
import UIKit

private enum RootSheet: Identifiable {
    case reading(MeterFloor)
    case recharge(MeterFloor)
    case edit(MeterReading)
    case addMeter
    case editMeter(MeterProfile)
    case complete(Recharge)
    var id: String {
        switch self {
        case .reading(let floor): return "reading-" + floor.rawValue
        case .recharge(let floor): return "recharge-" + floor.rawValue
        case .addMeter: return "new-meter"
        case .editMeter(let profile): return "edit-meter-" + profile.id.rawValue
        case .complete(let payment): return "complete-" + payment.id.uuidString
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
                DashboardView(onAdd:{ sheet = .addMeter },onEditMeter:{ sheet = .editMeter($0) },onRead: { sheet = .reading($0) }, onPaid: { id in
                    if let marker = store.book.incompletePayment(id) { sheet = .complete(marker) }
                    else { sheet = .recharge(id) }
                })
            }
            .tabItem { Label("总览", systemImage: "bolt.circle") }.tag(0)
            NavigationStack { UsageView() }.tabItem { Label("用电", systemImage: "chart.bar.xaxis") }.tag(1)
            NavigationStack {
                HistoryView(onComplete:{ sheet = .complete($0) },onNew: { sheet = .reading($0) }, onEdit: { sheet = .edit($0) })
            }.tabItem { Label("记录", systemImage: "clock.arrow.circlepath") }.tag(2)
            NavigationStack { SettingsView() }.tabItem { Label("设置", systemImage: "gearshape") }.tag(3)
        }
        .tint(PowerTheme.mint)
        .sheet(item: $sheet) { selection in
            NavigationStack {
                switch selection {
                case .addMeter: MeterEditor()
                case .editMeter(let profile): MeterEditor(profile)
                case .complete(let item): RechargeForm(initialFloor:item.floor,completing:item)
                case .reading(let floor): ReadingForm(initialFloor: floor)
                case .recharge(let floor): RechargeForm(initialFloor: floor)
                case .edit(let reading): ReadingForm(initialFloor: reading.floor, existing: reading)
                }
            }
        }
        .onChange(of: bridge.action, initial: true) { _, action in
            guard let action else { return }
            bridge.action = nil
            guard store.book.floors.contains(action.floor) else { return }
            selectedTab = 0
            switch action.kind {
            case .paid:
                // Ignore taps on an old alert after an intervening payment
                // or a newer reading, without silencing the other meter.
                let now = Date()
                guard store.book.canAcknowledge(action.floor,source:action.readingID,now:now) else {
                    Diagnostics.shared.note("notice.outdated",action.floor)
                    reminders.refresh(store.book)
                    return
                }
                let price = store.book.settings.price(action.floor)
                let marker = Recharge(floor:action.floor,date:now,amount:nil,addedKWh:nil,
                                      note:"通知中标记已交费",markerPrice:price > 0 ? price : nil)
                if store.saveRecharge(marker) {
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
            Button("输入交费金额") {
                paidFloor = nil
                if let charge = store.book.incompletePayment(floor) { sheet = .complete(charge) }
            }
            Button("更新剩余电量") { paidFloor = nil; sheet = .reading(floor) }
            Button("稍后填写", role: .cancel) { paidFloor = nil }
        } message: { floor in
            Text("\(store.book.settings.name(floor))的旧预警已停止。输入金额就能按本表电价换算。")
        }
    }
}

struct DashboardView: View {
    @EnvironmentObject private var store: MeterStore
    @EnvironmentObject private var reminders: ReminderManager
    let onAdd: () -> Void
    let onEditMeter: (MeterProfile) -> Void
    let onRead: (MeterFloor) -> Void
    let onPaid: (MeterFloor) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    private func columns(available: CGFloat) -> [GridItem] {
        let count = !typeSize.isAccessibilitySize && available >= 550 ? 2 : 1
        return Array(repeating: GridItem(.flexible(minimum:0),spacing:14,alignment:.top),count:count)
    }

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 60)) { context in
            let now = context.date
            let forecasts = store.book.floors.map { MeterMath.forecast(book: store.book, floor: $0, now: now) }
            GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("电力总览").font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.72)
                            Text("共 \(store.book.floors.count) 块电表").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(action:onAdd) {
                            Label("添加电表",systemImage:"plus")
                                .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8).padding(.vertical,4)
                        }.buttonStyle(.bordered).tint(PowerTheme.mint)
                    }
                    if forecasts.contains(where: { $0.level == .urgent }) {
                        HStack(spacing: 11) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(PowerTheme.critical)
                            Text("请优先充值 " + forecasts.filter { $0.level == .urgent }.map { store.book.settings.name($0.floor) }.joined(separator:"、")).font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                        .padding(14).background(PowerTheme.critical.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    }
                    LazyVGrid(columns: columns(available:viewport.size.width), spacing: 14) {
                        ForEach(forecasts, id: \.floor) { forecast in
                            MeterCard(forecast: forecast, settings: store.book.settings, needsAmount:store.book.incompletePayment(forecast.floor) != nil,
                                      onEdit: { if let profile = store.book.settings.profile(forecast.floor) { onEditMeter(profile) } },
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
                                let total = store.book.floors.map { MeterMath.monthlyUsed(book: store.book, floor: $0, now: now) }.reduce(0, +)
                                StatCell(label: "累计耗电", value: total.kwhText, unit: "度")
                                Divider()
                                StatCell(label: "估算电费", value: MeterMath.monthlyCost(book:store.book, floors:store.book.floors, now:now).moneyText)
                            }
                            Text("每块表按各自电价计费。缺少充值度数的区间会跳过。")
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
        }
        .toolbar(.hidden, for:.navigationBar)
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
    let needsAmount: Bool
    let onEdit: () -> Void
    let onRead: () -> Void
    let onPaid: () -> Void
    var tint: Color { PowerTheme.tint(forecast.level) }

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Button(action:onEdit) {
                        HStack(spacing:6) {
                            Text(settings.name(forecast.floor)).font(.title3.weight(.semibold)).multilineTextAlignment(.leading)
                            Image(systemName:"pencil").font(.caption).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                    .accessibilityLabel("编辑\(settings.name(forecast.floor))名称和电价")
                    Spacer()
                    Text(forecast.unadjustedTotal != nil && forecast.level == .unknown ? "未扣耗电" : PowerTheme.label(forecast.level))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(tint.opacity(0.12), in: Capsule()).fixedSize()
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(forecast.shownBalance?.kwhText ?? "—")
                            .font(.system(size: 40, weight: .semibold, design: .rounded))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                        Text("度").font(.subheadline).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text("\(settings.price(forecast.floor).priceText) 元/度").font(.caption).foregroundStyle(.secondary)
                    }
                    if forecast.pendingAfterPayment {
                        Text(forecast.reading == nil ? "交费已记录，请录入首次实测余量" : "点下方补填金额，或重新抄表").foregroundStyle(.secondary).font(.caption)
                    } else if forecast.unadjustedTotal != nil {
                        Text("上次实测加充值，未扣期间用电。请补抄一次校准。").foregroundStyle(PowerTheme.warning).font(.caption)
                    } else if let read = forecast.reading {
                        Text(forecast.estimatedBalance == nil ? "最近实测 · \(read.date.meterDateText)" : "估算余额 · 实测 \(read.balance.kwhText) 度 / \(read.date.meterDateText)")
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2)
                    } else {
                        Text("拍摄电表或手动录入首次余额").font(.caption).foregroundStyle(.secondary)
                    }
                    if forecast.credited > 0 && !forecast.pendingAfterPayment {
                        Text("已计入上次抄表后充值 +\(forecast.credited.kwhText) 度").font(.caption2).foregroundStyle(PowerTheme.mint)
                    }
                    if let age = forecast.ageHours, age >= settings.staleHours && !forecast.pendingAfterPayment {
                        Label("距上次抄表已有一段时间，预测仅供参考", systemImage: "clock.badge.exclamationmark")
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
                        Label("录电量", systemImage: "camera.fill")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.72).frame(maxWidth: .infinity).padding(.vertical, 7)
                    }
                    .buttonStyle(.borderedProminent).tint(PowerTheme.mint)
                    Button(action: onPaid) {
                        Label(needsAmount ? "补填金额" : "已交费", systemImage: "checkmark.circle")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.72).frame(maxWidth: .infinity).padding(.vertical, 7)
                    }
                    .buttonStyle(.bordered).tint(PowerTheme.mint)
                }
            }
        }
    }
}
