import SwiftUI

struct RechargeForm: View {
    @EnvironmentObject private var store: MeterStore
    @EnvironmentObject private var reminders: ReminderManager
    @Environment(\.dismiss) private var dismiss
    let floor: MeterFloor
    let previous: Recharge?
    @State private var entryID = UUID()
    @State private var confirmRemoval = false
    @State private var committed = false
    @State private var date: Date
    @State private var amount: String
    @State private var added = ""
    @State private var balance = ""
    @State private var note: String
    @State private var showDetails = false
    @State private var acknowledge = false
    @FocusState private var focused: Bool

    init(initialFloor: MeterFloor, completing: Recharge? = nil) {
        floor = initialFloor
        previous = completing
        _amount = State(initialValue:completing?.amount?.priceText ?? "")
        _note = State(initialValue:completing?.note ?? "")
        _date = State(initialValue:completing?.date ?? Date())
    }
    private var price: Double { previous?.markerPrice ?? store.book.settings.price(floor) }
    private var laterPayment: Recharge? {
        previous.flatMap { store.book.possibleDuplicate($0) }
    }
    private var charge: Recharge {
        var item = Recharge.payment(floor:floor,date:date,amount:AmountParser.money(amount),
                                    actual:AmountParser.value(added),price:price,note:note)
        item.id = previous?.id ?? entryID
        if item.isBlankMarker && price > 0 { item.markerPrice = price }
        return item
    }
    private var measured: Double? { AmountParser.value(balance) }
    private var after: MeterForecast {
        let copy = store.book.recording(charge,measuredBalance:measured)
        return MeterMath.forecast(book:copy,floor:floor,now:date)
    }
    private var valid: Bool {
        if !amount.isEmpty && (AmountParser.money(amount) ?? 0) <= 0 { return false }
        if !added.isEmpty && (AmountParser.value(added) ?? 0) <= 0 { return false }
        if !balance.isEmpty && measured == nil { return false }
        if !amount.isEmpty && charge.addedKWh == nil && measured == nil { return false }
        return previous == nil || charge.addedKWh != nil || measured != nil
    }
    private func save() {
        guard !committed, valid else { return }
        if store.saveRecharge(charge,afterBalance:measured,completing:previous) {
            committed = true
            reminders.dismissDeliveredFloor(floor)
            dismiss()
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("电表",value:store.book.settings.name(floor))
                LabeledContent(previous?.markerPrice == nil ? "本表电价" : "交费时电价",value:"\(price.priceText) 元/度")
                HStack {
                    Text("实付金额")
                    TextField("输入金额",text:$amount).keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing).font(.title2.weight(.semibold))
                        .monospacedDigit().focused($focused)
                    Text("元").foregroundStyle(.secondary)
                }
                if !amount.isEmpty {
                    if let parsed = AmountParser.money(amount), parsed > 0 {
                        Text("记为 \(parsed.moneyText)").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("请核对金额，最多两位小数。").font(.caption).foregroundStyle(.red)
                    }
                }
                if price <= 0 { Text("请先在设置里填写本表电价，或手动输入实际到账度数。").foregroundStyle(.orange) }
            }
            if let later = laterPayment {
                Section {
                    Text("这次标记之后还有一笔交费，\(later.date.meterDateText) 已记入 \(later.addedKWh?.kwhText ?? "—") 度。如果是同一次交费，请只移除空标记，避免重复计算。")
                        .font(.callout)
                    Button("同一笔，移除空标记", role:.destructive) { confirmRemoval = true }
                } header: { Text("请核对是否重复") }
            }
            if valid && (charge.addedKWh != nil || measured != nil) { estimate }
            Section {
                DatePicker("交费时间",selection:$date,in:...Date(),displayedComponents:[.date,.hourAndMinute])
                DisclosureGroup("实际到账度数、抄表和备注",isExpanded:$showDetails) {
                    LabeledContent("到账度数") {
                        TextField("自动换算",text:$added).keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing).focused($focused)
                    }
                    LabeledContent("交费后实测余量") {
                        TextField("可不填",text:$balance).keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing).focused($focused)
                    }
                    TextField("备注",text:$note)
                }
            } footer: {
                Text("只填金额即可。若电费包含手续费或分档计价，填实际到账度数更准。实测余量会校准估算。")
            }
            Section {
                Button {
                    focused = false
                    if charge.addedKWh == nil && measured == nil { acknowledge = true }
                    else { save() }
                } label: {
                    Label(previous == nil ? "确认已交费" : "补全这笔交费",systemImage:"checkmark.circle.fill")
                        .frame(maxWidth:.infinity).padding(.vertical,4)
                }.buttonStyle(.borderedProminent).tint(PowerTheme.mint).disabled(!valid || committed)
            }
        }
        .navigationTitle(previous == nil ? "已交费" : "补填交费金额")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItemGroup(placement:.keyboard) { Spacer(); Button("完成") { focused = false } }
        }
        .alert("只移除这笔空标记？",isPresented:$confirmRemoval) {
            Button("移除空标记",role:.destructive) {
                guard let previous, laterPayment != nil, !committed else { return }
                if store.deleteRecharge(previous.id) { committed = true; dismiss() }
            }
            Button("取消",role:.cancel) {}
        } message: { Text("保留已填金额的交费和所有读数。") }
        .alert("只标记已交费？",isPresented:$acknowledge) {
            Button("仅标记") { save() }
            Button("继续填写",role:.cancel) {}
        } message: { Text("将停止这块表的旧预警。在记录里补上金额，或再抄一次表，可恢复预测。") }
    }

    private var estimate: some View {
        let result = after
        return Section {
            if let credit = charge.addedKWh {
                LabeledContent(charge.conversionPrice == nil ? "实际到账" : "预计新增",value:"+\(credit.kwhText) 度")
            }
            if let measured {
                LabeledContent("交费后实测",value:"\(measured.kwhText) 度")
            } else if let forecast = result.estimatedBalance {
                LabeledContent("交费后预计剩余") {
                    Text("约 \(forecast.kwhText) 度").font(.title3.bold()).foregroundStyle(PowerTheme.mint)
                }
                if let days = result.daysLeft { LabeledContent("预计可用",value:"约 \(days.kwhText) 天") }
                Text("按上次实测、已记录的充值和期间预计耗电计算。").font(.caption).foregroundStyle(.secondary)
            } else if let subtotal = result.unadjustedTotal {
                LabeledContent("实测加充值",value:"\(subtotal.kwhText) 度")
                Text("尚未扣除期间耗电。再抄一次表，形成有效用电记录后可预测余量。")
                    .font(.caption).foregroundStyle(PowerTheme.warning)
            } else {
                Text(result.reading == nil ? "还没有起始读数。请先抄一次表，确定实际余量。" : "还有未填金额的交费，请到记录里补上或更新读数。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("本次交费") }
    }
}
