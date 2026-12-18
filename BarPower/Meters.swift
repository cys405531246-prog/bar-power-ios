import SwiftUI

extension Double {
    var priceText: String {
        formatted(.number.grouping(.never).precision(.fractionLength(0...6)))
    }
}

struct MeterSelector: View {
    let settings: MeterSettings
    @Binding var selected: MeterFloor
    var body: some View {
        if settings.profiles.count == 1 {
            LabeledContent("电表",value:settings.name(selected))
        } else if settings.profiles.count == 2 && settings.profiles.allSatisfy({ $0.name.count <= 6 }) {
            Picker("电表", selection:$selected) {
                ForEach(settings.profiles) { m in Text(m.name).tag(m.id) }
            }.pickerStyle(.segmented)
        } else {
            Picker("选择电表", selection:$selected) {
                ForEach(settings.profiles) { m in Text(m.name).tag(m.id) }
            }.pickerStyle(.menu)
        }
    }
}

struct MeterEditor: View {
    @EnvironmentObject private var store: MeterStore
    @Environment(\.dismiss) private var dismiss
    let original: MeterProfile?
    @State private var name: String
    @State private var price: String
    @State private var deleting = false
    @State private var failed = false

    init(_ original: MeterProfile? = nil) {
        self.original = original
        _name = State(initialValue:original?.name ?? "")
        _price = State(initialValue:original?.price.priceText ?? "")
    }
    private var clean: String { name.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var duplicate: Bool {
        store.book.settings.profiles.contains { $0.id != original?.id && $0.name.lowercased() == clean.lowercased() }
    }
    private var rate: Double? { AmountParser.price(price) }
    var body: some View {
        Form {
            Section {
                LabeledContent("电表名称") {
                    TextField("例如，新店", text:$name).multilineTextAlignment(.trailing)
                }
                LabeledContent("电价（元/度）") {
                    TextField("请输入单价",text:$price).multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                }
                if duplicate { Text("已有同名电表，请换个名字。").foregroundStyle(.red) }
                if clean.count > 32 { Text("名称不能超过 32 个字。").foregroundStyle(.red) }
                if !price.isEmpty && (rate ?? 0) <= 0 { Text("请输入正数单价，小数请用点号。").foregroundStyle(.red) }
            } footer: {
                Text("通知会显示这个名字。输入交费金额后，按此单价折算度数。改名保留所有记录，调价只影响之后的交费换算。")
            }
            if let original, store.book.floors.count > 1, store.book.lastReading(original.id) == nil,
               store.book.lastRecharge(original.id) == nil {
                Button("移除空电表", role:.destructive) { deleting = true }
            }
        }
        .navigationTitle(original == nil ? "添加电表" : "编辑电表")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement:.confirmationAction) {
                Button("保存") {
                    guard let rate else { return }
                    let meter = MeterProfile(id:original?.id ?? MeterFloor(),name:clean,price:rate)
                    if store.saveProfile(meter) { dismiss() } else { failed = true }
                }.disabled(clean.isEmpty || clean.count > 32 || duplicate || (rate ?? 0) <= 0)
            }
        }
        .confirmationDialog("移除这块空电表？", isPresented:$deleting, titleVisibility:.visible) {
            Button("确认移除",role:.destructive) {
                if let original,store.removeEmptyMeter(original.id) { dismiss() } else { failed = true }
            }
        }
        .alert("保存失败，请检查名称、电价或存储空间。",isPresented:$failed) { Button("知道了",role:.cancel) {} }
    }
}
