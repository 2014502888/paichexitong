import SwiftUI
import UIKit
import CoreImage
import Photos

// MARK: - 单号条码模块（Code 128 + 二维码，支持批量、历史、导出）

struct DanhaoBarcodeView: View {

    @Environment(\.presentationMode) private var presentationMode

    @State private var inputText = ""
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

        var id: String {
            switch self {
            case .detail(let index): return "detail-\(index)"
            case .history: return "history"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            inputSection
            resultList
        }
        .navigationTitle("单号条码")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .interactiveEdgeSwipeBack { presentationMode.wrappedValue.dismiss() }
        .ignoresSafeArea(.keyboard)
        .onAppear { FullScreenBack.install() }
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
                HStack(spacing: 16) {
                    Button {
                        activeSheet = .history
                    } label: {
                        Text("历史")
                            .font(.body)
                            .foregroundColor(.blue)
                    }

                    Button {
                        showExportDialog = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.body)
                            .foregroundColor(codes.isEmpty ? Color.gray : Color.blue)
                            .frame(width: 28, height: 28)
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
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .detail(let index):
                NavigationView {
                    DanhaoBarcodeDetailView(codes: codes, startIndex: index)
                        .navigationTitle("单号条码")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button {
                                    activeSheet = nil
                                } label: {
                                    Image(systemName: "chevron.left")
                                        .font(.body)
                                        .foregroundColor(.blue)
                                        .frame(width: 28, height: 28)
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
            }
        }
        .overlay(exportingOverlay)
        .overlay(toastOverlay)
    }

    // MARK: - 输入区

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
                if codes.isEmpty {
                    Text("单号（每行一个，13 位，9/8/1 开头）")
                } else {
                    Text("已生成 \(codes.count) 个")
                    if skippedCount > 0 {
                        Text("（跳过 \(skippedCount) 行格式不符）")
                    }
                }
            }
            .font(.subheadline)
            .foregroundColor(.secondary)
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
                    .background(hasInput ? Color.blue : Color.gray.opacity(0.35))
                    .foregroundColor(hasInput ? .white : .gray)
                    .cornerRadius(10)
            }
            .disabled(!hasInput)
            .padding(.horizontal, 34)
        }
        .padding(.horizontal)
        .padding(.bottom, 12)
    }

    // MARK: - 单号列表

    private var resultList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if codes.isEmpty {
                    Text("生成后在这里显示单号")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 64)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(codes.enumerated()), id: \.offset) { index, code in
                            Button {
                                activeSheet = .detail(index)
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
            }
            .onChange(of: codes.count) { _ in
                proxy.scrollTo("listTop", anchor: .top)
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

    private var hasInput: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

        if !valid.isEmpty {
            DanhaoHistoryStore.shared.add(codes: valid)
        }

        if valid.isEmpty {
            showToast(skipped > 0 ? "没有有效单号（\(skipped) 行格式不符）" : "请先粘贴单号")
        } else if skipped > 0 {
            showToast("已生成 \(valid.count) 个，跳过 \(skipped) 行格式不符")
        } else {
            showToast("已生成 \(valid.count) 个")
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
    @Environment(\.presentationMode) private var presentationMode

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
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geo in
                    let width = geo.size.width
            VStack(spacing: 0) {
                Text("第 \(current + 1)/\(codes.count) 个")
                    .font(.headline)
                    .foregroundColor(.primary)
                    .padding(.vertical, 10)

                ZStack {
                    HStack(spacing: 0) {
                        page(codes[previousIndex], width: width)
                        page(codes[current], width: width)
                        page(codes[nextIndex], width: width)
                    }
                    .frame(width: width * 3, alignment: .leading)
                    .offset(x: -width + dragOffset)
                }
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .clipped()
                .contentShape(Rectangle())
                .simultaneousGesture(pageDrag(width: width))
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

    private func pageDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard !animating, codes.count > 1 else {
                    dragOffset = 0
                    return
                }
                // 只有横向位移占优时才跟手翻页，垂直下拉交给 sheet 关闭，避免抢掉下拉手势
                dragOffset = abs(dx) > abs(dy) ? dx : 0
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height

                // 向下拖：系统 sheet 会自己下拉关闭；这里做兜底，防止内层手势抢掉系统手势
                if dy > 100, abs(dy) > abs(dx) * 1.2 {
                    withAnimation(.easeOut(duration: 0.18)) { dragOffset = 0 }
                    presentationMode.wrappedValue.dismiss()
                    return
                }

                guard !animating, codes.count > 1 else {
                    withAnimation(.easeOut(duration: 0.18)) { dragOffset = 0 }
                    return
                }
                let threshold: CGFloat = 60
                if dx < -threshold {
                    goToNext(width: width)
                } else if dx > threshold {
                    goToPrevious(width: width)
                } else {
                    withAnimation(.easeOut(duration: 0.18)) { dragOffset = 0 }
                }
            }
    }

    private func goToNext(width: CGFloat) {
        let count = codes.count
        guard count > 1 else { return }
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
        guard count > 1 else { return }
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

    private func page(_ code: String, width: CGFloat) -> some View {
        VStack(spacing: 16) {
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
            if let output = DanhaoBarcodeRenderer.code128(code, maxWidthPt: maxWidth, heightPt: 96) {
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
        let rows = 7
        let perPage = columns * rows
        let pageCount = Int(ceil(Double(codes.count) / Double(perPage)))

        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let data = renderer.pdfData { context in
            for page in 0..<pageCount {
                context.beginPage()

                let title = "单号条码  \(page + 1)/\(pageCount)"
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
                        in: CGRect(x: x, y: y, width: labelW, height: labelH - 2)
                    )
                }
            }
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmm"
        let name = "单号条码_\(formatter.string(from: Date())).pdf"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private static func drawLabel(code: String, in rect: CGRect) {
        let border = UIBezierPath(rect: rect)
        UIColor(white: 0.82, alpha: 1).setStroke()
        border.lineWidth = 0.5
        border.stroke()

        let barcodeWidth = rect.width - 12
        if let barcode = DanhaoBarcodeRenderer.code128(
            code,
            maxWidthPt: barcodeWidth,
            heightPt: 32,
            displayScale: 4.0
        ) {
            barcode.image.draw(
                in: CGRect(
                    x: rect.minX + 6,
                    y: rect.minY + 6,
                    width: barcode.pointSize.width,
                    height: barcode.pointSize.height
                )
            )
        }

        if let qr = DanhaoBarcodeRenderer.qr(code, sidePt: 38, displayScale: 4.0) {
            qr.image.draw(
                in: CGRect(
                    x: rect.minX + 6,
                    y: rect.minY + 46,
                    width: qr.pointSize.width,
                    height: qr.pointSize.height
                )
            )
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 8, weight: .medium),
            .foregroundColor: UIColor.black
        ]
        (code as NSString).draw(at: CGPoint(x: rect.minX + 56, y: rect.minY + 60), withAttributes: attrs)
    }

    /// 每个单号一张 1200×700 白底图：条码在上、二维码和单号文字在下。
    static func pngData(for code: String) -> Data? {
        let size = CGSize(width: 1200, height: 700)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))

            if let barcode = DanhaoBarcodeRenderer.code128(
                code,
                maxWidthPt: 1080,
                heightPt: 210,
                displayScale: 1
            ) {
                barcode.image.draw(
                    in: CGRect(
                        x: (size.width - barcode.pointSize.width) / 2,
                        y: 56,
                        width: barcode.pointSize.width,
                        height: barcode.pointSize.height
                    )
                )
            }

            if let qr = DanhaoBarcodeRenderer.qr(code, sidePt: 230, displayScale: 1) {
                qr.image.draw(
                    in: CGRect(
                        x: 90,
                        y: 330,
                        width: qr.pointSize.width,
                        height: qr.pointSize.height
                    )
                )
            }

            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 54, weight: .semibold),
                .foregroundColor: UIColor.black
            ]
            (code as NSString).draw(at: CGPoint(x: 400, y: 420), withAttributes: attrs)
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
            for code in codes {
                if let data = pngData(for: code) {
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
        displayScale: CGFloat? = nil
    ) -> Output? {
        let scale = displayScale ?? UIScreen.main.scale
        let key = "c128|\(text)|\(Int(maxWidthPt.rounded()))|\(Int(heightPt.rounded()))|\(Int(scale.rounded()))" as NSString
        if let cached = cache.object(forKey: key) {
            return Output(image: cached)
        }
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
        return Output(image: image)
    }

    /// 二维码：纠错级别 M（13 位单号很短，M 足够，模块数比 H 少、单块更大更好扫）。
    /// 输出四周补 4 个模块静区，打印/屏幕显示都不会因为贴边扫不出。
    static func qr(
        _ text: String,
        sidePt: CGFloat,
        displayScale: CGFloat? = nil
    ) -> Output? {
        let scale = displayScale ?? UIScreen.main.scale
        let key = "qr|\(text)|\(Int(sidePt.rounded()))|\(Int(scale.rounded()))" as NSString
        if let cached = cache.object(forKey: key) {
            return Output(image: cached)
        }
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
