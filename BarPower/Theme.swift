import SwiftUI

enum PowerTheme {
    static let mint = Color(red: 0.10, green: 0.62, blue: 0.47)
    static let warning = Color(red: 0.83, green: 0.48, blue: 0.08)
    static let critical = Color(red: 0.91, green: 0.26, blue: 0.25)
    static let secondary = Color.secondary
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let background = Color(uiColor: .systemGroupedBackground)
    static func tint(_ level: AlertLevel) -> Color {
        switch level {
        case .normal: return mint
        case .warning: return warning
        case .urgent: return critical
        case .awaitingReading: return .blue
        case .unknown: return .secondary
        }
    }
    static func label(_ level: AlertLevel) -> String {
        switch level {
        case .normal: return "电量正常"
        case .warning: return "建议充值"
        case .urgent: return "紧急预警"
        case .awaitingReading: return "已交费 · 待抄表"
        case .unknown: return "等待抄表"
        }
    }
}

struct Panel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(17)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PowerTheme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct StatCell: View {
    let label: String
    let value: String
    var unit: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                if !unit.isEmpty {
                    Text(unit).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
