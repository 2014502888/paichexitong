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
    /// 待确认删除的记录：左滑点删除后先挂起，确认框点「删除」才真正移除
    @State private var pendingDelete: DanhaoHistoryEntry?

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
                                // 不用 role: .destructive：系统会先播删除动画再回调，数据没删就会"闪一下再出现"，
                                // 第二次还可能把行卡成已删除状态。普通按钮 + 红色 tint 视觉一致，但不会预删行。
                                Button {
                                    confirmDelete(entry)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                .tint(.red)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("条码生成历史")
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
                    .navigationTitle("条码生成")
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
        // 删除确认交给 SwiftUI 自己弹：UIKit 弹窗会打断 List 的删除动画，导致行在取消后也不回来
        .alert(item: $pendingDelete) { entry in
            Alert(
                title: Text("删除这条记录？"),
                message: Text("\(Self.dateFormatter.string(from: entry.date)) · \(entry.codes.count) 条"),
                primaryButton: .destructive(Text("删除")) {
                    deleteEntry(entry)
                },
                secondaryButton: .cancel(Text("取消"))
            )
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
            title: "清空条码生成历史",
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

    /// 左滑点「删除」：先把这条挂起，等确认框收起后再交给 SwiftUI 弹窗。
    /// 延迟是为了让左滑菜单先收回去，避免手势动画和弹窗同帧打架。
    private func confirmDelete(_ entry: DanhaoHistoryEntry) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            pendingDelete = entry
        }
    }

    /// 确认删除：落盘 + 带删除动画移除行，列表不会出现"行卡没了"的状态
    private func deleteEntry(_ entry: DanhaoHistoryEntry) {
        DanhaoHistoryStore.shared.delete(id: entry.id)
        withAnimation {
            entries.removeAll { $0.id == entry.id }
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
