import SwiftUI
import UIKit
import CoreImage

// MARK: - 单号条码模块（Code 128 + 二维码，支持批量）

struct DanhaoBarcodeView: View {

    @Environment(\.presentationMode) private var presentationMode

    @State private var inputText = ""
    @State private var codes: [String] = []
    @State private var skippedCount = 0
    @State private var toast: String?
    @State private var keyboardVisible = false
    @State private var resetCaretToken = 0
    @State private var detailTarget: BarcodeDetailTarget?

    private struct BarcodeDetailTarget: Identifiable {
        let index: Int
        var id: Int { index }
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
                Button {
                    showExportPlaceholder()
                } label: {
                    Text("导出")
                        .font(.body)
                        .foregroundColor(codes.isEmpty ? Color.gray : Color.blue)
                        .frame(width: 44, height: 28)
                        .contentShape(Rectangle())
                }
                .disabled(codes.isEmpty)
            }
        }
        .sheet(item: $detailTarget) { target in
            DanhaoBarcodeDetailView(codes: codes, startIndex: target.index)
        }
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
                                detailTarget = BarcodeDetailTarget(index: index)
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

    // MARK: - toast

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

    private func showExportPlaceholder() {
        showToast("导出功能稍后开放")
    }

    private func showToast(_ msg: String) {
        withAnimation { toast = msg }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if toast == msg {
                withAnimation { toast = nil }
            }
        }
    }
}

// MARK: - 详情页（第 N/M 个，左右滑动切换，可双指放大）

struct DanhaoBarcodeDetailView: View {

    let codes: [String]

    @State private var current: Int
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @Environment(\.presentationMode) private var presentationMode

    init(codes: [String], startIndex: Int) {
        self.codes = codes
        let safeIndex = codes.isEmpty ? 0 : min(max(startIndex, 0), codes.count - 1)
        _current = State(initialValue: safeIndex)
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Text("第 \(current + 1)/\(codes.count) 个")
                    .font(.headline)
                    .foregroundColor(.primary)
                    .padding(.vertical, 10)

                TabView(selection: $current) {
                    ForEach(codes.indices, id: \.self) { index in
                        page(codes[index])
                            .tag(index)
                    }
                }
                .tabViewStyle(PageTabViewStyle(indexDisplayMode: .never))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("单号条码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
    }

    private func page(_ code: String) -> some View {
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    barcodeCard(code, maxWidth: geo.size.width - 40)
                    qrCard(code, sidePt: min(200, geo.size.width - 100))
                }
                .frame(maxWidth: .infinity, minHeight: max(geo.size.height - 24, 0))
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
        }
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
    static func code128(_ text: String, maxWidthPt: CGFloat, heightPt: CGFloat) -> Output? {
        let scale = UIScreen.main.scale
        let key = "c128|\(text)|\(Int(maxWidthPt.rounded()))|\(Int(heightPt.rounded()))|\(Int(scale))" as NSString
        if let cached = cache.object(forKey: key) {
            return Output(image: cached)
        }
        guard let filter = CIFilter(name: "CICode128BarcodeGenerator"),
              let data = text.data(using: .ascii) else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue(7, forKey: "inputQuietSpace")
        guard let ci = filter.outputImage,
              ci.extent.width > 0,
              ci.extent.height > 0 else { return nil }

        let modules = ci.extent.width
        let modulePx = max(1, floor((maxWidthPt * scale) / modules))
        let widthPx = modulePx * modules
        let heightPx = heightPt * scale
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: modulePx, y: heightPx / ci.extent.height))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }

        let image = composedWhite(cg: cg, canvasPx: CGSize(width: widthPx, height: heightPx), insetPx: 0)
        cache.setObject(image, forKey: key)
        return Output(image: image)
    }

    /// 二维码：纠错级别 M（13 位单号很短，M 足够，模块数比 H 少、单块更大更好扫）。
    /// 输出四周补 4 个模块静区，打印/屏幕显示都不会因为贴边扫不出。
    static func qr(_ text: String, sidePt: CGFloat) -> Output? {
        let scale = UIScreen.main.scale
        let key = "qr|\(text)|\(Int(sidePt.rounded()))|\(Int(scale))" as NSString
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

        let image = composedWhite(cg: cg, canvasPx: CGSize(width: canvasPx, height: canvasPx), insetPx: quietPx)
        cache.setObject(image, forKey: key)
        return Output(image: image)
    }

    /// CoreImage 输出是黑条 + 透明背景，深色模式下会看不见，必须合成不透明白底。
    /// 白底同时充当静区，保证任何背景色下都能扫。
    private static func composedWhite(cg: CGImage, canvasPx: CGSize, insetPx: CGFloat) -> UIImage {
        let scale = UIScreen.main.scale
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
