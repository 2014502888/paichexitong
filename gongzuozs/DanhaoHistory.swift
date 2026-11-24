import SwiftUI
import UIKit

// MARK: - 历史记录（时间 + N 条，点击进详情）

struct DanhaoHistoryEntry: Codable, Identifiable {
    var id: UUID
    var date: Date
    var codes: [String]
}

final class DanhaoHistoryStore {

    static let shared = DanhaoHistoryStore()

    private let fileURL: URL
    private let maxCount = 200

    private init() {
        let fm = FileManager.default
        let dir = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fm.temporaryDirectory
        fileURL = dir.appendingPathComponent("danhao_history.json")
    }

    func load() -> [DanhaoHistoryEntry] {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([DanhaoHistoryEntry].self, from: data) else {
            return []
        }
        return list
    }

    /// 同一批单号（内容和顺序完全一致）只更新时间，并提到最前；不同内容才新增一条。
    func add(codes: [String]) {
        guard !codes.isEmpty else { return }
        var list = load()
        if let index = list.firstIndex(where: { $0.codes == codes }) {
            var item = list.remove(at: index)
            item.date = Date()
            list.insert(item, at: 0)
        } else {
            list.insert(DanhaoHistoryEntry(id: UUID(), date: Date(), codes: codes), at: 0)
            if list.count > maxCount {
                list = Array(list.prefix(maxCount))
            }
        }
        save(list)
    }

    /// 删除单条记录（只删历史，不动磁盘缓存图片：同一单号可能还被别的批次共用）
    func delete(id: UUID) {
        save(load().filter { $0.id != id })
    }

    /// 清空全部历史（调用方同时清掉磁盘缓存图片）
    func clear() {
        save([])
    }

    private func save(_ list: [DanhaoHistoryEntry]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - 历史列表页

struct DanhaoHistoryView: View {

    @Environment(\.presentationMode) private var presentationMode
    @State private var entries: [DanhaoHistoryEntry] = []
    @State private var detailEntry: DanhaoHistoryEntry?

    var body: some View {
        NavigationView {
            Group {
                if entries.isEmpty {
                    Text("还没有生成记录")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(entries) { entry in
                            Button {
                                detailEntry = entry
                            } label: {
                                HStack(spacing: 12) {
                                    Text(Self.dateFormatter.string(from: entry.date))
                                        .font(.system(size: 16))
                                        .foregroundColor(.primary)
                                    Spacer(minLength: 8)
                                    Text("\(entry.codes.count) 条")
                                        .font(.system(size: 15))
                                        .foregroundColor(.secondary)
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    confirmDelete(entry)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("单号条码历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("返回") {
                        presentationMode.wrappedValue.dismiss()
                    }
                    .font(.body)
                    .foregroundColor(.blue)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空") {
                        confirmClear()
                    }
                    .font(.body)
                    .foregroundColor(.blue)
                    .disabled(entries.isEmpty)
                }
            }
        }
        .navigationViewStyle(.stack)
        // 详情改用 sheet 呈现：和外网历史一样，下拉关闭完全走系统手势
        .sheet(item: $detailEntry) { entry in
            NavigationView {
                DanhaoBarcodeDetailView(codes: entry.codes, startIndex: 0)
                    .navigationTitle("单号条码")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button {
                                detailEntry = nil
                            } label: {
                                Text("返回")
                                    .font(.body)
                                    .foregroundColor(.blue)
                                    .frame(height: 28)
                                    .contentShape(Rectangle())
                            }
                        }
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("关闭") {
                                detailEntry = nil
                            }
                            .font(.body)
                            .foregroundColor(.blue)
                        }
                    }
            }
            .navigationViewStyle(.stack)
        }
        .onAppear {
            entries = DanhaoHistoryStore.shared.load()
            DanhaoImageCache.shared.cleanExpiredIfNeeded()
            if let first = entries.first {
                let width = UIScreen.main.bounds.width
                DanhaoImageCache.shared.prepare(
                    codes: first.codes,
                    barcodeWidth: width - 40,
                    qrSide: min(200, width - 100),
                    scale: UIScreen.main.scale
                )
            }
        }
    }

    // MARK: - 清空与删除（二次确认）

    private func confirmClear() {
        guard !entries.isEmpty else { return }
        let alert = UIAlertController(
            title: "清空单号条码历史",
            message: "将删除全部 \(entries.count) 条记录，并同时删除本地缓存的条码图片，清空后不可恢复。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { _ in
            DanhaoHistoryStore.shared.clear()
            DanhaoImageCache.shared.clearAll()
            entries = []
        })
        presentTopAlert(alert)
    }

    private func confirmDelete(_ entry: DanhaoHistoryEntry) {
        let timeText = Self.dateFormatter.string(from: entry.date)
        let count = entry.codes.count
        // 等左滑菜单收起后再弹确认，避免手势和弹窗同时进行
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let alert = UIAlertController(
                title: "删除这条记录？",
                message: "\(timeText) · \(count) 条",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "删除", style: .destructive) { _ in
                DanhaoHistoryStore.shared.delete(id: entry.id)
                entries.removeAll { $0.id == entry.id }
            })
            self.presentTopAlert(alert)
        }
    }

    /// 二次确认走 UIKit 弹窗：跟随系统浅色/深色，也避开 SwiftUI alert 与左滑手势打架
    private func presentTopAlert(_ alert: UIAlertController) {
        guard let host = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first?.windows.first?.rootViewController else { return }
        var top = host
        while let presented = top.presentedViewController { top = presented }
        top.present(alert, animated: true)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M-d HH:mm"
        return formatter
    }()
}
