import SwiftUI
import UIKit

// MARK: - 粘贴历史（外网查询）
// 每次点「粘贴」且剪贴板有内容时记一条：时间 / 有效单号条数 / 原文。
// 存本地 Library/Application Support/waiwang_paste_history.json（不在文件APP里可见），
// 最多保留 100 条、单条正文截断 2 万字，超出丢最旧。

struct PasteHistoryItem: Codable, Identifiable {
    var id: UUID = UUID()
    var time: Date = Date()
    var count: Int = 0
    var content: String = ""

    /// 列表行复用同一个 formatter：每次新建 DateFormatter 是毫秒级开销，100 行 × 每次重绘会拖慢滚动
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// 记录时间（yyyy-MM-dd HH:mm:ss）
    var timeText: String {
        PasteHistoryItem.timeFormatter.string(from: time)
    }

    /// 列表摘要：取正文第一行
    var summary: String {
        let first = content.split(separator: "\n").first.map(String.init) ?? ""
        let clean = first.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "（空内容）" : clean
    }
}

enum WaiwangPasteHistory {
    static let maxItems = 100
    static let maxContentLength = 20000

    /// 历史文件放在 Library/Application Support/，不在 iOS「文件」APP 里可见；
    /// 首次启动时把老版本 Documents/waiwang_paste_history.json 迁过来，不丢历史。
    private static var fileURL: URL {
        // 不用 try!（磁盘/权限异常会直接崩）：取不到 Application Support 就退回临时目录，
        // 目录创建失败也不影响读写（读写本身都是 try? 兜底）
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("waiwang_paste_history.json")
    }

    /// 老路径（Documents），仅用于一次性迁移
    private static let legacyURL: URL = {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return dir.appendingPathComponent("waiwang_paste_history.json")
    }()

    private static func migrateIfNeeded() {
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) { return }
        guard fm.fileExists(atPath: legacyURL.path) else { return }
        try? fm.copyItem(at: legacyURL, to: fileURL)
    }

    static func load() -> [PasteHistoryItem] {
        migrateIfNeeded()
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([PasteHistoryItem].self, from: data)) ?? []
    }

    static func save(_ items: [PasteHistoryItem]) {
        migrateIfNeeded()
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// 新增一条（最新在最前），超出条数上限丢最旧。
    /// 同一段内容重复粘贴不新增重复条目：把已有那条的时间刷新并挪到最前（多按几次不会出现一叠一样的记录）
    static func add(content: String, count: Int) {
        var body = content
        if body.count > maxContentLength {
            body = String(body.prefix(maxContentLength))
        }
        var items = load()
        if let idx = items.firstIndex(where: { $0.content == body }) {
            var updated = items.remove(at: idx)
            updated.time = Date()
            updated.count = count
            items.insert(updated, at: 0)
            save(items)
            return
        }
        items.insert(PasteHistoryItem(id: UUID(), time: Date(), count: count, content: body), at: 0)
        if items.count > maxItems {
            items = Array(items.prefix(maxItems))
        }
        save(items)
    }

    static func delete(id: UUID) {
        save(load().filter { $0.id != id })
    }

    static func clear() {
        save([])
    }
}

// MARK: - 历史列表

struct WaiwangPasteHistoryView: View {
    @Environment(\.presentationMode) private var presentationMode
    @Environment(\.colorScheme) private var colorScheme

    @State private var items: [PasteHistoryItem] = []
    @State private var detail: PasteHistoryItem?
    /// 待确认删除的条目：左滑点删除只挂起，确认框点「删除」才真正移除
    @State private var pendingDelete: PasteHistoryItem?
    /// 当前处于展开状态的日期集合；默认只展开"有记录的最近一天"，其余折叠
    @State private var expandedDays: Set<String> = []
    @State private var toastMsg: String?

    private var isDark: Bool { colorScheme == .dark }
    private var fg: Color { isDark ? .white : .black }
    private var pageBg: Color { isDark ? .black : .white }
    private var hintColor: Color { isDark ? Color(white: 0.6) : Color(white: 0.45) }

    var body: some View {
        ZStack {
            pageBg.ignoresSafeArea()
            if items.isEmpty {
                Text("暂无粘贴记录")
                    .font(.system(size: 16))
                    .foregroundColor(hintColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    // 按天分组：抬头一行可点（展开中 ⌃ / 已折叠 ⌄），展开后才显示该天的条目
                    ForEach(dayGroups) { group in
                        dayHeader(group)
                        if expandedDays.contains(group.day) {
                            ForEach(group.items) { item in
                                historyRow(item)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        // 与条码生成历史一致：普通按钮 + 红色 tint，不用 role: .destructive，
                                        // 避免系统先播删除动画造成行闪动/卡死；点按后走二次确认
                                        Button {
                                            let pending = item
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                                pendingDelete = pending
                                            }
                                        } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                        .tint(.red)
                                    }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("粘贴历史")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("关闭") { presentationMode.wrappedValue.dismiss() }
                    .foregroundColor(.blue)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("清空") { confirmClear() }
                .foregroundColor(.blue)
                .disabled(items.isEmpty)
            }
        }
        .sheet(item: $detail, onDismiss: { items = WaiwangPasteHistory.load() }) { item in
            NavigationView { PasteHistoryDetailView(item: item) }
        }
        .onAppear {
            items = WaiwangPasteHistory.load()
            // 默认展开"有记录的最近一天"：今天有记录就展开今天，今天没有就展开上一有记录的那天，
            // 其余日期保持折叠（用户可点抬头自助展开/折叠）
            if let latest = dayGroups.first?.day {
                expandedDays = [latest]
            }
        }
        .overlay(
            Group {
                if let msg = toastMsg {
                    PaicarToast(text: msg, dark: isDark)
                }
            }
        )
        // 删除二次确认：SwiftUI 弹窗，和列表的删除动画在同一套状态里，不会把行卡在"已删除"
        .alert(item: $pendingDelete) { item in
            Alert(
                title: Text("删除这条记录？"),
                message: Text("\(item.timeText) · \(item.count) 条"),
                primaryButton: .destructive(Text("删除")) {
                    deleteItem(item.id)
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
    }

    // MARK: 分组与折叠

    /// 按天分组，日期倒序（最新一天在最前），组内按时间倒序
    private var dayGroups: [HistoryDayGroup] {
        var bucket: [String: [PasteHistoryItem]] = [:]
        for it in items {
            let day = String(it.timeText.prefix(10))   // yyyy-MM-dd
            bucket[day, default: []].append(it)
        }
        // yyyy-MM-dd 的字符串序就是时间序，直接倒排即可，不依赖历史文件里条目的原始顺序
        return bucket.keys.sorted(by: >).map { day in
            HistoryDayGroup(day: day, items: (bucket[day] ?? []).sorted { $0.time > $1.time })
        }
    }

    /// 组抬头：日期 + 条数 + 右侧折叠符号（展开中 ⌃ / 已折叠 ⌄）
    private func dayHeader(_ group: HistoryDayGroup) -> some View {
        Button {
            if expandedDays.contains(group.day) {
                expandedDays.remove(group.day)
            } else {
                expandedDays.insert(group.day)
            }
        } label: {
            HStack(spacing: 8) {
                Text(group.day)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(fg)
                Text("\(group.items.count) 条")
                    .font(.system(size: 12))
                    .foregroundColor(hintColor)
                Spacer()
                // ⌄(U+2304) 在系统字体里比 ⌃(U+2303) 小一号；这里统一用 ⌃ 再按状态旋转 180°，
                // 折叠与展开两个符号的形状、大小完全一致
                Text("⌃")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.blue)
                    .rotationEffect(.degrees(expandedDays.contains(group.day) ? 0 : 180))
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 单条历史：整行点进详情，中间「复制」直接复制全文（不用进详情）。
    /// 「复制」用 overlay(alignment: .center) 钉在整行宽度正中心，
    /// 和导航栏「粘贴历史」标题同一条竖中线；左右两边的元素宽度不一样也不影响。
    private func historyRow(_ item: PasteHistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(item.timeText)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(fg)
                Spacer(minLength: 0)
                Text("\(item.count) 条")
                    .font(.system(size: 12))
                    .foregroundColor(.blue)
                    .frame(width: 56, alignment: .trailing)
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .center) {
                Button {
                    UIPasteboard.general.string = item.content
                    let text = "已复制 \(item.count) 条单号"
                    toastMsg = text
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        if toastMsg == text { toastMsg = nil }
                    }
                } label: {
                    Text("复制")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.blue)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text(item.summary)
                .font(.system(size: 12))
                .foregroundColor(hintColor)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { detail = item }
    }

    /// 左滑删除单条：只删这一条，其余日期与条目不受影响
    private func deleteItem(_ id: UUID) {
        let copy = items.filter { $0.id != id }
        WaiwangPasteHistory.save(copy)
        withAnimation {
            items = copy
        }
        if copy.isEmpty { expandedDays.removeAll() }
    }

    /// 清空历史：二次确认（走 UIKit 弹窗，自动跟随系统浅色/深色）
    private func confirmClear() {
        let alert = UIAlertController(
            title: "清空粘贴历史",
            message: "将删除全部 \(items.count) 条记录，清空后不可恢复。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { _ in
            WaiwangPasteHistory.clear()
            items = []
            expandedDays.removeAll()
        })
        guard let host = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first?.windows.first?.rootViewController else { return }
        var top = host
        while let presented = top.presentedViewController { top = presented }
        top.present(alert, animated: true)
    }
}

/// 同一天的历史记录分组
private struct HistoryDayGroup: Identifiable {
    let day: String
    let items: [PasteHistoryItem]
    var id: String { day }
}

// MARK: - 单条内容

struct PasteHistoryDetailView: View {
    @Environment(\.presentationMode) private var presentationMode
    @Environment(\.colorScheme) private var colorScheme

    let item: PasteHistoryItem

    @State private var toastMsg: String?

    private var isDark: Bool { colorScheme == .dark }
    private var pageBg: Color { isDark ? .black : .white }
    private var hintColor: Color { isDark ? Color(white: 0.6) : Color(white: 0.45) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(item.timeText)
                    .font(.system(size: 12))
                    .foregroundColor(hintColor)
                Text("\(item.count) 条")
                    .font(.system(size: 12))
                    .foregroundColor(.blue)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            // 单号多的记录（几百个单号、上万字）不能交给 SwiftUI 的 Text：它一次性排完全部文字，
            // 打开就卡、拖动也卡。改用 UITextView（TextKit 虚拟排版），万级文字也是秒开
            ReadonlyTextView(text: item.content, textColor: isDark ? .white : .black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Button {
                UIPasteboard.general.string = item.content
                let text = "已复制全部内容"
                toastMsg = text
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                    if toastMsg == text { toastMsg = nil }
                }
            } label: {
                Text("复制全部内容")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(Color(red: 0.08, green: 0.28, blue: 0.75))
                    .cornerRadius(10)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(pageBg)
        .navigationTitle("粘贴内容")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("关闭") { presentationMode.wrappedValue.dismiss() }
                    .foregroundColor(.blue)
            }
        }
        .overlay(
            Group {
                if let msg = toastMsg {
                    PaicarToast(text: msg, dark: isDark)
                }
            }
        )
    }
}

// MARK: - 只读大文本（UITextView 包装）

/// 只读文本视图：用来显示几十个到几百个单号这种大段内容。
/// SwiftUI 的 Text 会把整段文字一次性排版并整体重绘，内容一多就卡；
/// UITextView 走 TextKit 按可见区域布局，滚动流畅，且长按仍可选中单个单号复制。
struct ReadonlyTextView: UIViewRepresentable {
    let text: String
    let textColor: UIColor

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.backgroundColor = .clear
        tv.showsVerticalScrollIndicator = true
        tv.showsHorizontalScrollIndicator = false
        tv.alwaysBounceVertical = true
        tv.dataDetectorTypes = []
        tv.textContainerInset = UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        tv.textContainer.lineFragmentPadding = 0
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        tv.font = UIFont.systemFont(ofSize: 14)
        tv.textColor = textColor
        if tv.text != text { tv.text = text }
    }
}
