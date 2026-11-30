import Foundation
import Combine

// MARK: - 打印记录（每轮打了几张、成功多少、失败多少，带单号和地址）

/// 单张面单的打印结果
struct PrintLogItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var waybillNo = ""
    var name = ""
    /// 收件人省份，单独存一份，后面按省汇总好算
    var prov = ""
    /// 完整地址（省市县 + 详细）
    var address = ""
    var ok = true
    /// 失败原因，成功的留空
    var reason = ""
}

/// 一轮打印的流水
struct PrintLogEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var startedAt = Date()
    /// nil = 还在打；正常结束、或中途退出 App 都会补上时间
    var finishedAt: Date? = nil
    var host = ""
    var total = 0
    var success = 0
    var failed = 0
    var items: [PrintLogItem] = []

    /// 既没成功也没失败的（中途退出、或算码失败被跳过的）
    var unhandled: Int { max(0, total - success - failed) }
}

final class PrintLogStore: ObservableObject {
    static let shared = PrintLogStore()

    /// 新的排前面
    @Published private(set) var entries: [PrintLogEntry] = []

    private let key = "waybill.printLog.v1"
    /// 最多留 200 轮，超了挤掉最老的；每条都带地址，不能无限存
    private let maxEntries = 200
    private var pendingNotes = 0

    private init() {
        guard let data = UserDefaults.standard.data(forKey: key),
              var decoded = try? JSONDecoder().decode([PrintLogEntry].self, from: data) else { return }
        // 上次没打完就退出 App 的流水：补个结束时间，别再一重启就显示「进行中」
        var fixed = false
        for i in decoded.indices where decoded[i].finishedAt == nil {
            decoded[i].finishedAt = decoded[i].startedAt
            fixed = true
        }
        entries = decoded
        if fixed { save() }
    }

    // MARK: 写入

    /// 开一轮记录，返回这轮的 id
    func begin(host: String, total: Int) -> UUID {
        var e = PrintLogEntry()
        e.host = host
        e.total = total
        entries.insert(e, at: 0)
        if entries.count > maxEntries {
            entries.removeLast(entries.count - maxEntries)
        }
        save()
        return e.id
    }

    /// 记一张的结果
    func note(_ id: UUID, item: PrintLogItem) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].items.append(item)
        if item.ok {
            entries[i].success += 1
        } else {
            entries[i].failed += 1
        }
        // 每 10 条落一次盘：打一半被杀 App，也不至于整轮丢光
        pendingNotes += 1
        if pendingNotes >= 10 {
            pendingNotes = 0
            save()
        }
    }

    func finish(_ id: UUID) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].finishedAt = Date()
        pendingNotes = 0
        save()
    }

    // MARK: 清理

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    func clear() {
        entries.removeAll()
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
