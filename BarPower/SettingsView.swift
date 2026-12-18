import SwiftUI
import UserNotifications
import UniformTypeIdentifiers
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var store: MeterStore
    @EnvironmentObject private var reminders: ReminderManager
    @State private var draft = MeterSettings()
    @State private var exporting = false
    @State private var importing = false
    @State private var backup: MeterBackup?
    @State private var pendingRestore: MeterBook?
    @State private var info: String?
    @State private var loaded = false
    @State private var editMeter: MeterProfile?
    @State private var addMeter = false

    var body: some View {
        Form {
            Section("电表与电价") {
                ForEach(store.book.settings.profiles) { item in
                    Button { editMeter = item } label: {
                        HStack {
                            Text(item.name).foregroundStyle(.primary)
                            Spacer()
                            Text("\(item.price.priceText) 元/度").foregroundStyle(.secondary)
                            Image(systemName:"chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
                Button { addMeter = true } label: { Label("添加电表",systemImage:"plus") }
            }
            Section {
                Toggle("开启电费提醒", isOn: $draft.notificationEnabled)
                LabeledContent("系统通知权限", value: reminders.statusText)
                if reminders.authorization == .notDetermined {
                    Button("授权系统通知") { Task { await reminders.requestPermission(book: store.book) } }
                }
                if reminders.authorization == .denied {
                    Button("前往系统设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
                Button("发送测试提醒（2 秒后）") {
                    Task { await reminders.sendTest() }
                }
                .disabled(![.authorized, .provisional, .ephemeral].contains(reminders.authorization))
            } header: { Text("通知") } footer: {
                Text("通知由 iPhone 本地调度，不需要联网。实际进入紧急状态后，每小时重复提醒，直到标记已交费。尚未进入紧急状态时，每表最多预排 28 次小时提醒，多表共享通知额度。打开 App 会重新安排。系统专注模式、通知权限或签名失效可能影响展示。")
            }
            Section("普通预警 · 每日") {
                numeric("剩余电量（度）", value: $draft.warningKWh)
                numeric("剩余天数", value: $draft.warningDays)
            }
            Section("紧急预警 · 每小时") {
                numeric("剩余电量（度）", value: $draft.urgentKWh)
                numeric("剩余天数", value: $draft.urgentDays)
            }
            Section("经营参数") {
                Toggle("预测稳定时减少抄表提醒",isOn:Binding(
                    get:{ draft.quietWhenForecasting ?? false },set:{ draft.quietWhenForecasting = $0 }))
                Text("开启后，有全天样本或能区分营业和闭店耗电的电表会跳过定期抄表提醒。低电量预警照常发送。")
                    .font(.caption).foregroundStyle(.secondary)
                numeric("读数更新间隔（小时）", value: $draft.staleHours)
                Stepper("营业开始：\(String(format: "%02d:00", draft.openHour))", value: $draft.openHour, in: 0...23)
                Stepper("营业结束：\(String(format: "%02d:00", draft.closeHour))", value: $draft.closeHour, in: 0...23)
                LabeledContent("经营时区", value: "北京时间")
            }
            DiagnosticsSection()
            Section("数据备份") {
                Button {
                    backup = MeterBackup(book: store.book)
                    exporting = true
                } label: { Label("导出 JSON 备份", systemImage: "square.and.arrow.up") }
                Button {
                    importing = true
                } label: { Label("恢复 JSON 备份", systemImage: "square.and.arrow.down") }
                Text("抄表记录存储在设备本地。重新安装或更换证书前请导出备份。恢复会替换当前记录。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "1.1.2")
                Text("预测来源是你确认过的读数与充值记录，不是电表的联网实时数据。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("设置")
        .sheet(item:$editMeter) { profile in NavigationStack { MeterEditor(profile) } }
        .sheet(isPresented:$addMeter) { NavigationStack { MeterEditor() } }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    guard draft.warningKWh >= draft.urgentKWh, draft.warningDays >= draft.urgentDays, draft.staleHours >= 1 else {
                        info = "普通预警阈值必须大于等于紧急阈值，更新间隔至少一小时。"
                        return
                    }
                    if store.updateSettings(draft) { info = "设置已保存，已重新安排预警。" }
                }
                .disabled(draft == store.book.settings)
            }
        }
        .onAppear { if !loaded { draft = store.book.settings; loaded = true } }
        .onChange(of: store.book.settings) { before, s in
            var adjusted = before
            adjusted.meters = s.meters
            if adjusted == s { draft.meters = s.meters } else { draft = s }
        }
        .fileExporter(isPresented: $exporting, document: backup, contentType: .json, defaultFilename: "BarPower-Backup") { result in
            if case .failure(let error) = result { info = "备份导出失败：\(error.localizedDescription)" }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                let value = try JSONDecoder().decode(MeterBook.self, from: data)
                guard value.validated() else { throw CocoaError(.fileReadCorruptFile) }
                pendingRestore = value
            } catch { info = "无法恢复备份：\(error.localizedDescription)" }
        }
        .confirmationDialog("恢复备份并替换当前记录？", isPresented: Binding(
            get: { pendingRestore != nil },
            set: { if !$0 { pendingRestore = nil } }
        ), titleVisibility: .visible, presenting: pendingRestore) { value in
            Button("恢复备份", role: .destructive) {
                if store.replace(with: value) { draft = value.settings; info = "恢复成功。" }
                pendingRestore = nil
            }
            Button("取消", role: .cancel) { pendingRestore = nil }
        } message: { value in
            Text("备份包含 \(value.readings.count) 条抄表记录和 \(value.recharges.count) 条缴费记录。")
        }
        .alert("电力管家", isPresented: Binding(get: { info != nil }, set: { if !$0 { info = nil } })) {
            Button("确定", role: .cancel) { info = nil }
        } message: { Text(info ?? "") }
    }

    private func numeric(_ label: String, value: Binding<Double>) -> some View {
        LabeledContent(label) {
            TextField("数值", value: value, format: .number.precision(.fractionLength(0...2)))
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .frame(maxWidth: 125)
        }
    }
}
