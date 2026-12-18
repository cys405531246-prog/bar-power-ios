import SwiftUI

private enum HistoryEntry: Identifiable {
    case reading(MeterReading)
    case recharge(Recharge)
    var id: UUID {
        switch self {
        case .reading(let value): return value.id
        case .recharge(let value): return value.id
        }
    }
    var date: Date {
        switch self {
        case .reading(let value): return value.date
        case .recharge(let value): return value.date
        }
    }
    var floor: MeterFloor {
        switch self {
        case .reading(let value): return value.floor
        case .recharge(let value): return value.floor
        }
    }
}

struct HistoryView: View {
    @EnvironmentObject private var store: MeterStore
    let onNew: (MeterFloor) -> Void
    let onEdit: (MeterReading) -> Void
    @State private var selection = "all"
    @State private var deleteItem: HistoryEntry?
    private var entries: [HistoryEntry] {
        (store.book.readings.map(HistoryEntry.reading) + store.book.recharges.map(HistoryEntry.recharge))
            .filter { selection == "all" || $0.floor.rawValue == selection }
            .sorted { $0.date > $1.date }
    }

    var body: some View {
        List {
            Section {
                Picker("楼层", selection: $selection) {
                    Text("全部").tag("all")
                    ForEach(MeterFloor.allCases) { Text($0.name).tag($0.rawValue) }
                }.pickerStyle(.segmented)
            }
            if entries.isEmpty {
                ContentUnavailableView("没有记录", systemImage: "list.clipboard", description: Text("抄表和缴费记录会显示在这里。"))
                    .listRowBackground(Color.clear)
            } else {
                Section("抄表及充值") {
                    ForEach(entries) { entry in
                        Group {
                            if case .reading(let reading) = entry {
                                Button { onEdit(reading) } label: { row(entry) }
                                    .buttonStyle(.plain)
                            } else { row(entry) }
                        }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("删除", role: .destructive) { deleteItem = entry }
                            }
                    }
                }
            }
        }
        .navigationTitle("历史记录")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach(MeterFloor.allCases) { floor in
                        Button("\(floor.name)抄表") { onNew(floor) }
                    }
                } label: { Image(systemName: "plus.circle.fill").font(.title2) }
            }
        }
        .confirmationDialog("删除此记录？", isPresented: Binding(
            get: { deleteItem != nil },
            set: { if !$0 { deleteItem = nil } }
        ), titleVisibility: .visible, presenting: deleteItem) { item in
            Button("确认删除", role: .destructive) {
                switch item {
                case .reading(let value): _ = store.deleteReading(value.id)
                case .recharge(let value): _ = store.deleteRecharge(value.id)
                }
                deleteItem = nil
            }
            Button("取消", role: .cancel) { deleteItem = nil }
        } message: { _ in
            Text("删除可能改变耗电估算及预警。")
        }
    }

    @ViewBuilder private func row(_ entry: HistoryEntry) -> some View {
        switch entry {
        case .reading(let reading):
            HStack {
                Image(systemName: reading.source == .photo ? "camera.circle.fill" : "gauge.with.dots.needle.50percent")
                    .foregroundStyle(PowerTheme.mint).font(.title2).frame(width: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(reading.floor.name) · 抄表").font(.body.weight(.medium))
                    Text("\(reading.date.meterDateText) · \(reading.source.label)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(reading.balance.kwhText) 度").monospacedDigit().font(.subheadline.weight(.semibold))
            }.padding(.vertical, 3)
        case .recharge(let charge):
            HStack {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.blue).font(.title2).frame(width: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(charge.floor.name) · 已交费").font(.body.weight(.medium))
                    Text(charge.date.meterDateText + (charge.note.isEmpty ? "" : " · " + charge.note))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(charge.amount?.moneyText ?? "已标记").font(.subheadline.weight(.semibold))
                    if let added = charge.addedKWh {
                        Text("+\(added.kwhText) 度").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(.vertical, 3)
        }
    }
}
