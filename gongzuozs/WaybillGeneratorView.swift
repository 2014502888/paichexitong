import SwiftUI
import UIKit
import PDFKit

/// 统一从最顶层控制器弹系统分享：UIActivityViewController 塞在 SwiftUI sheet 里，
/// 用户关掉分享后 sheet 状态容易卡住，导致后续点预览/编辑又弹出旧的分享面板。
func presentSystemShare(_ items: [Any]) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let keyWindow = scene.windows.first(where: { $0.isKeyWindow }),
              let root = keyWindow.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = vc.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
        }
        top.present(vc, animated: true)
    }
}

// MARK: - 单号生成（对应主页「条码生成」里的「生成」入口）

struct WaybillGeneratorView: View {
    @ObservedObject private var store = WaybillStore.shared
    @Environment(\.presentationMode) private var presentationMode

    @State private var activeSheet: GeneratorSheet?
    @State private var exportRecord: WaybillRecord?
    @State private var showExportOptions = false
    @State private var loadingId: UUID?
    @State private var alertText = ""
    @State private var showAlert = false

    private enum GeneratorSheet: Identifiable {
        case sender
        case receiver(ReceiverEntry)
        case preview(WaybillRecord)
        case recognize

        var id: String {
            switch self {
            case .sender: return "sender"
            case .receiver(let r): return "receiver-\(r.id.uuidString)"
            case .preview(let r): return "preview-\(r.id.uuidString)"
            case .recognize: return "recognize"
            }
        }
    }

    var body: some View {
        NavigationView {
            List {
                senderSection
                receiverSection
                exportSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("单号生成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { presentationMode.wrappedValue.dismiss() }
                }
            }
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .sender:
                    SenderEditorView(sender: $store.sender)
                case .receiver(let draft):
                    ReceiverEditorView(receiver: draft) { saved in
                        upsertReceiver(saved)
                    }
                case .preview(let record):
                    WaybillPreviewView(record: record)
                case .recognize:
                    RecognizeSheet { entries in
                        store.receivers.append(contentsOf: entries)
                    }
                }
            }
            .confirmationDialog("导出面单", isPresented: $showExportOptions, titleVisibility: .visible) {
                if let record = exportRecord {
                    Button("导出图片（PNG）") { exportImage(record) }
                    Button("导出 PDF") { exportPDF(record) }
                }
                Button("取消", role: .cancel) { exportRecord = nil }
            }
            .alert(isPresented: $showAlert) {
                Alert(title: Text("提示"), message: Text(alertText), dismissButton: .default(Text("好")))
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: 寄件人

    private var senderSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(store.sender.name.isEmpty ? "未填写寄件人" : store.sender.name)
                        .font(.headline)
                    Spacer()
                    Button {
                        activeSheet = .sender
                    } label: {
                        Text("编辑")
                            .font(.subheadline)
                    }
                }
                if !store.sender.mobile.isEmpty {
                    Text(store.sender.mobile).font(.subheadline).foregroundColor(.secondary)
                }
                if !store.sender.fullAddress.isEmpty {
                    Text(store.sender.fullAddress)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("网点客户号 \(store.sender.senderNo)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 4)
        } header: {
            Text("寄件人（编辑后立即生效）")
        }
    }

    // MARK: 收件人

    private var receiverSection: some View {
        Section {
            if store.receivers.isEmpty {
                Text("还没有收件人，点下面「添加收件人」")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            ForEach(store.receivers) { receiver in
                receiverRow(receiver)
            }
            .onDelete { offsets in
                store.receivers.remove(atOffsets: offsets)
            }
            Button {
                activeSheet = .receiver(ReceiverEntry())
            } label: {
                Label("添加收件人", systemImage: "plus.circle.fill")
            }
            Button {
                activeSheet = .recognize
            } label: {
                Label("批量粘贴识别", systemImage: "doc.on.clipboard")
            }
        } header: {
            Text("收件人（\(store.receivers.count)）")
        }
    }

    private func receiverRow(_ receiver: ReceiverEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(receiver.name.isEmpty ? "未命名" : receiver.name).font(.headline)
                Text(receiver.product.title)
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.blue.opacity(0.12))
                    .foregroundColor(.blue)
                    .cornerRadius(4)
                Spacer()
                Button {
                    activeSheet = .receiver(receiver)
                } label: {
                    Text("编辑").font(.caption)
                }
            }
            if !receiver.mobile.isEmpty {
                Text(receiver.mobile).font(.caption).foregroundColor(.secondary)
            }
            if !receiver.fullAddress.isEmpty {
                Text(receiver.fullAddress)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if receiver.waybillNo.isEmpty {
                Button {
                    takeWaybill(receiver)
                } label: {
                    HStack(spacing: 6) {
                        if loadingId == receiver.id {
                            ProgressView().scaleEffect(0.8)
                        }
                        Text(loadingId == receiver.id ? "取号中…" : "取号")
                            .font(.subheadline)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.blue.opacity(receiver.product.autoTakeEnabled ? 0.12 : 0.06))
                    .foregroundColor(receiver.product.autoTakeEnabled ? .blue : .gray)
                    .cornerRadius(8)
                }
                .buttonStyle(.plain)
                .disabled(loadingId != nil)
                .padding(.top, 2)
            } else {
                HStack(spacing: 10) {
                    Text(receiver.waybillNo)
                        .font(.system(.body, design: .monospaced))
                        .fontWeight(.semibold)
                    Button {
                        UIPasteboard.general.string = receiver.waybillNo
                        alertText = "已复制单号 \(receiver.waybillNo)"
                        showAlert = true
                    } label: {
                        Image(systemName: "doc.on.doc").font(.caption)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button {
                        preview(receiver)
                    } label: {
                        Text("预览").font(.caption)
                    }
                    Button {
                        exportRecord = makeRecord(receiver)
                        showExportOptions = true
                    } label: {
                        Text("导出").font(.caption)
                    }
                }
                .padding(.top, 2)
                if !receiver.routeCode.isEmpty || !receiver.markDest.isEmpty {
                    Text("大头笔 \(receiver.routeCode)  \(receiver.markDest)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: 导出

    private var exportSection: some View {
        Section {
            Button {
                exportCSV()
            } label: {
                Label("导出全部单号与收发件人（CSV）", systemImage: "square.and.arrow.up")
            }
            .disabled(store.receivers.allSatisfy { $0.waybillNo.isEmpty })
        } header: {
            Text("导出")
        } footer: {
            Text("导出的 CSV 含单号、产品、收件人、寄件人与大头笔，可用 Excel 直接打开。")
        }
    }

    // MARK: 逻辑

    private func upsertReceiver(_ receiver: ReceiverEntry) {
        if let idx = store.receivers.firstIndex(where: { $0.id == receiver.id }) {
            store.receivers[idx] = receiver
        } else {
            store.receivers.append(receiver)
        }
    }

    private func takeWaybill(_ receiver: ReceiverEntry) {
        guard receiver.product.autoTakeEnabled else {
            alertText = "电商标快（8 开头）走邮政新接口，参数是加密的，这一版还不能自动取号。可以先选快递包裹或标准快递。"
            showAlert = true
            return
        }
        loadingId = receiver.id
        Task {
            do {
                let result = try await PostalWaybillService.take(
                    product: receiver.product, sender: store.sender, receiver: receiver)
                DispatchQueue.main.async {
                    var updated = receiver
                    updated.waybillNo = result.waybillNo
                    updated.routeCode = result.routeCode
                    updated.markDest = result.markDestinationCode
                    if let idx = store.receivers.firstIndex(where: { $0.id == receiver.id }) {
                        store.receivers[idx] = updated
                    }
                    let record = WaybillRecord(
                        product: receiver.product,
                        waybillNo: result.waybillNo,
                        routeCode: result.routeCode,
                        markDest: result.markDestinationCode,
                        receiver: updated,
                        sender: store.sender)
                    store.addRecord(record)
                    loadingId = nil
                    activeSheet = .preview(record)
                }
            } catch {
                DispatchQueue.main.async {
                    loadingId = nil
                    alertText = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }

    private func makeRecord(_ receiver: ReceiverEntry) -> WaybillRecord {
        WaybillRecord(
            product: receiver.product,
            waybillNo: receiver.waybillNo,
            routeCode: receiver.routeCode,
            markDest: receiver.markDest,
            receiver: receiver,
            sender: store.sender)
    }

    private func preview(_ receiver: ReceiverEntry) {
        guard !receiver.waybillNo.isEmpty else { return }
        activeSheet = .preview(makeRecord(receiver))
    }

    private func exportPDF(_ record: WaybillRecord) {
        guard let data = WaybillRenderer.renderPDF(record) else {
            alertText = "面单模板渲染失败"
            showAlert = true
            return
        }
        let name = "面单_\(record.product.title)_\(record.waybillNo).pdf"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url)
            presentSystemShare([url])
        } catch {
            alertText = "PDF 保存失败：\(error.localizedDescription)"
            showAlert = true
        }
    }

    private func exportImage(_ record: WaybillRecord) {
        guard let image = WaybillRenderer.renderImage(record),
              let data = image.pngData() else {
            alertText = "面单图片渲染失败"
            showAlert = true
            return
        }
        let name = "面单_\(record.product.title)_\(record.waybillNo).png"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url)
            presentSystemShare([url])
        } catch {
            alertText = "图片保存失败：\(error.localizedDescription)"
            showAlert = true
        }
    }

    private func exportCSV() {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [String] = []
        lines.append("单号,面单类型,收件人,收件手机,虚拟号尾数,收件省,收件市,收件区,收件地址,商品,寄件人,寄件手机,寄件地址,大头笔,目的地,取号时间")
        for r in store.receivers where !r.waybillNo.isEmpty {
            let fields: [String] = [
                r.waybillNo, r.product.title, r.name, r.mobile, r.phoneExt ?? "", r.prov, r.city, r.county,
                r.address, r.skuName, store.sender.name, store.sender.mobile,
                store.sender.fullAddress, r.routeCode, r.markDest, df.string(from: Date())
            ]
            let escaped = fields.map { f -> String in
                let v = f.replacingOccurrences(of: "\"", with: "\"\"")
                return "\"\(v)\""
            }
            lines.append(escaped.joined(separator: ","))
        }
        let csv = lines.joined(separator: "\r\n")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("单号导出_\(Int(Date().timeIntervalSince1970)).csv")
        do {
            try csv.data(using: .utf8)?.write(to: url)
            presentSystemShare([url])
        } catch {
            alertText = "CSV 保存失败：\(error.localizedDescription)"
            showAlert = true
        }
    }
}

// MARK: - 寄件人编辑

struct SenderEditorView: View {
    @Binding var sender: SenderProfile
    @Environment(\.presentationMode) private var presentationMode
    @State private var draft: SenderProfile
    @State private var showSettings = false

    init(sender: Binding<SenderProfile>) {
        _sender = sender
        _draft = State(initialValue: sender.wrappedValue)
    }

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("基本信息")) {
                    TextField("姓名", text: $draft.name)
                    TextField("手机号", text: $draft.mobile).keyboardType(.numberPad)
                }
                Section {
                    AreaPickerRow(prov: $draft.prov, city: $draft.city, county: $draft.county)
                    TextField("详细地址", text: $draft.address)
                }
            }
            .navigationTitle("寄件人")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 16) {
                        Button("设置") {
                            showSettings = true
                        }
                        Button("完成") {
                            if sender != draft { sender = draft }
                            presentationMode.wrappedValue.dismiss()
                        }
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                PostalSettingsView(sender: $draft)
            }
            .onDisappear {
                // 下滑关闭或返回时也写回，保证「编辑后即生效」
                if sender != draft { sender = draft }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 收件人编辑

struct ReceiverEditorView: View {
    @State private var draft: ReceiverEntry
    @State private var showRecognize = false
    var onSave: (ReceiverEntry) -> Void
    @Environment(\.presentationMode) private var presentationMode

    init(receiver: ReceiverEntry, onSave: @escaping (ReceiverEntry) -> Void) {
        _draft = State(initialValue: receiver)
        self.onSave = onSave
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Button {
                        showRecognize = true
                    } label: {
                        Label("粘贴识别", systemImage: "doc.on.clipboard")
                    }
                } footer: {
                    Text("粘贴「姓名[尾数] / 手机号 / 省市区地址」，自动拆分填入。")
                }
                Section(header: Text("面单类型")) {
                    Picker("类型", selection: $draft.product) {
                        ForEach(WaybillProduct.allCases) { p in
                            Text(p.detail).tag(p)
                        }
                    }
                }
                Section(header: Text("收件人")) {
                    TextField("姓名", text: $draft.name)
                    TextField("手机号", text: $draft.mobile).keyboardType(.numberPad)
                    TextField("虚拟号尾数（可空）", text: Binding(
                        get: { draft.phoneExt ?? "" },
                        set: { draft.phoneExt = $0.isEmpty ? nil : $0 }
                    )).keyboardType(.numberPad)
                }
                Section {
                    AreaPickerRow(prov: $draft.prov, city: $draft.city, county: $draft.county)
                    TextField("详细地址", text: $draft.address)
                }
                Section(header: Text("内件")) {
                    TextField("商品名称 / 规格", text: $draft.skuName)
                }
            }
            .sheet(isPresented: $showRecognize) {
                RecognizeSheet { entries in
                    if let first = entries.first {
                        apply(first)
                    }
                }
            }
            .navigationTitle("收件人")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        onSave(draft)
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func apply(_ entry: ReceiverEntry) {
        draft.name = entry.name
        draft.mobile = entry.mobile
        draft.phoneExt = entry.phoneExt
        draft.prov = entry.prov
        draft.city = entry.city
        draft.county = entry.county
        draft.address = entry.address
    }
}

// MARK: - 面单预览（PDF + 图片）

struct WaybillPreviewView: View {
    let record: WaybillRecord
    @Environment(\.presentationMode) private var presentationMode
    @State private var pdfData: Data?

    var body: some View {
        NavigationView {
            Group {
                if let data = pdfData {
                    PDFKitView(data: data)
                } else {
                    Text("面单渲染失败").foregroundColor(.secondary)
                }
            }
            .navigationTitle("面单预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        share()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(pdfData == nil)
                }
            }
            .onAppear {
                pdfData = WaybillRenderer.renderPDF(record)
            }
        }
        .navigationViewStyle(.stack)
    }

    private func share() {
        guard let data = pdfData else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("面单_\(record.product.title)_\(record.waybillNo).pdf")
        try? data.write(to: url)
        presentSystemShare([url])
    }
}

// MARK: - 邮政接口设置（默认隐藏，可编辑、可还原）

struct PostalSettingsView: View {
    @Binding var sender: SenderProfile
    @Environment(\.presentationMode) private var presentationMode
    @State private var isEditing = false
    @State private var showRestore = false

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("邮政取号接口"),
                        footer: Text("默认只读；点右上角「编辑」才能修改。换网点时改这里。")) {
                    fieldRow("网点客户号", value: $sender.senderNo, keyboard: .numberPad)
                    fieldRow("密钥", value: $sender.key)
                    fieldRow("接口地址", value: $sender.endpoint)
                }
                Section {
                    Button(role: .destructive) {
                        showRestore = true
                    } label: {
                        Text("还原默认参数")
                    }
                } footer: {
                    Text("还原成内置的正式网点参数，包括网点客户号、密钥和接口地址。")
                }
            }
            .navigationTitle("邮政接口设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("返回") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(isEditing ? "完成" : "编辑") {
                        isEditing.toggle()
                    }
                }
            }
            .alert(isPresented: $showRestore) {
                Alert(title: Text("还原默认参数"),
                      message: Text("网点客户号、密钥、接口地址都会恢复成内置默认值。"),
                      primaryButton: .destructive(Text("还原")) {
                          sender.senderNo = SenderProfile.defaultSenderNo
                          sender.key = SenderProfile.defaultKey
                          sender.endpoint = SenderProfile.defaultEndpoint
                          isEditing = false
                      },
                      secondaryButton: .cancel(Text("取消")))
            }
        }
        .navigationViewStyle(.stack)
    }

    @ViewBuilder
    private func fieldRow(_ title: String, value: Binding<String>, keyboard: UIKeyboardType = .default) -> some View {
        if isEditing {
            TextField(title, text: value).keyboardType(keyboard)
        } else {
            HStack {
                Text(title).foregroundColor(.secondary)
                Spacer()
                Text(value.wrappedValue.isEmpty ? "未设置" : value.wrappedValue)
                    .multilineTextAlignment(.trailing)
                    .foregroundColor(.primary)
                    .font(.caption)
            }
        }
    }
}

// MARK: - 粘贴识别（单条填表 / 批量添加共用）

struct RecognizeSheet: View {
    var onRecognized: ([ReceiverEntry]) -> Void
    @Environment(\.presentationMode) private var presentationMode
    @State private var text = ""
    @State private var results: [ReceiverEntry] = []
    @State private var recognized = false

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("粘贴内容"),
                        footer: Text("支持多段：空行分隔，或每段以「姓名[尾数]」开头。")) {
                    TextEditor(text: $text)
                        .frame(minHeight: 180)
                }
                if !results.isEmpty {
                    Section(header: Text("识别结果（\(results.count) 条）")) {
                        ForEach(results) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.name.isEmpty ? "未识别到姓名" : entry.name)
                                    .font(.headline)
                                Text(entry.displayMobile.isEmpty ? "未识别到手机号" : entry.displayMobile)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Text([entry.prov, entry.city, entry.county, entry.address]
                                        .filter { !$0.isEmpty }
                                        .joined(separator: " "))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .navigationTitle("粘贴识别")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if recognized {
                        Button("全部添加") {
                            onRecognized(results)
                            presentationMode.wrappedValue.dismiss()
                        }
                        .disabled(results.isEmpty)
                    } else {
                        Button("识别") {
                            results = WaybillRecognizer.parseBlocks(text)
                            recognized = true
                        }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct PDFKitView: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePage
        view.displayDirection = .vertical
        view.backgroundColor = UIColor.secondarySystemBackground
        view.document = PDFDocument(data: data)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document == nil {
            uiView.document = PDFDocument(data: data)
        }
    }
}
