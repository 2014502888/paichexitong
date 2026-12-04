import SwiftUI
import UIKit

// MARK: - 主界面（按照原应用设计）
struct WaiwangView: View {

    @Environment(\.presentationMode) var presentationMode
    @State private var keyboardVisible = false
    @StateObject private var engine = WaiwangQueryEngine()

    @State private var selectedTab: WaiwangResultTab = .success

    // 🆕 多选复制相关状态
    @State private var selectionMode = false
    @State private var selectedMailNums = Set<String>()

    // 详情弹窗 / 粘贴历史共用同一个 sheet：同一视图挂两个 sheet 在 iOS 15 上会互相顶掉，只留一个
    private enum WaiwangSheet: Identifiable {
        case detail(WaiwangMailResult)
        case history
        var id: String {
            switch self {
            case .detail(let r): return "detail-\(r.mailNum)"
            case .history: return "history"
            }
        }
    }
    @State private var activeSheet: WaiwangSheet?
    /// 自增即让输入框光标回到开头、内容滚到顶部：点「粘贴」后、从「历史 / 详情」弹窗返回后都适用，
    /// 避免 UITextView 沿用旧偏移导致上方一大片空白、内容被顶到下面还拉不到底
    @State private var resetCaretToken = 0

    var body: some View {
        VStack(spacing: 0) {
            inputSection
            if engine.isQuerying || engine.isRequerying { progressBar }
            if !engine.results.isEmpty || engine.isQuerying || engine.isRequerying {
                statsAndTabs
            }
            resultContent
        }
        .navigationTitle("外网查询")
        .onAppear {
            FullScreenBack.install()
        }
        // 键盘通知改用 onReceive：随 SwiftUI 视图生命周期自动挂/摘，
        // 不再用 addObserver 累加（旧写法每次 onAppear 加 2 个、从无注销，进出多次会叠成一堆）
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .navigationBarBackButtonHidden(true)
        .interactiveEdgeSwipeBack { presentationMode.wrappedValue.dismiss() }
        .ignoresSafeArea(.keyboard)
        .navigationBarTitleDisplayMode(.inline)
        .textSelection(.disabled)
        .toolbar {
            // 🆕 返回：导航栏左侧（状态栏正下方，与内网查询一致）
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    if keyboardVisible {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    } else {
                        presentationMode.wrappedValue.dismiss()
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.body)
                        .foregroundColor(.blue)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
            }
            // 清空按钮已下移到输入区（与「并发」同一行的最左边，文字改为「清空」）
            // 🆕 多选/导出：导航栏右侧（状态栏正下方、右上角，与内网查询一致）
            ToolbarItem(placement: .navigationBarTrailing) {
                if selectionMode {
                    Button("取消") {
                        selectionMode = false
                        selectedMailNums.removeAll()
                    }
                    .font(.body)
                    .foregroundColor(.blue)
                } else {
                    HStack(spacing: 16) {
                        // 🆕 历史：重查进行中灰置
                        Button {
                            activeSheet = .history
                        } label: {
                            Text("历史")
                                .font(.body)
                                .foregroundColor(engine.isRequerying ? Color.gray : Color.blue)
                        }
                        .disabled(engine.isRequerying)
                        // 🆕 仅成功标签页且有结果时显示多选按钮
                        if selectedTab == .success && !engine.successResults.isEmpty {
                            Button {
                                selectionMode = true
                            } label: {
                                Image(systemName: "checkmark.circle")
                                    .font(.body)
                                    .foregroundColor(engine.isRequerying ? Color.gray : Color.blue)
                            }
                            .disabled(engine.isRequerying)
                        }
                        Button {
                            exportXLSX()
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.body)
                                .foregroundColor((engine.results.isEmpty || engine.isRequerying) ? Color.gray : Color.blue)
                        }
                        .disabled(engine.results.isEmpty || engine.isRequerying)
                    }
                }
            }
        }
        .sheet(item: $activeSheet, onDismiss: { resetCaretToken += 1 }) { sheet in
            switch sheet {
            case .detail(let result):
                NavigationView { WaiwangTraceDetailView(result: result) }
            case .history:
                NavigationView { WaiwangPasteHistoryView() }
            }
        }
        .onChange(of: selectedTab) { _ in
            selectionMode = false
            selectedMailNums.removeAll()
        }
    }

    // MARK: - 输入区

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 🆕 输入框放在最上面：顶部贴住导航栏下方
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                UndoDisabledTextView(
                    text: $engine.inputText,
                    isEditable: !inputLocked,
                    resetCaretToken: resetCaretToken,
                    onPaste: { str in
                        recordPaste(str)
                        // 系统粘贴后也把视图拉回开头：不让 UITextView 停在插入点、内容被顶到下面
                        resetCaretToken += 1
                    }
                )
            }
            .frame(height: 250)

            // 🆕 提示/状态文字：移到输入框下方
            HStack(spacing: 8) {
                // 二次查询进行中：不管当前停在哪个页签，提示条都走重查口径，
                // 避免切到成功页时显示"已查询 N 个"和进度条"二次查询 N/M"自相矛盾
                if engine.isRequerying {
                    Text("二次查询 \(engine.requeryCompleted)/\(engine.requeryTotal)（已排除 \(engine.requeryExcluded) 个无物流）")
                } else if selectedTab == .failed && !engine.results.isEmpty {
                    // 失败页且不在重查中：准备二次查询 / 已查完
                    if engine.canStartRequery {
                        Text("\(requeryableCount) 个准备二次查询")
                        if engine.requeryExcluded > 0 {
                            Text("（已排除 \(engine.requeryExcluded) 个无物流）")
                        }
                    } else {
                        Text("已二次查询 \(engine.requeryTotal) 个 用时 \(formattedRequeryElapsed)")
                    }
                } else if engine.total > 0 {
                    // 首查后（成功/异常/重复页）：保持原口径
                    if engine.isQuerying {
                        Text("\(engine.total) 个正在查询")
                    } else {
                        Text("已查询 \(engine.total) 个")
                    }
                    Text("用时 \(formattedElapsed)")
                } else if engine.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("单号（每行一个，自动过滤中文）")
                } else {
                    let info = WaiwangTrackParsing.parseInputDetailed(engine.inputText)
                    Text("\(info.valid.count) 个准备查询")
                    if info.invalid > 0 {
                        Text("（\(info.invalid) 个非正确单号）")
                    }
                }
            }
            .font(.subheadline)
            .foregroundColor(.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity, alignment: .center)

            // 第一行：清空（最左） | 并发（居中） | 粘贴（最右）
            // 清空与粘贴从导航栏下移到本行；左右两侧各占 maxWidth 一半，保证并发真正居中
            HStack(spacing: 12) {
                Button {
                    clearInput()
                } label: {
                    Text("清空")
                        .font(.body)
                        .foregroundColor(engine.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.gray : Color.red)
                }
                .disabled(inputLocked || engine.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity((inputLocked || engine.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ? 0.35 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)

                // 并发数调节（查询/重查中锁定；失败页调二次查询并发，其他页调首查并发）
                HStack(spacing: 4) {
                    Button {
                        if activeConcurrency > 1 {
                            if selectedTab == .failed {
                                engine.requeryConcurrency -= 1
                            } else {
                                engine.concurrency -= 1
                            }
                        }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.title3)
                            .foregroundColor(engine.isQuerying || engine.isRequerying ? Color.gray.opacity(0.4) : Color.blue)
                    }
                    .disabled(engine.isQuerying || engine.isRequerying)

                    Text("\(activeConcurrency)并发")
                        .font(.caption)
                        .foregroundColor(.primary)
                        .frame(minWidth: 44)

                    Button {
                        if activeConcurrency < 20 {
                            if selectedTab == .failed {
                                engine.requeryConcurrency += 1
                            } else {
                                engine.concurrency += 1
                            }
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                            .foregroundColor(engine.isQuerying || engine.isRequerying ? Color.gray.opacity(0.4) : Color.blue)
                    }
                    .disabled(engine.isQuerying || engine.isRequerying)
                }

                Button {
                    pasteFromClipboard()
                } label: {
                    Text("粘贴")
                        .font(.body)
                        .foregroundColor(.blue)
                }
                .disabled(inputLocked)
                .opacity(inputLocked ? 0.35 : 1)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            // 第二行：查询 / 二次查询（大按钮随页签切换）+ 停止
            // 在失败页且有可重查单号时，大按钮变「二次查询」；其他页或无可重查项时还是「查询」
            HStack(spacing: 12) {
                Button {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if inRequeryMode {
                        engine.startRequery()
                    } else {
                        engine.start()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: inRequeryMode ? "arrow.clockwise" : "magnifyingglass")
                        Text(inRequeryMode ? "二次查询" : "查询")
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(buttonBackground)
                    .foregroundColor(buttonForeground)
                    .cornerRadius(10)
                }
                .disabled(buttonDisabled)

                // 停止按钮（首查/二次查询中都显示）
                if engine.isQuerying || engine.isRequerying {
                    Button {
                        if engine.isRequerying {
                            engine.cancelRequery()
                        } else {
                            engine.cancel()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.red)
                                .frame(width: 12, height: 12)
                            Text("停止")
                        }
                        .font(.headline)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 16)
                        .background(Color.gray.opacity(0.3))
                        .foregroundColor(.red)
                        .cornerRadius(10)
                    }
                }
            }
            // 查询行不再撑满整屏：左边收在「清空」两字之后、右边收在「粘贴」两字之前（两字各约 34pt）
            .padding(.horizontal, 34)
        }
        .padding(.horizontal)
        .padding(.top, 0)
        // 查询行与统计行之间留出一行空白（对应"统计也要往下移一个换行"）
        .padding(.bottom, 20)
    }

    // MARK: - 进度条

    private var progressBar: some View {
        VStack(spacing: 4) {
            ProgressView(value: Double(engine.isRequerying ? engine.requeryCompleted : engine.completed),
                         total: Double(max(engine.isRequerying ? engine.requeryTotal : engine.total, 1)))
                .tint(.blue)
            if engine.isRequerying {
                Text("二次查询 \(engine.requeryCompleted) / \(engine.requeryTotal)")
                    .font(.caption)
                    .foregroundColor(.primary)
            } else {
                Text("\(engine.completed) / \(engine.total)")
                    .font(.caption)
                    .foregroundColor(.primary)
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 6)
    }

    // MARK: - 统计 + 标签页

    private var statsAndTabs: some View {
        VStack(spacing: 8) {
            HStack {
                Text("成功 \(engine.successCount) 条，异常 \(engine.abnormalCount) 条，失败 \(engine.failedCount) 条，重复 \(engine.duplicateCount) 条")
                    .font(.caption)
                    .foregroundColor(.primary)
                Spacer()
                // 排序按钮只在成功标签页显示
                if selectedTab == .success {
                    Menu {
                        Button {
                            engine.successSort = .original
                        } label: {
                            Text("原始顺序")
                        }
                        Button {
                            engine.successSort = .traceCountDesc
                        } label: {
                            Text("记录数多")
                        }
                        Button {
                            engine.successSort = .traceCountAsc
                        } label: {
                            Text("记录数少")
                        }
                    } label: {
                        Text(engine.successSort.title)
                            .font(.caption)
                            .foregroundColor(.blue)
                    }
                }
                // 异常标签页：一键复制全部异常单号
                if selectedTab == .abnormal && !engine.abnormalResults.isEmpty {
                    Button {
                        copyAllAbnormalMailNums()
                    } label: {
                        Text("复制全部")
                            .font(.caption)
                            .foregroundColor(.blue)
                    }
                }
                // 复制全部按钮只在失败标签页显示（二次查询已挪到大按钮，随页签切换）
                if selectedTab == .failed && !engine.failedResults.isEmpty {
                    Button {
                        copyAllFailedMailNums()
                    } label: {
                        Text("复制全部")
                            .font(.caption)
                            .foregroundColor(engine.isRequerying ? Color.gray : Color.blue)
                    }
                    .disabled(engine.isRequerying)
                }
                // 重复标签页也加复制全部按钮（重查期间同样灰置，与失败页一致）
                if selectedTab == .duplicate && !engine.duplicateResults.isEmpty {
                    Button {
                        copyAllDuplicateMailNums()
                    } label: {
                        Text("复制全部")
                            .font(.caption)
                            .foregroundColor(engine.isRequerying ? Color.gray : Color.blue)
                    }
                    .disabled(engine.isRequerying)
                }
            }
            .padding(.horizontal)

            Picker("结果", selection: $selectedTab) {
                ForEach(WaiwangResultTab.allCases) { tab in
                    Text("\(tab.title) (\(countFor(tab)))")
                        .tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            // 二次查询期间页签保持可点：随时能切去看成功/异常/重复页
            // （输入框、清空、粘贴、历史、多选、导出仍在重查期间灰置不可点）
        }
        .padding(.bottom, 8)
    }

    // MARK: - 结果内容

    @ViewBuilder
    private var resultContent: some View {
        if currentList.isEmpty {
            emptyPlaceholder
        } else {
            // 列表不再用 .id() 强制整体重建：
            // 行 id 由引擎按「批次-输入位置」分配，稳定不变，SwiftUI 只做增量更新，
            // 查询完成 / 停止时都不会把滚动位置拉回顶部
            resultList
            if selectionMode && selectedTab == .success {
                copyButtonBar
            }
        }
    }

    private var emptyPlaceholder: some View {
        VStack(spacing: 12) {
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resultList: some View {
        List {
            ForEach(currentList) { result in
                HStack(spacing: 12) {
                    // 🆕 多选模式：勾选圆圈（仅成功标签页）
                    if selectionMode && selectedTab == .success {
                        Image(systemName: selectedMailNums.contains(result.mailNum)
                              ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundColor(selectedMailNums.contains(result.mailNum)
                                             ? Color.blue : Color.secondary)
                    }
                    WaiwangResultRow(result: result)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    handleRowTap(result)
                }
                .onLongPressGesture {
                    // 长按复制：单号 + 最后一条轨迹
                    var textToCopy = result.mailNum
                    if let node = result.lastNode, !node.info.isEmpty {
                        textToCopy += "\n" + node.info
                    }
                    UIPasteboard.general.string = textToCopy
                }
                .listRowBackground(Color(.secondarySystemGroupedBackground))
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .padding(.vertical, 0)
            }
        }
        .listStyle(.plain)
        .simultaneousGesture(TapGesture().onEnded {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        })
    }

    // 🆕 底部复制按钮栏
    private var copyButtonBar: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                copySelectedMailNums()
            } label: {
                HStack {
                    Image(systemName: "doc.on.doc")
                    Text("复制选中的 \(selectedMailNums.count) 个单号")
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(selectedMailNums.isEmpty ? Color.gray : Color.blue)
                .foregroundColor(.white)
                .cornerRadius(12)
                .padding()
            }
            .disabled(selectedMailNums.isEmpty)
        }
        .background(Color(UIColor.systemBackground))
    }

    // MARK: - 列表数据

    private var currentList: [WaiwangMailResult] {
        switch selectedTab {
        case .success:   return engine.successResults
        case .abnormal:  return engine.abnormalResults
        case .failed:    return engine.failedResults
        case .duplicate: return engine.duplicateResults
        }
    }

    private func countFor(_ tab: WaiwangResultTab) -> Int {
        switch tab {
        case .success:   return engine.successCount
        case .abnormal:  return engine.abnormalCount
        case .failed:    return engine.failedCount
        case .duplicate: return engine.duplicateCount
        }
    }

    // MARK: - 耗时格式化（X分X秒）

    private var formattedElapsed: String {
        let seconds = engine.elapsedSeconds
        let m = Int(seconds) / 60
        let s = Int(seconds) % 60
        return "\(m)分\(s)秒"
    }

    private var formattedRequeryElapsed: String {
        let seconds = engine.requeryElapsedSeconds
        let m = Int(seconds) / 60
        let s = Int(seconds) % 60
        return "\(m)分\(s)秒"
    }

    /// 可重查数：失败页里非"无物流信息"的去重单号数（与引擎同一口径）
    private var requeryableCount: Int {
        engine.requeryableNums.count
    }

    // MARK: - 主按钮（查询 / 二次查询）状态

    /// 主按钮是否处于「二次查询」模式：停在失败页 + 有可重查单号
    /// 注意：查询/重查进行中 canStartRequery 会短路为 false，
    /// 所以按钮点击后统一显示灰色的「查询」，切换页签时文案也不会跳
    private var inRequeryMode: Bool {
        selectedTab == .failed && engine.canStartRequery
    }

    /// 当前应显示的并发值：失败页调的是二次查询并发，其他页是首查并发
    private var activeConcurrency: Int {
        selectedTab == .failed ? engine.requeryConcurrency : engine.concurrency
    }

    /// 当前是否锁定输入区（失败页只读，或任何查询/重查进行中）
    private var inputLocked: Bool {
        engine.isQuerying || engine.isRequerying || selectedTab == .failed
    }

    private var buttonBackground: Color {
        if engine.isQuerying || engine.isRequerying { return Color.gray.opacity(0.3) }
        if selectedTab == .failed { return engine.canStartRequery ? .orange : Color.gray.opacity(0.3) }
        return engine.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .gray : .blue
    }

    private var buttonForeground: Color {
        if engine.isQuerying || engine.isRequerying { return .gray }
        if selectedTab == .failed && !engine.canStartRequery { return .gray }
        return .white
    }

    private var buttonDisabled: Bool {
        if engine.isQuerying || engine.isRequerying { return true }
        if selectedTab == .failed { return !engine.canStartRequery }   // 全转成功后灰掉不可点
        return engine.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - 交互

    /// 「清空」：清空输入框与查询计数（原导航栏垃圾桶的逻辑，现下移到并发行最左）
    private func clearInput() {
        engine.inputText = ""
        engine.total = 0          // 重置查询计数，标题回到输入提示态
        engine.elapsedSeconds = 0
    }

    /// 「粘贴」按钮：把剪贴板文本追加到输入框，并记录一条粘贴历史
    private func pasteFromClipboard() {
        guard let str = UIPasteboard.general.string, !str.isEmpty else { return }
        if engine.inputText.isEmpty {
            engine.inputText = str
        } else {
            engine.inputText += "\n" + str
        }
        recordPaste(str)
        resetCaretToken += 1     // 光标回开头、内容置顶
    }

    /// 记一条粘贴历史：按钮粘贴与系统长按粘贴走同一处，口径一致
    private func recordPaste(_ str: String) {
        guard !str.isEmpty else { return }
        // 条数取"有效单号"数（与外网查询同一套解析，自动过滤中文/无效行）
        let validCount = WaiwangTrackParsing.parseInputDetailed(str).valid.count
        WaiwangPasteHistory.add(content: str, count: validCount)
    }

    private func handleRowTap(_ result: WaiwangMailResult) {
        if selectionMode && selectedTab == .success {
            // 🆕 多选模式：勾选/取消
            if selectedMailNums.contains(result.mailNum) {
                selectedMailNums.remove(result.mailNum)
            } else {
                selectedMailNums.insert(result.mailNum)
            }
        } else {
            activeSheet = .detail(result)
        }
    }

    // MARK: - 复制（iOS 剪贴板）

    /// 🆕 复制选中的成功单号（每行一个，换行分隔）
    private func copySelectedMailNums() {
        let nums = engine.successResults
            .filter { selectedMailNums.contains($0.mailNum) }
            .map(\.mailNum)
        guard !nums.isEmpty else { return }
        UIPasteboard.general.string = nums.joined(separator: "\n")
        // 复制后退出多选模式
        selectionMode = false
        selectedMailNums.removeAll()
    }

    // 🆕 复制全部异常的单号（每行一个）
    private func copyAllAbnormalMailNums() {
        let nums = engine.abnormalResults.map(\.mailNum)
        guard !nums.isEmpty else { return }
        UIPasteboard.general.string = nums.joined(separator: "\n")
    }

    // 🆕 复制全部失败的单号（每行一个）
    private func copyAllFailedMailNums() {
        let nums = engine.failedResults.map(\.mailNum)
        guard !nums.isEmpty else { return }
        UIPasteboard.general.string = nums.joined(separator: "\n")
    }

    // 🆕 复制全部重复的单号（每行一个）
    private func copyAllDuplicateMailNums() {
        let nums = engine.duplicateResults.map(\.mailNum)
        guard !nums.isEmpty else { return }
        UIPasteboard.general.string = nums.joined(separator: "\n")
    }

    // MARK: - 导出 XLSX

    private func exportXLSX() {
        let data = WaiwangXLSXExporter.export(engine.results)
        let tempDir = FileManager.default.temporaryDirectory
        let fileName = WaiwangXLSXExporter.defaultFileName() + ".xlsx"
        let url = tempDir.appendingPathComponent(fileName)
        do {
            try data.write(to: url)
            // 直接从窗口弹出分享面板，不用 sheet
            DispatchQueue.main.async {
                let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                // 适配 iPad
                if let popover = activityVC.popoverPresentationController {
                    popover.sourceView = UIApplication.shared.windows.first
                    popover.sourceRect = CGRect(x: UIScreen.main.bounds.midX, y: UIScreen.main.bounds.midY, width: 0, height: 0)
                    popover.permittedArrowDirections = []
                }
                UIApplication.shared.windows.first?.rootViewController?.present(activityVC, animated: true)
            }
        } catch {
            #if DEBUG
            print("导出失败: \(error)")
            #endif
        }
    }
}

// MARK: - 结果行（按照原应用设计）
struct WaiwangResultRow: View {
    let result: WaiwangMailResult

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // 第一行：单号
            HStack {
                Text(result.mailNum)
                    .font(.system(size: 16, weight: .medium))
                Spacer()
                // 成功和重复的显示蓝色状态代码（只显示中文，带框）
                if result.status == .success || result.status == .duplicate {
                    Text(formatStatusCode(result.statusCode, lastRemark: result.statusText))
                        .font(.system(size: 12))
                        .foregroundColor(.blue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.1))
                        .cornerRadius(4)
                }
                // 失败的单号后面显示实际错误信息
                if result.status.isFailed {
                    Text(result.error ?? "无物流信息")
                        .font(.system(size: 14))
                        .foregroundColor(.secondary)
                }
            }

            // 成功和重复的都显示完整信息
            if result.status == .success || result.status == .duplicate {
                // 第二行：最后一条物流信息（自动换行，不限制行数）
                if let node = result.lastNode, !node.info.isEmpty {
                    Text(node.info)
                        .font(.system(size: 14))
                        .foregroundColor(.primary)
                        .lineLimit(nil)
                }

                // 第三行：轨迹条数 + 最早最晚时间差 + 标签（标签靠右固定位置）
                HStack(spacing: 8) {
                    // 轨迹条数：蓝色带框标签样式（不支持文本选择）
                    Text("\(result.traces.count)条")
                        .font(.system(size: 12))
                        .foregroundColor(.blue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.1))
                        .cornerRadius(4)
                        .textSelection(.disabled)
            .ignoresSafeArea(.keyboard)

                    if let durationBetween = traceDurationBetween {
                        Text(durationBetween)
                            .font(.system(size: 12))
                            .foregroundColor(.blue)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.1))
                            .cornerRadius(4)
                            .textSelection(.disabled)
            .ignoresSafeArea(.keyboard)
                    }

                    Spacer()

                    // 标签：拒收橙/撤单绿/改址紫/取消红/重复黄/异常红（靠右排列，可多标识并排）（不支持文本选择）
                    if result.isAbnormal {
                        tagLabel("异常", color: .red)
                            .textSelection(.disabled)
            .ignoresSafeArea(.keyboard)
                    }
                    if result.status == .duplicate || result.isDuplicate {
                        tagLabel("重复", color: .yellow)
                            .textSelection(.disabled)
            .ignoresSafeArea(.keyboard)
                    }
                    if result.isRejected {
                        tagLabel("拒收", color: .orange)
                            .textSelection(.disabled)
            .ignoresSafeArea(.keyboard)
                    }
                    if result.isCancelled {
                        tagLabel("撤单", color: .green)
                            .textSelection(.disabled)
            .ignoresSafeArea(.keyboard)
                    }
                    if result.isChangedAddr {
                        tagLabel("改址", color: .purple)
                            .textSelection(.disabled)
            .ignoresSafeArea(.keyboard)
                    }
                    if result.isIntercepted {
                        tagLabel("取消", color: .red)
                            .textSelection(.disabled)
            .ignoresSafeArea(.keyboard)
                    }
                }
            }

            // 浅灰色分割线，便于区分每一行
            Divider()
                .background(Color.gray.opacity(0.2))
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 0)
    }

    // 标签样式
    private func tagLabel(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.2), in: Capsule())
            .foregroundColor(color)
    }

    // 计算最早和最晚轨迹之间的时间差：X分 / X小时 / X天
    private var traceDurationBetween: String? {
        guard result.traces.count >= 2 else { return nil }
        guard let firstDate = WaiwangTrackParsing.parseDate(result.traces.first?.time ?? ""),
              let lastDate = WaiwangTrackParsing.parseDate(result.traces.last?.time ?? "") else { return nil }
        let interval = abs(lastDate.timeIntervalSince(firstDate))
        if interval < 60 {
            return "\(Int(interval))秒"
        } else if interval < 3600 {
            return "\(Int(interval / 60))分"
        } else if interval < 86400 {
            let h = Int(interval / 3600)
            let m = Int(interval.truncatingRemainder(dividingBy: 3600) / 60)
            return m > 0 ? "\(h)小时\(m)分" : "\(h)小时"
        } else {
            let d = Int(interval / 86400)
            let h = Int(interval.truncatingRemainder(dividingBy: 86400) / 3600)
            return h > 0 ? "\(d)天\(h)小时" : "\(d)天"
        }
    }
}

