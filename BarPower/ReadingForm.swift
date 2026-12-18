import SwiftUI
import PhotosUI
import UIKit

struct ReadingForm: View {
    @EnvironmentObject private var store: MeterStore
    @Environment(\.dismiss) private var dismiss
    @State private var floor: MeterFloor
    @State private var value = ""
    @State private var date = Date()
    @State private var source: ReadingSource = .manual
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var candidates: [OCRCandidate] = []
    @State private var scanning = false
    @State private var camera = false
    @State private var message: String?
    @State private var scanID = UUID()
    @FocusState private var focused: Bool
    private let original: MeterReading?

    init(initialFloor: MeterFloor, existing: MeterReading? = nil) {
        original = existing
        _floor = State(initialValue: existing?.floor ?? initialFloor)
        if let existing {
            _value = State(initialValue: String(format: "%.2f", existing.balance))
            _date = State(initialValue: existing.date)
            _source = State(initialValue: existing.source)
        }
    }
    var parsed: Double? { AmountParser.value(value) }

    var body: some View {
        Form {
            Section("楼层") {
                Picker("电表", selection: $floor) {
                    ForEach(MeterFloor.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                HStack(spacing: 12) {
                    Button {
                        if UIImagePickerController.isSourceTypeAvailable(.camera) { camera = true }
                        else { message = "此设备摄像头不可用，请从相册选择。"}
                    } label: {
                        Label("拍电表", systemImage: "camera.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(PowerTheme.mint)
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label("选照片", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxHeight: 235).frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                if scanning {
                    HStack { ProgressView(); Text("正在识别电表数字…").foregroundStyle(.secondary) }
                }
                if !candidates.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("识别结果（点选或在下方手动更正）").font(.caption).foregroundStyle(.secondary)
                        ForEach(candidates.prefix(5)) { candidate in
                            Button {
                                value = candidate.text
                                source = .photo
                            } label: {
                                HStack {
                                    Text(candidate.text).monospacedDigit().font(.body.weight(.medium))
                                    Spacer()
                                    if value == candidate.text { Image(systemName: "checkmark.circle.fill").foregroundStyle(PowerTheme.mint) }
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
            } header: { Text("拍照识别") } footer: {
                Text("尽量靠近数字显示区域，减少玻璃反光。红色数码管可能识别不准，保存前请确认小数点与楼层。照片仅在设备内处理。")
            }
            Section("剩余电量") {
                HStack {
                    TextField("输入仪表余量", text: $value)
                        .keyboardType(.decimalPad)
                        .font(.system(.title2, design: .rounded, weight: .semibold))
                        .monospacedDigit()
                        .focused($focused)
                    Text("度").foregroundStyle(.secondary)
                }
                DatePicker("抄表时间", selection: $date, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                if let previous = store.book.lastReading(floor), let parsed, parsed > previous.balance, date > previous.date {
                    Text("读数高于上次，若刚充值请先记录缴费；未记录的增量不会被当作负耗电。")
                        .font(.caption).foregroundStyle(PowerTheme.warning)
                }
            }
        }
        .navigationTitle(original == nil ? "录入电量" : "修改读数")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    guard let parsed else { return }
                    let saved: Bool
                    if let original {
                        saved = store.updateReading(original.id, floor: floor, balance: parsed, date: date, source: source)
                    } else {
                        saved = store.addReading(floor: floor, balance: parsed, date: date, source: source)
                    }
                    if saved { dismiss() }
                }.disabled(parsed == nil || scanning)
            }
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { focused = false } }
        }
        .fullScreenCover(isPresented: $camera) {
            CameraCapture(onPhoto: { photo in camera = false; scan(photo) },
                          onCancel: { camera = false })
                .ignoresSafeArea()
        }
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            Task {
                do {
                    guard let bytes = try await item.loadTransferable(type: Data.self), let photo = UIImage(data: bytes) else {
                        message = "无法读取这张图片。"; return
                    }
                    scan(photo)
                } catch { message = "读取照片失败：\(error.localizedDescription)" }
            }
        }
        .alert("拍照识别", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("确定", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
    }

    private func scan(_ photo: UIImage) {
        let token = UUID()
        scanID = token
        image = photo
        candidates = []
        value = ""
        scanning = true
        source = .photo
        if original == nil { date = Date() }
        focused = false
        Task {
            let values = await MeterOCR.recognize(photo)
            guard scanID == token else { return }
            scanning = false
            candidates = values
            if let best = values.first {
                value = best.text
            } else {
                source = .manual
                message = "没有可靠识别出数字，请在下方手动录入。"
            }
        }
    }
}

struct RechargeForm: View {
    @EnvironmentObject private var store: MeterStore
    @EnvironmentObject private var reminders: ReminderManager
    @Environment(\.dismiss) private var dismiss
    @State private var floor: MeterFloor
    @State private var date = Date()
    @State private var amount = ""
    @State private var added = ""
    @State private var balance = ""
    @State private var note = ""
    @FocusState private var focused: Bool

    init(initialFloor: MeterFloor) { _floor = State(initialValue: initialFloor) }

    private func valid(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || AmountParser.value(value) != nil
    }

    var body: some View {
        Form {
            Section("楼层") {
                Picker("电表", selection: $floor) {
                    ForEach(MeterFloor.allCases) { Text($0.name).tag($0) }
                }.pickerStyle(.segmented)
                DatePicker("缴费时间", selection: $date, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
            }
            Section {
                LabeledContent("实付金额（元）") {
                    TextField("可不填", text: $amount).keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing).focused($focused)
                }
                LabeledContent("充值增加（度）") {
                    TextField("可不填", text: $added).keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing).focused($focused)
                }
                LabeledContent("充值后剩余（度）") {
                    TextField("可稍后抄表", text: $balance).keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing).focused($focused)
                }
                TextField("备注（选填）", text: $note)
            } header: { Text("缴费记录") } footer: {
                Text("确认已交费后，停止该楼层旧的低电量预警。如果没有填充值后余额，系统会等待下一次抄表后再重新预测。填写实际充值度数可以保留跨充值区间的耗电统计。")
            }
            Section {
                Button {
                    if store.addRecharge(floor: floor, date: date, amount: AmountParser.value(amount),
                                         addedKWh: AmountParser.value(added), afterBalance: AmountParser.value(balance), note: note) {
                        reminders.dismissDeliveredFloor(floor)
                        dismiss()
                    }
                } label: {
                    Label("确认已交费", systemImage: "checkmark.circle.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(PowerTheme.mint)
                .disabled(!valid(amount) || !valid(added) || !valid(balance))
            }
        }
        .navigationTitle("已交费")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { focused = false } }
        }
    }
}
