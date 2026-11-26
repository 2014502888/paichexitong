import SwiftUI
import UIKit
import PDFKit

// MARK: - 单号生成（对应主页「条码生成」里的「生成」入口）

struct WaybillGeneratorView: View {
    @ObservedObject private var store = WaybillStore.shared
    @Environment(\.presentationMode) private var presentationMode

    @State private var activeSheet: GeneratorSheet?
    @State private var loadingId: UUID?
    @State private var alertText = ""
    @State private var showAlert = false

    private enum GeneratorSheet: Identifiable {
        case sender
        case receiver(ReceiverEntry)
        case preview(WaybillRecord)
        case share([Any])

        var id: String {
            switch self {
            case .sender: return "sender"
            case .receiver(let r): return "receiver-\(r.id.uuidString)"
            case .preview(let r): return "preview-\(r.id.uuidString)"
            case .share: return "share"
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
                case .share(let items):
                    ShareSheet(items: items)
                }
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
                        sharePDF(receiver)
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

    private func preview(_ receiver: ReceiverEntry) {
        guard !receiver.waybillNo.isEmpty else { return }
        let record = WaybillRecord(
            product: receiver.product,
            waybillNo: receiver.waybillNo,
            routeCode: receiver.routeCode,
            markDest: receiver.markDest,
            receiver: receiver,
            sender: store.sender)
        activeSheet = .preview(record)
    }

    private func sharePDF(_ receiver: ReceiverEntry) {
        guard !receiver.waybillNo.isEmpty else { return }
        let record = WaybillRecord(
            product: receiver.product,
            waybillNo: receiver.waybillNo,
            routeCode: receiver.routeCode,
            markDest: receiver.markDest,
            receiver: receiver,
            sender: store.sender)
        guard let data = WaybillRenderer.renderPDF(record) else {
            alertText = "面单模板渲染失败"
            showAlert = true
            return
        }
        let name = "面单_\(receiver.product.title)_\(receiver.waybillNo).pdf"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: url)
            activeSheet = .share([url])
        } catch {
            alertText = "PDF 保存失败：\(error.localizedDescription)"
            showAlert = true
        }
    }

    private func exportCSV() {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [String] = []
        lines.append("单号,面单类型,收件人,收件手机,收件省,收件市,收件区,收件地址,商品,寄件人,寄件手机,寄件地址,大头笔,目的地,取号时间")
        for r in store.receivers where !r.waybillNo.isEmpty {
            let fields: [String] = [
                r.waybillNo, r.product.title, r.name, r.mobile, r.prov, r.city, r.county,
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
            activeSheet = .share([url])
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

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("基本信息")) {
                    TextField("姓名", text: $sender.name)
                    TextField("手机号", text: $sender.mobile).keyboardType(.numberPad)
                }
                Section(header: Text("地址")) {
                    TextField("省", text: $sender.prov)
                    TextField("市", text: $sender.city)
                    TextField("区/县", text: $sender.county)
                    TextField("详细地址", text: $sender.address)
                }
                Section(header: Text("邮政接口"), footer: Text("网点客户号与密钥一般不用改；换网点时改这里。")) {
                    TextField("网点客户号", text: $sender.senderNo).keyboardType(.numberPad)
                    TextField("密钥", text: $sender.key)
                    TextField("接口地址", text: $sender.endpoint)
                        .font(.caption)
                }
            }
            .navigationTitle("寄件人")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 收件人编辑

struct ReceiverEditorView: View {
    @State var receiver: ReceiverEntry
    var onSave: (ReceiverEntry) -> Void
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("面单类型")) {
                    Picker("类型", selection: $receiver.product) {
                        ForEach(WaybillProduct.allCases) { p in
                            Text(p.detail).tag(p)
                        }
                    }
                }
                Section(header: Text("收件人")) {
                    TextField("姓名", text: $receiver.name)
                    TextField("手机号", text: $receiver.mobile).keyboardType(.numberPad)
                }
                Section(header: Text("地址")) {
                    TextField("省", text: $receiver.prov)
                    TextField("市", text: $receiver.city)
                    TextField("区/县", text: $receiver.county)
                    TextField("详细地址", text: $receiver.address)
                }
                Section(header: Text("内件")) {
                    TextField("商品名称 / 规格", text: $receiver.skuName)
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
                        onSave(receiver)
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - 面单预览（PDF + 图片）

struct WaybillPreviewView: View {
    let record: WaybillRecord
    @Environment(\.presentationMode) private var presentationMode
    @State private var shareItems: [Any] = []
    @State private var showShare = false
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
            .sheet(isPresented: $showShare) {
                ShareSheet(items: shareItems)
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
        shareItems = [url]
        showShare = true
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
