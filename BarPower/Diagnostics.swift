import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import UIKit

@MainActor
final class Diagnostics {
    static let shared = Diagnostics()
    private let url: URL
    private var trail: DiagnosticTrail
    private let writer = DispatchQueue(label:"barpower.diagnostics.writer",qos:.utility)
    private var errorWriting = false

    private init() {
        let dir = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0]
        url = dir.appendingPathComponent("BarPower-Events.json")
        if let data = try? Data(contentsOf:url), let saved = try? JSONDecoder().decode(DiagnosticTrail.self,from:data) {
            trail = saved
        } else { trail = DiagnosticTrail() }
    }
    // Use event codes and counts only. Never pass error descriptions, OCR or UI input.
    func note(_ code: String, _ meter: MeterFloor? = nil, _ count: Int? = nil) {
        trail.record(code,meter:meter,count:count)
        let snapshot = trail
        let destination = url
        writer.async {
            do {
                try JSONEncoder().encode(snapshot).write(to:destination,options:.atomic)
            } catch { Task { @MainActor in Diagnostics.shared.errorWriting = true } }
        }
    }

    func export(book:MeterBook,details:Bool) async throws -> Data {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        let bundle = Bundle.main
        var metadata = [
            "version":bundle.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "?",
            "build":bundle.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "?",
            "sdk":bundle.object(forInfoDictionaryKey:"DTSDKName") as? String ?? "?",
            "system":UIDevice.current.systemVersion,
            "timestampFormat":"UTC ISO-8601",
            "localZone":TimeZone.current.identifier,
            "eventWriteFailed":String(errorWriting)
        ]
        metadata["authorization"] = String(describing:settings.authorizationStatus)
        metadata["alerts"] = String(describing:settings.alertSetting)
        metadata["sounds"] = String(describing:settings.soundSetting)
        metadata["lockScreen"] = String(describing:settings.lockScreenSetting)
        metadata["center"] = String(describing:settings.notificationCenterSetting)
        var report = DiagnosticReport(book:book,trail:trail,metadata:metadata,details:details)
        func notice(_ req: UNNotificationRequest, date: Date?) -> DiagnosticReport.Notice? {
            if req.identifier == "power.test" {
                return .init(meter:"test",kind:"test",date:date,recurring:false)
            }
            guard let raw = req.content.userInfo["floor"] as? String,let id = MeterFloor(rawValue:raw),
                  let alias = DiagnosticReport.alias(id,in:book) else { return nil }
            let prefix = "power.\(raw)."
            guard req.identifier.hasPrefix(prefix) else { return nil }
            let key = String(req.identifier.dropFirst(prefix.count))
            return .init(meter:alias,kind:key,date:date,recurring:req.trigger?.repeats ?? false)
        }
        report.pending = pending.compactMap { req in
            notice(req,date:(req.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate())
        }
        report.delivered = delivered.compactMap { notice($0.request,date:$0.date) }
        return try report.encoded()
    }
}

private struct DiagnosticFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data:Data) { self.data = data }
    init(configuration:ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration:WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents:data)
    }
}

struct DiagnosticsSection: View {
    @EnvironmentObject private var store: MeterStore
    @State private var details = false
    @State private var file: DiagnosticFile?
    @State private var exporting = false
    @State private var preparing = false
    @State private var error: String?
    @State private var filename = "BarPower-Diagnostics"

    var body: some View {
        Section {
            Toggle("附带读数和交费明细",isOn:$details).disabled(preparing)
            Button {
                let include = details
                let snapshot = store.book
                preparing = true
                Task { @MainActor in
                    defer { preparing = false }
                    do {
                        let data = try await Diagnostics.shared.export(book:snapshot,details:include)
                        file = DiagnosticFile(data:data)
                        filename = "BarPower-Diagnostics-" + (include ? "WithLedger-" : "") + String(Int(Date().timeIntervalSince1970))
                        exporting = true
                    } catch { self.error = "生成失败，请重试。" }
                }
            } label: {
                if preparing { ProgressView("整理中") }
                else { Label("导出诊断日志",systemImage:"doc.text.magnifyingglass") }
            }.disabled(preparing)
        } header: { Text("问题排查") } footer: {
            Text(details
                 ? "将包含每块表的读数、电价、交费金额和时间。电表用编号代替，不含照片、店名和备注。仅发给你信任的人。"
                 : "仅保留最近 240 条操作及提醒状态。默认不含具体读数、金额、照片、店名或备注。保存到「文件」后可手动分享，不会自动上传。诊断日志不能用于恢复数据。")
        }
        .fileExporter(isPresented:$exporting,document:file,contentType:.json,defaultFilename:filename) { result in
            if case .failure(let e) = result { error = e.localizedDescription }
            details = false
            file = nil
        }
        .alert("诊断日志",isPresented:Binding(get:{error != nil},set:{if !$0 {error = nil}})) {
            Button("知道了",role:.cancel) {}
        } message: { Text(error ?? "") }
    }
}
