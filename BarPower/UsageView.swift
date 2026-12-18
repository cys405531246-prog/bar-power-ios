import SwiftUI
import Charts

private struct UsagePoint: Identifiable {
    let id: String
    let floor: MeterFloor
    let date: Date
    let used: Double
}

struct UsageView: View {
    @EnvironmentObject private var store: MeterStore
    @State private var selection = "all"

    private var floors: [MeterFloor] {
        selection == "all" ? MeterFloor.allCases : MeterFloor.allCases.filter { $0.rawValue == selection }
    }
    private var points: [UsagePoint] {
        let cutoff = Date().addingTimeInterval(-14 * 86400)
        return floors.flatMap { floor in
            MeterMath.intervals(book: store.book, floor: floor)
                .filter { $0.end.date >= cutoff }
                .map { UsagePoint(id: $0.id.uuidString, floor: floor, date: $0.end.date, used: $0.used) }
        }
        .sorted { $0.date < $1.date }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Picker("楼层", selection: $selection) {
                    Text("全部").tag("all")
                    ForEach(MeterFloor.allCases) { Text($0.name).tag($0.rawValue) }
                }.pickerStyle(.segmented)
                Panel {
                    VStack(alignment: .leading, spacing: 15) {
                        Text("本月累计").font(.headline)
                        let total = floors.map { MeterMath.monthlyUsed(book: store.book, floor: $0) }.reduce(0, +)
                        let calendar = store.book.settings.businessCalendar
                        let charges = store.book.recharges.filter {
                            floors.contains($0.floor) && calendar.isDate($0.date, equalTo: Date(), toGranularity: .month)
                        }.compactMap(\.amount).reduce(0, +)
                        HStack {
                            StatCell(label: "已统计耗电", value: total.kwhText, unit: "度")
                            Divider()
                            StatCell(label: "耗电成本估算", value: (total * store.book.settings.pricePerKWh).moneyText)
                        }
                        Divider()
                        StatCell(label: "本月已记录充值金额", value: charges.moneyText)
                        Text("耗电成本按设置中的单价计算；跨月抄表区间按时间比例估算。充值金额与耗电费用不是同一概念。")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Panel {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("近 14 天抄表区间耗电").font(.headline)
                            Spacer()
                        }
                        if points.isEmpty {
                            ContentUnavailableView("暂无有效区间", systemImage: "chart.bar", description: Text("录入两次以上电表读数后，即可查看耗电。"))
                                .frame(minHeight: 190)
                        } else {
                            Chart(points) { point in
                                BarMark(
                                    x: .value("抄表结束日", point.date, unit: .day),
                                    y: .value("耗电（度）", point.used)
                                )
                                .foregroundStyle(by: .value("楼层", point.floor.name))
                            }
                            .chartForegroundStyleScale(["一楼": PowerTheme.mint, "二楼": Color.blue])
                            .chartYAxisLabel("度")
                            .frame(height: 230)
                            Text("按每个有效抄表区间的结束日汇总，不是每个自然日的精确耗电。")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                ForEach(floors) { floor in
                    Panel {
                        VStack(alignment: .leading, spacing: 13) {
                            Text("\(floor.name) · 耗电模型").font(.headline)
                            if let rate = MeterMath.rate(book: store.book, floor: floor) {
                                HStack {
                                    StatCell(label: "每小时均值", value: rate.averageHourly.kwhText, unit: "度")
                                    Divider()
                                    StatCell(label: "日均预测", value: rate.daily.kwhText, unit: "度")
                                }
                                if rate.split {
                                    HStack {
                                        StatCell(label: "营业每小时", value: (rate.operatingHourly ?? 0).kwhText, unit: "度")
                                        Divider()
                                        StatCell(label: "闭店每小时", value: (rate.closedHourly ?? 0).kwhText, unit: "度")
                                    }
                                }
                                Text("有效样本 \(rate.sampleCount) 个区间 · \(rate.sampleHours.kwhText) 小时。\(rate.tentative ? "样本较短，预测仅供参考。" : rate.split ? "已分别测算营业和闭店耗电。" : "当前使用区间平均耗电。")")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("至少需要两小时且有正耗电量的有效抄表区间。").font(.subheadline).foregroundStyle(.secondary)
                            }
                            if let latest = MeterMath.intervals(book: store.book, floor: floor).last {
                                Divider()
                                HStack {
                                    StatCell(label: "上个区间耗电", value: latest.used.kwhText, unit: "度")
                                    Divider()
                                    StatCell(label: "间隔", value: latest.hours.kwhText, unit: "小时")
                                }
                                Text("\(latest.start.date.meterDateText) — \(latest.end.date.meterDateText)")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .padding(16).frame(maxWidth: 950).frame(maxWidth: .infinity)
        }
        .background(PowerTheme.background)
        .navigationTitle("用电统计")
    }
}
