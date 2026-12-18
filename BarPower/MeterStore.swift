import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MeterStore: ObservableObject {
    @Published private(set) var book = MeterBook()
    @Published var errorMessage: String?
    private let file: URL
    private var canWrite = true

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("BarPower", isDirectory: true)
        file = dir.appendingPathComponent("meter-book.json")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: file.path) {
                let value = try JSONDecoder().decode(MeterBook.self, from: Data(contentsOf: file))
                guard value.validated() else { throw CocoaError(.fileReadCorruptFile) }
                book = value
            }
        } catch {
            canWrite = false
            errorMessage = "读取本地记录失败。为防止覆盖旧数据，已暂停写入，可从备份恢复。"
        }
    }

    @discardableResult
    private func commit(_ new: MeterBook, restoring: Bool = false) -> Bool {
        guard canWrite || restoring else {
            errorMessage = "当前数据读取失败，请先恢复备份。"
            return false
        }
        guard new.validated() else {
            errorMessage = "数据格式不正确，请检查输入。"
            return false
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(new).write(to: file, options: .atomic)
            book = new
            canWrite = true
            return true
        } catch {
            errorMessage = "保存失败：\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func addReadings(_ records: [MeterReading]) -> Bool {
        guard !records.isEmpty, records.allSatisfy({ $0.date <= Date().addingTimeInterval(60) }) else {
            errorMessage = "抄表时间不能晚于当前时间。"
            return false
        }
        var next = book
        next.readings += records
        return commit(next)
    }

    func saveProfile(_ item: MeterProfile) -> Bool {
        guard let next = book.withProfile(item) else { return false }
        return commit(next)
    }

    func removeEmptyMeter(_ id: MeterFloor) -> Bool {
        guard book.floors.count > 1, book.lastReading(id) == nil, book.lastRecharge(id) == nil else { return false }
        var next = book
        next.settings.meters = book.settings.profiles.filter { $0.id != id }
        return commit(next)
    }

    @discardableResult
    func updateReading(_ id: UUID, floor: MeterFloor, balance: Double, date: Date, source: ReadingSource) -> Bool {
        guard date <= Date().addingTimeInterval(60) else {
            errorMessage = "抄表时间不能晚于当前时间。"
            return false
        }
        var next = book
        guard let index = next.readings.firstIndex(where: { $0.id == id }) else {
            errorMessage = "找不到原始抄表记录。"
            return false
        }
        next.readings[index] = MeterReading(id: id, floor: floor, date: date, balance: balance, source: source)
        return commit(next)
    }

    @discardableResult
    func saveRecharge(_ item: Recharge, afterBalance: Double? = nil) -> Bool {
        guard item.date <= Date().addingTimeInterval(60) else {
            errorMessage = "交费时间不能晚于当前时间。"
            return false
        }
        return commit(book.recording(item, measuredBalance:afterBalance))
    }

    @discardableResult
    func updateSettings(_ settings: MeterSettings) -> Bool {
        var next = book
        next.settings = settings
        return commit(next)
    }

    @discardableResult
    func deleteReading(_ id: UUID) -> Bool {
        var next = book
        next.readings.removeAll { $0.id == id }
        return commit(next)
    }

    @discardableResult
    func deleteRecharge(_ id: UUID) -> Bool {
        var next = book
        next.recharges.removeAll { $0.id == id }
        return commit(next)
    }

    @discardableResult
    func replace(with value: MeterBook) -> Bool {
        commit(value, restoring: true)
    }
}

struct MeterBackup: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var book: MeterBook
    init(book: MeterBook) { self.book = book }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        book = try JSONDecoder().decode(MeterBook.self, from: data)
        guard book.validated() else { throw CocoaError(.fileReadCorruptFile) }
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(book))
    }
}

extension Double {
    var kwhText: String { formatted(.number.precision(.fractionLength(0...2))) }
    var moneyText: String { "¥" + formatted(.number.precision(.fractionLength(2))) }
}
extension Date {
    var meterDateText: String { formatted(.dateTime.month().day().hour().minute()) }
}
