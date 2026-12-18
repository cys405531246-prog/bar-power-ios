import SwiftUI
import PhotosUI
import UIKit

struct ReadingForm: View {
    @EnvironmentObject private var store: MeterStore
    @Environment(\.dismiss) private var dismiss
    @State private var floor: MeterFloor
    @State private var session: EntrySession<UIImage>
    @State private var cameraFloor: MeterFloor?
    @State private var confirmBatch = false
    @State private var committed = false
    @State private var message: String?
    @FocusState private var focused: Bool
    private let original: MeterReading?

    init(initialFloor: MeterFloor, existing: MeterReading? = nil) {
        original = existing
        let target = existing?.floor ?? initialFloor
        _floor = State(initialValue:target)
        var model = EntrySession<UIImage>()
        if let existing {
            model[target] = .init(value:String(format:"%.2f",existing.balance),date:existing.date,source:existing.source)
        } else { model[target] = EntryDraft() }
        _session = State(initialValue:model)
    }
    private var settings: MeterSettings { store.book.settings }
    private var pending: [MeterFloor] { session.pending(store.book.floors) }
    private var ready: [MeterReading]? { session.records(store.book.floors) }
    private var summary: String {
        pending.map { id in
            let d = session[id]
            return settings.name(id) + "  " + (d.token != nil ? "识别中" : d.parsed.map { $0.kwhText + " 度" } ?? "待确认")
        }.joined(separator:"\n")
    }
    var body: some View {
        Form {
            Section {
                if original == nil {
                    MeterSelector(settings:settings,selected:$floor)
                } else {
                    LabeledContent("电表",value:settings.name(floor))
                }
                if pending.count > 1 || (pending.count == 1 && pending.first != floor) {
                    Text(summary).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            } footer: {
                if original == nil && store.book.floors.count > 1 {
                    Text("可切换电表继续录入，每块表分别保留照片和数字。")
                }
            }
            photoSection(floor)
            readingSection(floor)
        }
        .navigationTitle(original == nil ? "录入电量" : "修改读数")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement:.confirmationAction) {
                Button(pending.count > 1 ? "保存 \(pending.count) 条" : "保存") {
                    focused = false
                    if pending.count > 1 || pending.first != floor { confirmBatch = true }
                    else { save() }
                }.disabled(ready == nil || committed)
            }
            ToolbarItemGroup(placement:.keyboard) { Spacer(); Button("完成") { focused = false } }
        }
        .onChange(of:floor) { _, id in
            focused = false
            if !session[id].started { session[id] = EntryDraft() }
        }
        .fullScreenCover(item:$cameraFloor) { target in
            CameraCapture(onPhoto:{ photo in
                cameraFloor = nil
                Diagnostics.shared.note("camera.received",target)
                let token = session.begin(target,at:original == nil ? Date() : nil)
                scan(photo,for:target,token:token)
            },onCancel:{ cameraFloor = nil }).ignoresSafeArea()
        }
        .alert("核对电表和读数",isPresented:$confirmBatch) {
            Button("确认保存") { save() }
            Button("返回检查",role:.cancel) {}
        } message: { Text(summary) }
        .alert("电力管家",isPresented:Binding(get:{ message != nil },set:{ if !$0 { message = nil } })) {
            Button("知道了",role:.cancel) {}
        } message: { Text(message ?? "") }
    }

    private func save() {
        guard !committed, let values = ready else { return }
        let ok: Bool
        if let original,let row = values.first {
            ok = store.updateReading(original.id,floor:row.floor,balance:row.balance,date:row.date,source:row.source)
        } else { ok = store.addReadings(values) }
        if ok { committed = true; dismiss() } else { message = store.errorMessage }
    }

    // Capture the ID as a value before the picker starts loading an iCloud item.
    private func selection(for target: MeterFloor) -> Binding<PhotosPickerItem?> {
        Binding(get:{ nil },set:{ item in
            guard let item else { return }
            Diagnostics.shared.note("photo.selected",target)
            focused = false
            let token = session.begin(target,at:original == nil ? Date() : nil)
            Task { @MainActor in
                if let data = try? await item.loadTransferable(type:Data.self), let photo = UIImage(data:data) {
                    scan(photo,for:target,token:token)
                } else { Diagnostics.shared.note("photo.loadFailed",target); session.finish(target,token:token,values:[]) }
            }
        })
    }
    private func scan(_ photo: UIImage, for target: MeterFloor, token: UUID) {
        guard session.attach(photo,to:target,token:token) else { return }
        Task { @MainActor in
            let values = await MeterOCR.recognize(photo)
            let tag = session[target].token != token ? "ocr.superseded" : (values.isEmpty ? "ocr.empty" : (values.first?.score == 2 ? "ocr.led" : "ocr.vision"))
            Diagnostics.shared.note(tag,target,values.count)
            session.finish(target,token:token,values:values.map(\.text))
        }
    }

    private func photoSection(_ id: MeterFloor) -> some View {
        let draft = session[id]
        return Section {
            HStack(spacing:12) {
                Button {
                    focused = false
                    if UIImagePickerController.isSourceTypeAvailable(.camera) { cameraFloor = id }
                    else { message = "摄像头不可用，请从相册选择。" }
                } label: { Label("拍电表",systemImage:"camera.fill").frame(maxWidth:.infinity) }
                    .buttonStyle(.borderedProminent).tint(PowerTheme.mint)
                PhotosPicker(selection:selection(for:id),matching:.images) {
                    Label("选照片",systemImage:"photo.on.rectangle").frame(maxWidth:.infinity)
                }.buttonStyle(.bordered).id(id)
            }
            if let image = draft.photo {
                Image(uiImage:image).resizable().scaledToFit().frame(maxHeight:190).frame(maxWidth:.infinity)
                    .clipShape(RoundedRectangle(cornerRadius:10)).id(id)
            }
            if draft.token != nil {
                HStack { ProgressView(); Text("正在识别 \(settings.name(id))…") }
            } else if let issue = draft.issue {
                Text(issue).font(.callout).foregroundStyle(PowerTheme.warning)
            }
            if draft.candidates.count > 1 {
                ForEach(draft.candidates.prefix(5),id:\.self) { candidate in
                    Button {
                        session[id].value = candidate
                        session[id].source = .photo
                    } label: {
                        HStack {
                            Text(candidate).monospacedDigit()
                            Spacer()
                            if draft.value == candidate { Image(systemName:"checkmark.circle.fill") }
                        }
                    }.buttonStyle(.plain)
                }
            }
        } header: { Text("\(settings.name(id)) · 拍照识别") }
          footer: { Text("照片只在本机识别。请核对电表、小数点和抄表时间。") }
    }

    private func readingSection(_ id: MeterFloor) -> some View {
        let draft = session[id]
        return Section("剩余电量") {
            HStack {
                TextField("输入仪表余量",text:Binding(get:{ session[id].value },set:{ text in
                    session[id].value = text
                    session[id].source = .manual
                    session[id].issue = nil
                }))
                .keyboardType(.decimalPad).font(.title2.weight(.semibold)).monospacedDigit()
                .focused($focused).disabled(draft.token != nil).id(id)
                Text("度").foregroundStyle(.secondary)
            }
            DatePicker("抄表时间",selection:Binding(get:{ session[id].date },set:{ session[id].date = $0 }),
                       in:...Date(),displayedComponents:[.date,.hourAndMinute]).id(id)
            if !draft.value.isEmpty && draft.parsed == nil {
                Text("数字格式有误，请核对逗号和小数点。").font(.caption).foregroundStyle(.red)
            }
            if let previous = store.book.lastReading(id), let value = draft.parsed,
               value > previous.balance, draft.date > previous.date, store.book.unmeasuredPayments(id).isEmpty {
                Text("比上次读数高，若已交费请记得补录金额。").font(.caption).foregroundStyle(PowerTheme.warning)
            }
            if draft.started && original == nil {
                Button("清空这块表的本次录入",role:.destructive) { session[id] = EntryDraft() }
            }
        }
    }
}
