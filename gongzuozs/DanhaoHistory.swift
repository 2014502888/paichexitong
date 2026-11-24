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

    private func save(_ list: [DanhaoHistoryEntry]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - 历史列表页

struct DanhaoHistoryView: View {

    @Environment(\.presentationMode) private var presentationMode
    @State private var entries: [DanhaoHistoryEntry] = []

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
                            NavigationLink(
                                destination: DanhaoBarcodeDetailView(codes: entry.codes, startIndex: 0),
                                label: {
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
                                }
                            )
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
                    Button("关闭") {
                        presentationMode.wrappedValue.dismiss()
                    }
                    .font(.body)
                    .foregroundColor(.blue)
                }
            }
        }
        .navigationViewStyle(.stack)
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

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M-d HH:mm"
        return formatter
    }()
}
