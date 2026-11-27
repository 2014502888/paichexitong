import SwiftUI
import UIKit
import CoreImage
import Photos

// MARK: - 条码生成模块（Code 128 + 二维码，支持批量、历史、导出）

struct DanhaoBarcodeView: View {

    @Environment(\.presentationMode) private var presentationMode

    @State private var inputText = ""
    @State private var generatedText = ""
    @State private var codes: [String] = []
    @State private var skippedCount = 0
    @State private var toast: String?
    @State private var keyboardVisible = false
    @State private var resetCaretToken = 0
    @State private var activeSheet: DanhaoSheet?
    @State private var showExportDialog = false
    @State private var exporting = false

    private enum DanhaoSheet: Identifiable {
        case detail(Int)
        case history
        case generator

        var id: String {
            switch self {
            case .detail(let index): return "detail-\(index)"
            case .history: return "history"
            case .generator: return "generator"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            inputSection
            resultList
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle("条码生成")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .interactiveEdgeSwipeBack { presentationMode.wrappedValue.dismiss() }
        .ignoresSafeArea(.keyboard)
        .onAppear {
            FullScreenBack.install()
            DanhaoImageCache.shared.cleanExpiredIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .toolbar {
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
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 6) {
                    Button {
                        showSheet(.generator)
                    } label: {
                        Text("生成")
                            .font(.subheadline)
                            .foregroundColor(.blue)
                    }

                    Button {
                        showSheet(.history)
                    } label: {
                        Text("历史")
                            .font(.subheadline)
                            .foregroundColor(.blue)
                    }

                    Button {
                        showExportDialog = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline)
                            .foregroundColor(codes.isEmpty ? Color.gray : Color.blue)
                            .frame(width: 24, height: 28)
                            .contentShape(Rectangle())
                    }
                    .disabled(codes.isEmpty)
                }
            }
        }
        .confirmationDialog("导出", isPresented: $showExportDialog, titleVisibility: .visible) {
            Button("导出 PDF 标签（1 个文件）") {
                exportPDF()
            }
            Button("保存图片到相册（N 张）") {
                exportImages()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("PDF 适合整批打印；图片每个单号一张，适合单独发送。")
        }
        .sheet(item: $activeSheet, onDismiss: { activeSheet = nil }) { sheet in
            switch sheet {
            case .detail(let index):
                NavigationView {
                    DanhaoBarcodeDetailView(codes: codes, startIndex: index)
                        .navigationTitle("条码生成")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button {
                                    activeSheet = nil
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
                                    activeSheet = nil
                                }
                                .font(.body)
                                .foregroundColor(.blue)
                            }
                        }
                }
                .navigationViewStyle(.stack)

            case .history:
                DanhaoHistoryView()

            case .generator:
                WaybillGeneratorView()
            }
        }
        .overlay(exportingOverlay)
        .overlay(toastOverlay)
    }

    // MARK: - 输入区

    /// 先清掉当前 sheet 再延迟弹出，避免「关一个弹一个」的状态竞争
    private func showSheet(_ sheet: DanhaoSheet) {
        activeSheet = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            activeSheet = sheet
        }
    }

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                UndoDisabledTextView(
                    text: $inputText,
                    resetCaretToken: resetCaretToken,
                    onPaste: { _ in resetCaretToken += 1 }
                )
            }
            .frame(height: 200)

            HStack(spacing: 6) {
                if showsInputHint {
                    if inputIsEmpty {
                        Text("单号（每行一个，13 位，9/8/1 开头）")
                    } else {
                        Text(inputHint)
                    }
                } else {
                    Text("已生成 \(codes.count) 个")
                    if skippedCount > 0 {
                        Text("（跳过 \(skippedCount) 行格式不符）")
                    }
                }
            }
            .font(.subheadline)
            .foregroundColor(inputHintIsWarning && showsInputHint && !inputIsEmpty ? .orange : .primary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)

            HStack(spacing: 12) {
                Button {
                    clearInput()
                } label: {
                    Text("删除")
                        .font(.body)
                        .foregroundColor(.blue)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                Button {
                    pasteFromClipboard()
                } label: {
                    Text("粘贴")
                        .font(.body)
                        .foregroundColor(.blue)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .contentShape(Rectangle())
                }
            }

            Button {
                generate()
            } label: {
                Text("生成")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(liveValidCount > 0 ? Color.blue : Color.gray.opacity(0.35))
                    .foregroundColor(liveValidCount > 0 ? .white : .gray)
                    .cornerRadius(10)
            }
            .disabled(liveValidCount == 0)
            .padding(.horizontal, 34)
        }
        .padding(.horizontal)
        .padding(.bottom, 12)
    }

    // MARK: - 单号列表

    private var resultList: some View {
        Group {
            if codes.isEmpty {
                // 空态：静态占位，不挂 ScrollView，空白区不会有橡皮筋回弹（与外网查询一致）
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(codes.enumerated()), id: \.offset) { index, code in
                                Button {
                                    showSheet(.detail(index))
                                } label: {
                                    HStack(spacing: 12) {
                                        Text(code)
                                            .font(.system(size: 17, weight: .medium, design: .monospaced))
                                            .foregroundColor(.primary)
                                        Spacer(minLength: 8)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(.secondary)
                                    }
                                    .padding(.horizontal, 16)
                                    .frame(height: 50)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(PlainButtonStyle())

                                if index < codes.count - 1 {
                                    Divider()
                                        .padding(.leading, 16)
                                }
                            }
                        }
                        .id("listTop")
                    }
                    .onChange(of: codes.count) { _ in
                        proxy.scrollTo("listTop", anchor: .top)
                    }
                }
            }
        }
    }

    // MARK: - 覆盖层

    @ViewBuilder
    private var exportingOverlay: some View {
        if exporting {
            ZStack {
                Color.black.opacity(0.16).ignoresSafeArea()
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在生成…")
                        .font(.subheadline)
                        .foregroundColor(.primary)
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 20)
                .background(Color(.systemBackground))
                .cornerRadius(12)
            }
            .allowsHitTesting(true)
        }
    }

    private var toastOverlay: some View {
        VStack {
            Spacer()
            if let msg = toast {
                Text(msg)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.78))
                    .cornerRadius(10)
                    .padding(.horizontal, 32)
                    .padding(.bottom, 44)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: toast)
    }

    // MARK: - 状态与交互

    private var inputIsEmpty: Bool {
        inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 实时统计输入框里的有效单号与格式不符行数（不点生成也能看到准备情况）
    private var liveStats: (valid: Int, skipped: Int) {
        var valid = 0
        var skipped = 0
        for rawLine in inputText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if isValidDanhao(line) {
                valid += 1
            } else {
                skipped += 1
            }
        }
        return (valid, skipped)
    }

    private var liveValidCount: Int { liveStats.valid }

    /// codes 非空且输入框没被改过 → 显示「已生成」；输入一改就回到「准备生成」提示
    private var showsInputHint: Bool {
        codes.isEmpty || inputText != generatedText
    }

    private var inputHintIsWarning: Bool {
        liveStats.valid == 0 && liveStats.skipped > 0
    }

    private var inputHint: String {
        let stats = liveStats
        if stats.valid > 0 {
            return stats.skipped > 0
                ? "\(stats.valid) 个有效单号准备生成，\(stats.skipped) 个格式不对"
                : "\(stats.valid) 个有效单号准备生成"
        }
        return "\(stats.skipped) 个格式不对"
    }

    private func isValidDanhao(_ text: String) -> Bool {
        guard text.count == 13 else { return false }
        for ch in text {
            guard ch >= "0", ch <= "9" else { return false }
        }
        guard let first = text.first else { return false }
        return "981".contains(first)
    }

    private func generate() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        var valid: [String] = []
        var skipped = 0
        for rawLine in inputText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if isValidDanhao(line) {
                valid.append(line)
            } else {
                skipped += 1
            }
        }

        withAnimation {
            codes = valid
            skippedCount = skipped
        }
        generatedText = inputText

        if !valid.isEmpty {
            DanhaoHistoryStore.shared.add(codes: valid)

            let width = UIScreen.main.bounds.width
            DanhaoImageCache.shared.prepare(
                codes: valid,
                barcodeWidth: width - 40,
                qrSide: min(200, width - 100),
                scale: UIScreen.main.scale
            )
        }
    }

    private func clearInput() {
        inputText = ""
        skippedCount = 0
        resetCaretToken += 1
    }

    private func pasteFromClipboard() {
        guard let str = UIPasteboard.general.string, !str.isEmpty else { return }
        if inputText.isEmpty {
            inputText = str
        } else {
            inputText += "\n" + str
        }
        resetCaretToken += 1
    }

    private func showToast(_ msg: String) {
        withAnimation { toast = msg }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if toast == msg {
                withAnimation { toast = nil }
            }
        }
    }

    // MARK: - 导出

    private func exportPDF() {
        guard !codes.isEmpty else { return }
        let snapshot = codes
        exporting = true
        DispatchQueue.global(qos: .userInitiated).async {
            let url = DanhaoExporter.makePDF(codes: snapshot)
            DispatchQueue.main.async {
                exporting = false
                if let url = url {
                    DanhaoSharePresenter.present(url)
                } else {
                    showToast("PDF 生成失败，请重试")
                }
            }
        }
    }

    private func exportImages() {
        guard !codes.isEmpty else { return }
        let snapshot = codes
        exporting = true
        DanhaoExporter.saveImagesToAlbum(codes: snapshot) { result in
            DispatchQueue.main.async {
                exporting = false
                switch result {
                case .success(let count):
                    showToast("已保存 \(count) 张图片到相册")
                case .failure:
                    showToast("保存失败，请检查相册权限")
                }
            }
        }
    }
}

// MARK: - 详情页（第 N/M 个，循环左右滑动，可双指放大）

struct DanhaoBarcodeDetailView: View {

    let codes: [String]

    @State private var current: Int
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var dragOffset: CGFloat = 0
    @State private var animating = false
    @State private var cacheVersion = 0

    init(codes: [String], startIndex: Int) {
        self.codes = codes
        let safeIndex = codes.isEmpty ? 0 : min(max(startIndex, 0), codes.count - 1)
        _current = State(initialValue: safeIndex)
    }

    var body: some View {
        Group {
            if codes.isEmpty {
                Text("没有单号")
                    .font(.subheadline)
                    .foregroundColor(.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geo in
                    let width = geo.size.width
                    let _ = cacheVersion
            VStack(spacing: 0) {
                Text("第 \(current + 1)/\(codes.count) 个")
                    .font(.headline)
                    .foregroundColor(.primary)
                    .padding(.vertical, 10)

                ZStack {
                    // 三页各自布局在屏幕容器内、只做绘制位移。
                    // 旧写法把三页塞进 3 倍宽 HStack 再整体 offset，下一页落在父容器外，
                    // 拖动时 SwiftUI 常常不绘制它（表现就是一边滑出空白、另一边正常）。
                    if codes.count > 1 {
                        page(codes[previousIndex], width: width)
                            .offset(x: -width + dragOffset)
                        page(codes[nextIndex], width: width)
                            .offset(x: width + dragOffset)
                    }
                    // 当前页最后绘制，压在最上层
                    page(codes[current], width: width)
                        .offset(x: dragOffset)
                }
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .clipped()
                .contentShape(Rectangle())
                // 左右翻页用 UISwipeGestureRecognizer 识别（离散手势，不抢系统 sheet 的纵向下拉）
                .background(
                    DanhaoSwipeInstaller(
                        onSwipeLeft: { goToNext(width: width) },
                        onSwipeRight: { goToPrevious(width: width) }
                    )
                )
                .onAppear { prefetchNeighbors(width: width) }
                .onChange(of: geo.size) { _ in prefetchNeighbors(width: geo.size.width) }
                .onChange(of: current) { _ in prefetchNeighbors(width: width) }
            }
                }
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private var previousIndex: Int {
        guard !codes.isEmpty else { return 0 }
        return (current - 1 + codes.count) % codes.count
    }

    private var nextIndex: Int {
        guard !codes.isEmpty else { return 0 }
        return (current + 1) % codes.count
    }

    private func goToNext(width: CGFloat) {
        let count = codes.count
        guard count > 1, !animating else { return }
        animating = true
        withAnimation(.easeOut(duration: 0.24)) {
            dragOffset = -width
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
            current = (current + 1) % count
            dragOffset = 0
            scale = 1
            baseScale = 1
            animating = false
        }
    }

    private func goToPrevious(width: CGFloat) {
        let count = codes.count
        guard count > 1, !animating else { return }
        animating = true
        withAnimation(.easeOut(duration: 0.24)) {
            dragOffset = width
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
            current = (current - 1 + count) % count
            dragOffset = 0
            scale = 1
            baseScale = 1
            animating = false
        }
    }

    /// 左右相邻页的图放后台预生成：滑过去时直接命中缓存，主线程只画当前页
    private func prefetchNeighbors(width: CGFloat) {
        guard width > 1, codes.count > 1 else { return }
        let barcodeWidth = width - 40
        let qrSide = min(200, width - 100)
        let scale = UIScreen.main.scale
        let prev = codes[previousIndex]
        let next = codes[nextIndex]
        let token = cacheVersion
        DispatchQueue.global(qos: .userInitiated).async {
            _ = DanhaoBarcodeRenderer.code128(prev, maxWidthPt: barcodeWidth, heightPt: 96, displayScale: scale)
            _ = DanhaoBarcodeRenderer.qr(prev, sidePt: qrSide, displayScale: scale)
            _ = DanhaoBarcodeRenderer.code128(next, maxWidthPt: barcodeWidth, heightPt: 96, displayScale: scale)
            _ = DanhaoBarcodeRenderer.qr(next, sidePt: qrSide, displayScale: scale)
            DispatchQueue.main.async {
                if cacheVersion == token {
                    cacheVersion += 1
                }
            }
        }
    }

    /// 三页常驻渲染：相邻页也提前出图，拖动时直接跟手，不会出现空白页
    private func page(_ code: String, width: CGFloat) -> some View {
        return VStack(spacing: 16) {
            barcodeCard(code, maxWidth: width - 40)
            qrCard(code, sidePt: min(200, width - 100))
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .center)
        .padding(.vertical, 12)
        .scaleEffect(scale)
        .onTapGesture(count: 2) {
            withAnimation(.easeOut(duration: 0.2)) {
                scale = 1
                baseScale = 1
            }
        }
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { value in
                    scale = min(max(baseScale * value, 1), 3)
                }
                .onEnded { _ in
                    baseScale = scale
                }
        )
    }

    private func barcodeCard(_ code: String, maxWidth: CGFloat) -> some View {
        VStack(spacing: 10) {
            if let output = DanhaoBarcodeRenderer.code128(
                code,
                maxWidthPt: maxWidth,
                heightPt: 96
            ) {
                Image(uiImage: output.image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: output.pointSize.width, height: output.pointSize.height)
            } else {
                Text("条形码生成失败")
                    .font(.subheadline)
                    .foregroundColor(.red)
                    .frame(height: 96)
            }
            Text(code)
                .font(.system(size: 16, weight: .semibold, design: .monospaced))
                .foregroundColor(.black)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Color.white)
        .cornerRadius(10)
    }

    private func qrCard(_ code: String, sidePt: CGFloat) -> some View {
        VStack(spacing: 10) {
            if let output = DanhaoBarcodeRenderer.qr(code, sidePt: sidePt) {
                Image(uiImage: output.image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: output.pointSize.width, height: output.pointSize.height)
            } else {
                Text("二维码生成失败")
                    .font(.subheadline)
                    .foregroundColor(.red)
                    .frame(height: sidePt)
            }
            Text(code)
                .font(.system(size: 16, weight: .semibold, design: .monospaced))
                .foregroundColor(.black)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(Color.white)
        .cornerRadius(10)
    }
}

// MARK: - 左右滑识别（不抢系统下拉）

/// 详情页左右翻页用离散的 UISwipeGestureRecognizer，而不是 DragGesture：
/// DragGesture 会吃掉系统 sheet 的纵向下拉手势，swipe 只识别快速水平滑动，纵向手势留给系统，
/// 下拉的跟手位移、缩放、背景渐暗、松手回弹全部由系统处理。
struct DanhaoSwipeInstaller: UIViewControllerRepresentable {

    let onSwipeLeft: () -> Void
    let onSwipeRight: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIViewController {
        let vc = InstallerViewController()
        vc.coordinator = context.coordinator
        vc.view.backgroundColor = .clear
        vc.view.isUserInteractionEnabled = false
        return vc
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        context.coordinator.parent = self
    }

    final class InstallerViewController: UIViewController {
        weak var coordinator: Coordinator?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            // 沿 parent 链取最外层容器视图：手势覆盖整页，同时不拦截按钮点击
            var hostVC: UIViewController? = parent
            while let next = hostVC?.parent { hostVC = next }
            if let host = hostVC?.view {
                coordinator?.install(on: host)
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            coordinator?.uninstall()
        }
    }

    final class Coordinator: NSObject {
        var parent: DanhaoSwipeInstaller
        private weak var host: UIView?
        private var leftGesture: UISwipeGestureRecognizer?
        private var rightGesture: UISwipeGestureRecognizer?

        init(_ parent: DanhaoSwipeInstaller) {
            self.parent = parent
        }

        func install(on view: UIView) {
            if host === view, leftGesture != nil { return }
            uninstall()
            let left = UISwipeGestureRecognizer(target: self, action: #selector(handleLeft))
            left.direction = .left
            let right = UISwipeGestureRecognizer(target: self, action: #selector(handleRight))
            right.direction = .right
            view.addGestureRecognizer(left)
            view.addGestureRecognizer(right)
            host = view
            leftGesture = left
            rightGesture = right
        }

        func uninstall() {
            if let left = leftGesture, let view = left.view { view.removeGestureRecognizer(left) }
            if let right = rightGesture, let view = right.view { view.removeGestureRecognizer(right) }
            leftGesture = nil
            rightGesture = nil
            host = nil
        }

        @objc private func handleLeft() { parent.onSwipeLeft() }
        @objc private func handleRight() { parent.onSwipeRight() }
    }
}

// MARK: - 分享面板（直接 present，避免和多层 sheet 冲突）

enum DanhaoSharePresenter {

    static func present(_ url: URL) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow })
        guard var top = window?.rootViewController else { return }
        while let presented = top.presentedViewController {
            top = presented
        }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // 分享结束（成功或取消）都删掉临时 PDF，做到零残留；延后一点等接收方读完
        activity.completionHandler = { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        if let popover = activity.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(
                x: top.view.bounds.midX,
                y: top.view.bounds.midY,
                width: 0,
                height: 0
            )
            popover.permittedArrowDirections = []
        }
        top.present(activity, animated: true)
    }
}

// MARK: - 导出（PDF / 图片存相册）

enum DanhaoExporter {

    enum ExportError: Error {
        case noPermission
        case renderFailed
    }

    /// A4 竖版，3 列 × 7 行 = 每页 21 个标签；条码按约 300dpi 渲染，打印后扫码枪可读。
    static func makePDF(codes: [String]) -> URL? {
        guard !codes.isEmpty else { return nil }

        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
        let columns = 3
        let rows = 6
        let perPage = columns * rows
        let pageCount = Int(ceil(Double(codes.count) / Double(perPage)))

        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let data = renderer.pdfData { context in
            for page in 0..<pageCount {
                context.beginPage()

                let title = "条码生成  \(page + 1)/\(pageCount)"
                (title as NSString).draw(
                    at: CGPoint(x: 24, y: 18),
                    withAttributes: [
                        .font: UIFont.systemFont(ofSize: 9, weight: .medium),
                        .foregroundColor: UIColor.darkGray
                    ]
                )

                let margin: CGFloat = 24
                let top: CGFloat = 38
                let labelW = (pageRect.width - margin * 2 - CGFloat(columns - 1) * 6) / CGFloat(columns)
                let labelH = (pageRect.height - top - margin) / CGFloat(rows)

                let start = page * perPage
                let end = min(start + perPage, codes.count)
                for index in start..<end {
                    let offset = index - start
                    let col = offset % columns
                    let row = offset / columns
                    let x = margin + CGFloat(col) * (labelW + 6)
                    let y = top + CGFloat(row) * labelH
                    drawLabel(
                        code: codes[index],
                        index: index + 1,
                        total: codes.count,
                        in: CGRect(x: x, y: y, width: labelW, height: labelH - 2)
                    )
                }
            }
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy年MM月dd号HH点mm分"
        let name = "\(codes.count)个生成条码\(formatter.string(from: Date())).pdf"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// 单个标签：条码 → 单号 → 二维码 → 第 i/N 个，全部同一条竖中线上
    private static func drawLabel(code: String, index: Int, total: Int, in rect: CGRect) {
        let border = UIBezierPath(rect: rect)
        UIColor(white: 0.82, alpha: 1).setStroke()
        border.lineWidth = 0.5
        border.stroke()

        let content = CGRect(x: rect.minX + 6, y: rect.minY, width: rect.width - 12, height: rect.height)

        // 1. 条形码（最上，以条码自身宽度居中）
        if let barcode = DanhaoBarcodeRenderer.code128(
            code,
            maxWidthPt: content.width,
            heightPt: 28,
            displayScale: 4.0
        ) {
            barcode.image.draw(
                in: CGRect(
                    x: content.minX + (content.width - barcode.pointSize.width) / 2,
                    y: rect.minY + 4,
                    width: barcode.pointSize.width,
                    height: barcode.pointSize.height
                )
            )
        }

        // 2. 单号（条码下方，以条码宽度为基准居中）
        let codeAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 9, weight: .medium),
            .foregroundColor: UIColor.black
        ]
        drawCentered(code, in: content, y: rect.minY + 36, attrs: codeAttrs)

        // 3. 二维码（单号下方，居中）
        if let qr = DanhaoBarcodeRenderer.qr(code, sidePt: 40, displayScale: 4.0) {
            qr.image.draw(
                in: CGRect(
                    x: content.minX + (content.width - qr.pointSize.width) / 2,
                    y: rect.minY + 49,
                    width: qr.pointSize.width,
                    height: qr.pointSize.height
                )
            )
        }

        // 4. 第 i/N 个（最下，居中）
        let indexAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 7, weight: .regular),
            .foregroundColor: UIColor.darkGray
        ]
        drawCentered("第\(index)/\(total)个", in: content, y: rect.minY + 108, attrs: indexAttrs)
    }

    private static func drawCentered(
        _ text: String,
        in rect: CGRect,
        y: CGFloat,
        attrs: [NSAttributedString.Key: Any]
    ) {
        let textSize = (text as NSString).size(withAttributes: attrs)
        let x = rect.minX + (rect.width - textSize.width) / 2
        (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attrs)
    }

    /// 每个单号一张 1200×900 白底图：条码 → 单号 → 二维码 → 第 i/N 个，全部同一条竖中线上
    static func pngData(for code: String, index: Int, total: Int) -> Data? {
        let size = CGSize(width: 1200, height: 900)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))

            // 1. 条形码（最上，以条码自身宽度居中）
            if let barcode = DanhaoBarcodeRenderer.code128(
                code,
                maxWidthPt: 1080,
                heightPt: 200,
                displayScale: 1
            ) {
                barcode.image.draw(
                    in: CGRect(
                        x: (size.width - barcode.pointSize.width) / 2,
                        y: 60,
                        width: barcode.pointSize.width,
                        height: barcode.pointSize.height
                    )
                )
            }

            // 2. 单号（条码下方，以条码宽度为基准居中）
            let codeAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 68, weight: .semibold),
                .foregroundColor: UIColor.black
            ]
            drawCentered(code, in: CGRect(origin: .zero, size: size), y: 300, attrs: codeAttrs)

            // 3. 二维码（单号下方，居中）
            if let qr = DanhaoBarcodeRenderer.qr(code, sidePt: 240, displayScale: 1) {
                qr.image.draw(
                    in: CGRect(
                        x: (size.width - qr.pointSize.width) / 2,
                        y: 415,
                        width: qr.pointSize.width,
                        height: qr.pointSize.height
                    )
                )
            }

            // 4. 第 i/N 个（最下，居中）
            let indexAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 52, weight: .regular),
                .foregroundColor: UIColor.darkGray
            ]
            drawCentered("第\(index)/\(total)个", in: CGRect(origin: .zero, size: size), y: 770, attrs: indexAttrs)
        }
        return image.pngData()
    }

    /// 保存到相册：需要「仅添加」权限，一次请求写入全部图片。
    static func saveImagesToAlbum(codes: [String], completion: @escaping (Result<Int, Error>) -> Void) {
        guard !codes.isEmpty else {
            completion(.failure(ExportError.renderFailed))
            return
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                completion(.failure(ExportError.noPermission))
                return
            }

            var payloads: [Data] = []
            payloads.reserveCapacity(codes.count)
            for (offset, code) in codes.enumerated() {
                if let data = pngData(for: code, index: offset + 1, total: codes.count) {
                    payloads.append(data)
                }
            }
            guard !payloads.isEmpty else {
                completion(.failure(ExportError.renderFailed))
                return
            }

            PHPhotoLibrary.shared().performChanges {
                for data in payloads {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, data: data, options: nil)
                }
            } completionHandler: { success, error in
                if success {
                    completion(.success(payloads.count))
                } else {
                    completion(.failure(error ?? ExportError.renderFailed))
                }
            }
        }
    }
}

// MARK: - 条码/二维码渲染

enum DanhaoBarcodeRenderer {

    struct Output {
        let image: UIImage
        var pointSize: CGSize { image.size }
    }

    private static let context = CIContext(options: [.useSoftwareRenderer: false])
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 80
        return cache
    }()

    /// Code 128：13 位数字用 Code C 子集压缩，模块数最少、条宽最大，扫码枪最容易读。
    /// 宽度按「模块整数像素」向下取整，保证每条边都是锐利的整数像素边界。
    static func code128(
        _ text: String,
        maxWidthPt: CGFloat,
        heightPt: CGFloat,
        displayScale: CGFloat? = nil,
        allowRender: Bool = true,
        persistToDisk: Bool = true
    ) -> Output? {
        let scale = displayScale ?? UIScreen.main.scale
        let key = "c128|\(text)|\(Int(maxWidthPt.rounded()))|\(Int(heightPt.rounded()))|\(Int(scale.rounded()))" as NSString
        if let cached = cache.object(forKey: key) {
            return Output(image: cached)
        }

        let diskKey = DanhaoImageCache.barcodeKey(
            code: text,
            maxWidthPt: maxWidthPt,
            heightPt: heightPt,
            scale: scale
        )
        if let diskImage = DanhaoImageCache.shared.loadImage(key: diskKey, scale: scale) {
            cache.setObject(diskImage, forKey: key)
            return Output(image: diskImage)
        }

        guard allowRender else { return nil }
        guard let filter = CIFilter(name: "CICode128BarcodeGenerator"),
              let data = text.data(using: .ascii) else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        // Code 128 规范要求两端静区 ≥10 倍窄条宽；CoreImage 默认 7 偏窄，打印裁切后容易拒读
        filter.setValue(10, forKey: "inputQuietSpace")
        guard let ci = filter.outputImage,
              ci.extent.width > 0,
              ci.extent.height > 0 else { return nil }

        let modules = ci.extent.width
        let modulePx = max(1, floor((maxWidthPt * scale) / modules))
        let widthPx = modulePx * modules
        let heightPx = heightPt * scale
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: modulePx, y: heightPx / ci.extent.height))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }

        let image = composedWhite(
            cg: cg,
            canvasPx: CGSize(width: widthPx, height: heightPx),
            insetPx: 0,
            scale: scale
        )
        cache.setObject(image, forKey: key)
        if persistToDisk {
            DanhaoImageCache.shared.saveImage(image, key: diskKey)
        }
        return Output(image: image)
    }

    /// 二维码：纠错级别 M（13 位单号很短，M 足够，模块数比 H 少、单块更大更好扫）。
    /// 输出四周补 4 个模块静区，打印/屏幕显示都不会因为贴边扫不出。
    static func qr(
        _ text: String,
        sidePt: CGFloat,
        displayScale: CGFloat? = nil,
        allowRender: Bool = true,
        persistToDisk: Bool = true
    ) -> Output? {
        let scale = displayScale ?? UIScreen.main.scale
        let key = "qr|\(text)|\(Int(sidePt.rounded()))|\(Int(scale.rounded()))" as NSString
        if let cached = cache.object(forKey: key) {
            return Output(image: cached)
        }

        let diskKey = DanhaoImageCache.qrKey(code: text, sidePt: sidePt, scale: scale)
        if let diskImage = DanhaoImageCache.shared.loadImage(key: diskKey, scale: scale) {
            cache.setObject(diskImage, forKey: key)
            return Output(image: diskImage)
        }

        guard allowRender else { return nil }
        guard let filter = CIFilter(name: "CIQRCodeGenerator"),
              let data = text.data(using: .utf8) else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let ci = filter.outputImage,
              ci.extent.width > 0 else { return nil }

        let modules = ci.extent.width
        let modulePx = max(1, floor((sidePt * scale) / modules))
        let sidePx = modulePx * modules
        let quietPx = modulePx * 4
        let canvasPx = sidePx + quietPx * 2
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: modulePx, y: modulePx))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }

        let image = composedWhite(
            cg: cg,
            canvasPx: CGSize(width: canvasPx, height: canvasPx),
            insetPx: quietPx,
            scale: scale
        )
        cache.setObject(image, forKey: key)
        if persistToDisk {
            DanhaoImageCache.shared.saveImage(image, key: diskKey)
        }
        return Output(image: image)
    }

    /// CoreImage 输出是黑条 + 透明背景，深色模式下会看不见，必须合成不透明白底。
    /// 白底同时充当静区，保证任何背景色下都能扫。
    private static func composedWhite(
        cg: CGImage,
        canvasPx: CGSize,
        insetPx: CGFloat,
        scale: CGFloat
    ) -> UIImage {
        let ptSize = CGSize(width: canvasPx.width / scale, height: canvasPx.height / scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: ptSize, format: format)
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: ptSize))
            let drawRect = CGRect(
                x: insetPx / scale,
                y: insetPx / scale,
                width: (canvasPx.width - insetPx * 2) / scale,
                height: (canvasPx.height - insetPx * 2) / scale
            )
            let src = UIImage(cgImage: cg, scale: 1, orientation: .up)
            src.draw(in: drawRect)
        }
    }
}
