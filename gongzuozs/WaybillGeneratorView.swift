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
    /// 复制成功提示：浮层 1.5 秒自动消失，不再弹「好」按钮
    @State private var toastText: String?
    @State private var toastToken = 0

    // 待生成勾选
    @State private var pendingSelecting = false
    @State private var selectedPending: Set<UUID> = []

    // 已生成勾选
    @State private var generatedSelecting = false
    @State private var selectedGenerated: Set<UUID> = []

    // 批量生成进度
    @State private var batchRunning = false
    @State private var batchTotal = 0
    @State private var batchDone = 0

    // 批量打印进度；电脑端打印助手地址（IP:端口）
    @AppStorage("waybill.printerHost") private var printerHost = "192.168.4.101:8787"
    @State private var printing = false
    @State private var printTotal = 0
    @State private var printDone = 0
    @State private var printQueue: [ReceiverEntry] = []
    @State private var printFailed = 0

    // 已生成区默认只显示 3 条
    @State private var showAllGenerated = false
    // 待生成区默认只显示 3 条
    @State private var showAllPending = false
    // 删除二次确认（滑动删除、批量删除都走这里）
    @State private var deleteRequest: DeleteRequest?

    private enum DeleteScope {
        case pending
        case generated
    }

    private struct DeleteRequest {
        let scope: DeleteScope
        let ids: [UUID]
    }

    private enum GeneratorSheet: Identifiable {
        case receiver(ReceiverEntry)
        case preview([WaybillRecord], Int)
        case recognize
        case settings

        var id: String {
            switch self {
            case .receiver(let r):
                return "receiver-\(r.id.uuidString)"
            case .preview(let records, let index):
                return "preview-\(records.map { $0.waybillNo }.joined(separator: "-"))-\(index)"
            case .recognize:
                return "recognize"
            case .settings:
                return "settings"
            }
        }
    }

    /// 最新添加的排前面，默认只露 3 条时能直接看到刚加的那条
    private var pendingReceivers: [ReceiverEntry] {
        Array(store.receivers.filter { $0.waybillNo.isEmpty }.reversed())
    }

    /// 是否可以生成：只看信息是否齐全（三种产品现在都能取号）
    private func canBatchTake(_ receiver: ReceiverEntry) -> Bool {
        receiver.isReadyToTake && receiver.product.autoTakeEnabled
    }

    /// 勾选里的每一条都能生成时，底部「生成选中」才可点；
    /// 只要混进一条信息不全的，生成就置灰（但删除照样能用）
    private var selectedPendingAllTakeable: Bool {
        let targets = pendingReceivers.filter { selectedPending.contains($0.id) }
        return !targets.isEmpty && targets.allSatisfy { canBatchTake($0) }
    }

    /// 最新的排前面
    private var generatedReceivers: [ReceiverEntry] {
        Array(store.receivers.filter { !$0.waybillNo.isEmpty }.reversed())
    }

    private var visibleGenerated: [ReceiverEntry] {
        if generatedSelecting || showAllGenerated { return generatedReceivers }
        return Array(generatedReceivers.prefix(3))
    }

    /// 待生成默认只显示 3 条，批量生成/勾选时全展开
    private var visiblePending: [ReceiverEntry] {
        if pendingSelecting || showAllPending { return pendingReceivers }
        return Array(pendingReceivers.prefix(3))
    }

    var body: some View {
        NavigationView {
            List {
                addSection
                pendingSection
                generatedSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("单号生成")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 16) {
                        Button {
                            exportXLSX()
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .disabled(generatedReceivers.isEmpty)
                        Button("设置") { activeSheet = .settings }
                    }
                }
            }
            .sheet(item: $activeSheet, onDismiss: {
                // 子页关闭时都会写回数据触发列表重算，容易跟关窗抢时序导致 activeSheet 没归零，
                // 这里兜底清一次，避免之后点折叠/展开时把上一次的窗口又弹出来
                activeSheet = nil
            }) { sheet in
                switch sheet {
                case .receiver(let draft):
                    ReceiverEditorView(receiver: draft) { saved in
                        upsertReceiver(saved)
                        backfillRouteCode(for: saved)
                    }
                case .preview(let records, let index):
                    WaybillPreviewView(records: records, startIndex: index)
                case .recognize:
                    RecognizeSheet { entries in
                        store.receivers.append(contentsOf: entries)
                    }
                case .settings:
                    WaybillSettingsView(sender: $store.sender)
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
            .overlay(alignment: .bottom) { toastView }
            .safeAreaInset(edge: .bottom) {
                bottomBar
            }
        }
        .overlay { deleteConfirmOverlay }
        .navigationViewStyle(.stack)
    }

    // MARK: 添加收件人

    private var addSection: some View {
        Section {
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
        }
    }

    // MARK: 待生成

    private var pendingSection: some View {
        Section {
            if pendingReceivers.isEmpty {
                Text("没有待生成的收件人")
                    .font(.subheadline)
                    .foregroundColor(.primary)
            }
            ForEach(visiblePending) { receiver in
                pendingRow(receiver)
            }
        } header: {
            HStack(spacing: 10) {
                Text("待生成（\(pendingReceivers.count)个）")
                    .font(.headline)
                    .foregroundColor(.primary)
                    .textCase(nil)
                Spacer()
                if pendingSelecting {
                    Button("全选") {
                        selectedPending = Set(pendingReceivers.map { $0.id })
                    }
                    .font(.caption)
                    .disabled(batchRunning)
                    Button("取消") {
                        pendingSelecting = false
                        selectedPending = []
                    }
                    .font(.caption)
                    .disabled(batchRunning)
                } else {
                    if pendingReceivers.count > 3 {
                        Button(showAllPending ? "折叠" : "展开") {
                            showAllPending.toggle()
                        }
                        .font(.caption)
                    }
                    Button("批量") {
                        pendingSelecting = true
                        selectedPending = []
                    }
                    .font(.caption)
                    // 入口只看有没有数据，不按「能不能生成」拦，否则信息不全时够不着批量删除
                    .disabled(pendingReceivers.isEmpty || generatedSelecting)
                }
            }
        }
    }

    private func pendingRow(_ receiver: ReceiverEntry) -> some View {
        Group {
            if pendingSelecting {
                pendingContent(receiver)
                    .contentShape(Rectangle())
                    .onTapGesture { togglePending(receiver) }
            } else {
                pendingContent(receiver)
            }
        }
        .listRowBackground(Color(UIColor.secondarySystemGroupedBackground))
        // 滑动删除自己接，不用 onDelete：onDelete 的语义是「数据已经删掉了」，
        // 这里还要二次确认，数据没动会让行滑出去又弹回来
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !pendingSelecting && !batchRunning {
                Button(role: .destructive) {
                    askDelete(.pending, [receiver.id])
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }

    private func pendingContent(_ receiver: ReceiverEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if pendingSelecting {
                    // 所有行都能勾（批量删除要能选到全部），信息不全的勾选框画灰，
                    // 提示「这条勾上也生成不了」
                    Image(systemName: selectedPending.contains(receiver.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(canBatchTake(receiver) ? .blue : Color.secondary)
                }
                Text(receiver.name.isEmpty ? "未命名" : receiver.name)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if !pendingSelecting {
                    // 面单类型 + 生成 + 编辑，同一排同样大小，生成在编辑左边
                    productTag(receiver.product)
                    generateButton(receiver)
                    editButton(receiver)
                }
            }
            if !receiver.mobile.isEmpty {
                Text(receiver.mobile).font(.caption).fontWeight(.semibold).foregroundColor(.primary)
            }
            if !receiver.fullAddress.isEmpty {
                Text(receiver.fullAddress)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    /// 面单类型标识，与按钮同尺寸
    private func productTag(_ product: WaybillProduct) -> some View {
        Text(product.title)
            .font(.footnote)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.blue.opacity(0.12))
            .foregroundColor(.blue)
            .cornerRadius(6)
    }

    /// 生成：信息不全（姓名/手机/省市区/详细地址）时灰色且点不动
    private func generateButton(_ receiver: ReceiverEntry) -> some View {
        let ready = canBatchTake(receiver)
        let busy = loadingId == receiver.id
        let tint: Color = ready ? .blue : .gray
        return Button {
            takeWaybill(receiver)
        } label: {
            HStack(spacing: 4) {
                if busy {
                    ProgressView().scaleEffect(0.55)
                }
                Text(busy ? "生成中…" : "生成")
                    .font(.footnote)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(tint.opacity(0.12))
            .foregroundColor(tint)
            .cornerRadius(6)
        }
        .buttonStyle(.plain)
        .disabled(!ready || busy || loadingId != nil || batchRunning)
    }

    private func editButton(_ receiver: ReceiverEntry) -> some View {
        Button {
            activeSheet = .receiver(receiver)
        } label: {
            Text("编辑")
                .font(.footnote)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.blue.opacity(0.12))
                .foregroundColor(.blue)
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }

    private func togglePending(_ receiver: ReceiverEntry) {
        guard pendingSelecting, !batchRunning else { return }
        if selectedPending.contains(receiver.id) {
            selectedPending.remove(receiver.id)
        } else {
            selectedPending.insert(receiver.id)
        }
    }

    // MARK: 已生成

    private var generatedSection: some View {
        Section {
            if generatedReceivers.isEmpty {
                Text("还没有生成过单号")
                    .font(.subheadline)
                    .foregroundColor(.primary)
            }
            ForEach(visibleGenerated) { receiver in
                generatedRow(receiver)
            }
        } header: {
            HStack(spacing: 10) {
                Text("已生成（\(generatedReceivers.count)个）")
                    .font(.headline)
                    .foregroundColor(.primary)
                    .textCase(nil)
                Spacer()
                if generatedSelecting {
                    Button("全选") {
                        selectedGenerated = Set(generatedReceivers.map { $0.id })
                    }
                    .font(.caption)
                    Button("取消") {
                        generatedSelecting = false
                        selectedGenerated = []
                        showAllGenerated = false
                    }
                    .font(.caption)
                } else {
                    if generatedReceivers.count > 3 {
                        Button(showAllGenerated ? "折叠" : "展开") {
                            showAllGenerated.toggle()
                        }
                        .font(.caption)
                    }
                    Button("批量") {
                        generatedSelecting = true
                        selectedGenerated = []
                        showAllGenerated = true
                    }
                    .font(.caption)
                    .disabled(generatedReceivers.isEmpty || pendingSelecting)
                }
            }
        }
    }

    private func generatedRow(_ receiver: ReceiverEntry) -> some View {
        Group {
            if generatedSelecting {
                generatedContent(receiver)
                    .contentShape(Rectangle())
                    .onTapGesture { toggleGenerated(receiver) }
            } else {
                generatedContent(receiver)
            }
        }
        .listRowBackground(Color(UIColor.secondarySystemGroupedBackground))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !generatedSelecting {
                Button(role: .destructive) {
                    askDelete(.generated, [receiver.id])
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }

    private func generatedContent(_ receiver: ReceiverEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if generatedSelecting {
                    Image(systemName: selectedGenerated.contains(receiver.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(.blue)
                }
                Text(receiver.name.isEmpty ? "未命名" : receiver.name)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if !generatedSelecting {
                    // 面单类型 + 预览 + 导出，同一排，类型在预览左边
                    productTag(receiver.product)
                    Button {
                        openPreview(receiver)
                    } label: {
                        Text("预览")
                            .font(.footnote)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.blue.opacity(0.12))
                            .foregroundColor(.blue)
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    Button {
                        exportRecord = makeRecord(receiver)
                        showExportOptions = true
                    } label: {
                        Text("导出")
                            .font(.footnote)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.blue.opacity(0.12))
                            .foregroundColor(.blue)
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }
            if !receiver.mobile.isEmpty {
                Text(receiver.mobile).font(.caption).fontWeight(.semibold).foregroundColor(.primary)
            }
            if !receiver.fullAddress.isEmpty {
                Text(receiver.fullAddress)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Text(receiver.waybillNo)
                    .font(.system(.body, design: .monospaced))
                    .fontWeight(.semibold)
                Button {
                    UIPasteboard.general.string = receiver.waybillNo
                    showToast("已复制单号 \(receiver.waybillNo)")
                } label: {
                    Image(systemName: "doc.on.doc").font(.caption)
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.top, 2)
            Text("生成时间 \(Self.timeText(receiver.createdAt))")
                .font(.caption2)
                .foregroundColor(.primary)
        }
        .padding(.vertical, 4)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static func timeText(_ date: Date?) -> String {
        guard let date = date else { return "—" }
        return timeFormatter.string(from: date)
    }

    private func toggleGenerated(_ receiver: ReceiverEntry) {
        guard generatedSelecting else { return }
        if selectedGenerated.contains(receiver.id) {
            selectedGenerated.remove(receiver.id)
        } else {
            selectedGenerated.insert(receiver.id)
        }
    }

    // MARK: 底部操作条

    @ViewBuilder
    private var bottomBar: some View {
        if pendingSelecting || generatedSelecting {
            VStack(spacing: 8) {
                if pendingSelecting {
                    pendingBar
                }
                if generatedSelecting {
                    generatedBar
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    private var generateEnabled: Bool {
        selectedPendingAllTakeable && !batchRunning
    }

    private var pendingBar: some View {
        HStack(spacing: 8) {
            barButton(title: batchRunning ? "正在生成 \(batchDone)/\(batchTotal)" : "生成选中（\(selectedPending.count)）",
                      enabled: generateEnabled) {
                batchGenerate()
            }
            Spacer(minLength: 8)
            barButton(title: "删除选中（\(selectedPending.count)）",
                      enabled: !selectedPending.isEmpty && !batchRunning,
                      danger: true) {
                askDelete(.pending, Array(selectedPending))
            }
        }
    }

    private var generatedBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                bottomAction("复制单号（\(selectedGenerated.count)）",
                             enabled: !selectedGenerated.isEmpty) {
                    copySelectedWaybills()
                }
                bottomAction("导出图片（\(selectedGenerated.count)）",
                             enabled: !selectedGenerated.isEmpty) {
                    exportSelectedImages()
                }
                bottomAction("导出 PDF（\(selectedGenerated.count)）",
                             enabled: !selectedGenerated.isEmpty) {
                    exportSelectedPDF()
                }
                bottomAction("删除选中（\(selectedGenerated.count)）",
                             enabled: !selectedGenerated.isEmpty, danger: true) {
                    askDelete(.generated, Array(selectedGenerated))
                }
            }
            // 打印：绿底白字，选一条打一条，选多条连打
            Button {
                printSelected()
            } label: {
                Text(printing ? "正在打印 \(printDone)/\(printTotal)" : "打印选中（\(selectedGenerated.count)）")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
            }
            .buttonStyle(.plain)
            .background(printEnabled ? Color(red: 0.10, green: 0.62, blue: 0.30) : Color(UIColor.tertiarySystemFill))
            .foregroundColor(printEnabled ? .white : .secondary)
            .cornerRadius(8)
            .disabled(!printEnabled)
        }
    }

    private var printEnabled: Bool {
        !selectedGenerated.isEmpty && !printing && !batchRunning
    }

    // MARK: 打印

    /// 逐条渲染成 PNG，POST 给电脑端的打印助手；一条一条来，打一张取一张
    private func printSelected() {
        guard printEnabled else { return }
        let targets = generatedReceivers.filter { selectedGenerated.contains($0.id) }
        guard !targets.isEmpty else { return }
        printQueue = targets
        printTotal = targets.count
        printDone = 0
        printFailed = 0
        printing = true
        printNext()
    }

    private func printNext() {
        guard !printQueue.isEmpty else {
            printing = false
            let total = printTotal
            let failed = printFailed
            if failed > 0 {
                showToast("打印完成 \(total - failed)/\(total)，\(failed) 张没发出去")
            } else {
                showToast("已发送 \(total) 张到打印机")
            }
            return
        }

        let receiver = printQueue.removeFirst()
        let record = makeRecord(receiver)

        // 把「第几张 / 共几张」一起发给电脑端，助手按真实批次结算，
        // 不再靠时间间隔猜；中途卡纸也不会把一批劈成两批。
        // 再带上单号和省份：够日志认出是哪一单，几十字节，对速度没有可感影响
        let host = printerHost.trimmingCharacters(in: .whitespaces)
        let idx = printDone + 1
        let enc = CharacterSet.urlQueryAllowed
        let noArg = record.waybillNo.addingPercentEncoding(withAllowedCharacters: enc) ?? ""
        let provArg = record.receiver.prov.addingPercentEncoding(withAllowedCharacters: enc) ?? ""
        guard let image = WaybillRenderer.renderImage(record, index: idx, total: printTotal, renderDpi: 203),
              let png = image.pngData(),
              let url = URL(string: "http://\(host)/print?i=\(idx)&n=\(printTotal)&no=\(noArg)&prov=\(provArg)") else {
            printDone += 1
            printFailed += 1
            printNext()
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("image/png", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 25
        request.httpBody = png

        URLSession.shared.dataTask(with: request) { _, response, error in
            DispatchQueue.main.async {
                printDone += 1
                if error != nil || (response as? HTTPURLResponse)?.statusCode != 200 {
                    printFailed += 1
                }
                printNext()
            }
        }.resume()
    }

    /// 底部条按钮：危险操作用红底
    private func barButton(title: String, enabled: Bool, danger: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .background(enabled ? (danger ? Color.red : Color.blue) : Color(UIColor.tertiarySystemFill))
        .foregroundColor(enabled ? .white : .secondary)
        .cornerRadius(8)
        .disabled(!enabled)
    }

    private func bottomAction(_ title: String, enabled: Bool, danger: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
        }
        .buttonStyle(.plain)
        .background(enabled ? (danger ? Color.red : Color.blue) : Color(UIColor.tertiarySystemFill))
        .foregroundColor(enabled ? .white : .secondary)
        .cornerRadius(8)
        .disabled(!enabled)
    }

    // MARK: 删除

    /// 二次确认浮层：不用系统 alert，避免和提示 alert / 导出确认框抢同一个 present
    @ViewBuilder
    private var deleteConfirmOverlay: some View {
        if let req = deleteRequest {
            ZStack {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { cancelDelete() }
                VStack(spacing: 14) {
                    Text("确认删除")
                        .font(.headline)
                        .foregroundColor(.primary)
                    Text(req.scope == .pending
                         ? "要删除 \(req.ids.count) 个待生成收件人吗？删除后无法恢复。"
                         : "要删除 \(req.ids.count) 条已生成记录吗？单号也会一起删掉，无法恢复。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button {
                            cancelDelete()
                        } label: {
                            Text("取消")
                                .font(.subheadline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color(UIColor.tertiarySystemFill))
                                .foregroundColor(.primary)
                                .cornerRadius(8)
                        }
                        .buttonStyle(.plain)
                        Button {
                            performDelete(req)
                        } label: {
                            Text("删除")
                                .font(.subheadline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color.red)
                                .foregroundColor(.white)
                                .cornerRadius(8)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(18)
                .frame(maxWidth: 300)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(UIColor.secondarySystemGroupedBackground))
                )
                .shadow(color: Color.black.opacity(0.18), radius: 18, y: 6)
            }
            .transition(.opacity)
        }
    }

    private func askDelete(_ scope: DeleteScope, _ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.16)) {
            deleteRequest = DeleteRequest(scope: scope, ids: ids)
        }
    }

    private func cancelDelete() {
        withAnimation(.easeOut(duration: 0.14)) {
            deleteRequest = nil
        }
    }

    private func performDelete(_ req: DeleteRequest) {
        let ids = req.ids
        store.receivers.removeAll { ids.contains($0.id) }
        switch req.scope {
        case .pending:
            selectedPending.subtract(ids)
            pendingSelecting = false
            // 删到只剩 3 条以内就收回折叠态，保持「默认只露 3 条」
            if pendingReceivers.count <= 3 { showAllPending = false }
        case .generated:
            selectedGenerated.subtract(ids)
            generatedSelecting = false
            if generatedReceivers.count <= 3 { showAllGenerated = false }
        }
        withAnimation(.easeOut(duration: 0.14)) {
            deleteRequest = nil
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

    /// 手填单号保存后，拿单号 + 收件地址补查一次分拣码（010003）
    /// 地址不全就先不查，等补完信息再保存会再触发；查不到就留空，不影响保存
    private func backfillRouteCode(for entry: ReceiverEntry) {
        let no = entry.waybillNo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !no.isEmpty, entry.routeCode.isEmpty, entry.isReadyToTake else { return }
        Task { @MainActor in
            do {
                let result = try await AmpWaybillService.queryRouteCode(
                    waybillNo: no, receiver: entry, sender: store.sender)
                guard !result.routeCode.isEmpty else { return }
                if let idx = store.receivers.firstIndex(where: { $0.id == entry.id }) {
                    store.receivers[idx].routeCode = result.routeCode
                    store.receivers[idx].markDest = result.datoubi
                }
            } catch {
                // 单号不属于本网点、地址匹配不上、网络异常等，都保持空白
            }
        }
    }

    private func takeWaybill(_ receiver: ReceiverEntry) {
        guard receiver.product.autoTakeEnabled else {
            alertText = "该产品暂不支持自动取号"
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
                    updated.createdAt = Date()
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
                    loadingId = nil
                    activeSheet = .preview([record], 0)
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

    /// 批量只跑勾选且信息完整的，勾选态里信息不全的根本选不进来，这里再兜一层
    private func batchGenerate() {
        let targets = pendingReceivers.filter { selectedPending.contains($0.id) && canBatchTake($0) }
        guard !targets.isEmpty, !batchRunning else { return }
        batchTotal = targets.count
        batchDone = 0
        batchRunning = true
        store.saveSuspended = true

        Task { @MainActor in
            var failures: [String] = []
            for (index, receiver) in targets.enumerated() {
                do {
                    let result = try await PostalWaybillService.take(
                        product: receiver.product, sender: store.sender, receiver: receiver)
                    var updated = receiver
                    updated.waybillNo = result.waybillNo
                    updated.routeCode = result.routeCode
                    updated.markDest = result.markDestinationCode
                    updated.createdAt = Date()
                    if let idx = store.receivers.firstIndex(where: { $0.id == receiver.id }) {
                        store.receivers[idx] = updated
                    }
                } catch {
                    failures.append("\(receiver.name.isEmpty ? receiver.mobile : receiver.name)：\(error.localizedDescription)")
                }
                batchDone = index + 1
            }

            batchRunning = false
            pendingSelecting = false
            selectedPending = []
            store.saveSuspended = false
            store.flushReceivers()
            let success = batchTotal - failures.count
            if failures.isEmpty {
                alertText = "已生成 \(success) 条单号"
            } else {
                alertText = "成功 \(success) 条，失败 \(failures.count) 条：\n" + failures.joined(separator: "\n")
            }
            showAlert = true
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

    private func openPreview(_ receiver: ReceiverEntry) {
        let records = generatedReceivers.map { makeRecord($0) }
        guard let index = records.firstIndex(where: { $0.waybillNo == receiver.waybillNo }) else { return }
        activeSheet = .preview(records, index)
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

    // MARK: 复制提示

    private var toastView: some View {
        Group {
            if let toast = toastText {
                Text(toast)
                    .font(.subheadline)
                    .foregroundColor(.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            // 跟随系统外观：浅色白底深字，深色深灰底白字
                            .fill(Color(UIColor { trait in
                                trait.userInterfaceStyle == .dark
                                    ? UIColor.secondarySystemBackground
                                    : UIColor.systemBackground
                            }))
                            .shadow(color: Color.black.opacity(0.15), radius: 10, y: 3)
                    )
                    .padding(.bottom, 28)
                    .transition(.opacity)
            }
        }
    }

    /// 复制成功提示：1.5 秒后自动消失，连续复制会重置计时
    private func showToast(_ text: String) {
        toastToken += 1
        let token = toastToken
        withAnimation(.easeOut(duration: 0.18)) { toastText = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard token == toastToken else { return }
            withAnimation(.easeIn(duration: 0.18)) { toastText = nil }
        }
    }

    // MARK: 批量操作

    private func copySelectedWaybills() {
        let targets = generatedReceivers.filter { selectedGenerated.contains($0.id) }
        guard !targets.isEmpty else { return }
        UIPasteboard.general.string = targets.map { $0.waybillNo }.joined(separator: "\n")
        generatedSelecting = false
        selectedGenerated = []
        showAllGenerated = false
        showToast("已复制 \(targets.count) 个单号")
    }

    private func exportSelectedImages() {
        let targets = generatedReceivers.filter { selectedGenerated.contains($0.id) }
        guard !targets.isEmpty else { return }
        var files: [(String, Data)] = []
        for receiver in targets {
            if let image = WaybillRenderer.renderImage(makeRecord(receiver)),
               let data = image.pngData() {
                files.append(("面单_\(receiver.product.title)_\(receiver.waybillNo).png", data))
            }
        }
        guard !files.isEmpty else {
            alertText = "面单图片渲染失败"
            showAlert = true
            return
        }
        do {
            let stamp = Int(Date().timeIntervalSince1970)
            let zip = try makeZip(files: files, folderName: "面单图片_\(stamp)")
            generatedSelecting = false
            selectedGenerated = []
            showAllGenerated = false
            presentSystemShare([zip])
        } catch {
            alertText = "打包失败：\(error.localizedDescription)"
            showAlert = true
        }
    }

    private func exportSelectedPDF() {
        let targets = generatedReceivers.filter { selectedGenerated.contains($0.id) }
        guard !targets.isEmpty else { return }
        let doc = PDFDocument()
        for receiver in targets {
            guard let data = WaybillRenderer.renderPDF(makeRecord(receiver)),
                  let one = PDFDocument(data: data) else { continue }
            for index in 0..<one.pageCount {
                if let page = one.page(at: index) {
                    doc.insert(page, at: doc.pageCount)
                }
            }
        }
        guard doc.pageCount > 0 else {
            alertText = "面单模板渲染失败"
            showAlert = true
            return
        }
        let stamp = Int(Date().timeIntervalSince1970)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("面单_PDF_\(targets.count)张_\(stamp).pdf")
        guard doc.write(to: url) else {
            alertText = "PDF 保存失败"
            showAlert = true
            return
        }
        generatedSelecting = false
        selectedGenerated = []
        showAllGenerated = false
        presentSystemShare([url])
    }

    private func makeZip(files: [(String, Data)], folderName: String) throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(folderName, isDirectory: true)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in files {
            try file.1.write(to: dir.appendingPathComponent(file.0))
        }

        let zipURL = fm.temporaryDirectory.appendingPathComponent(folderName + ".zip")
        try? fm.removeItem(at: zipURL)

        var coordError: NSError?
        var copyError: NSError?
        var copied = false
        NSFileCoordinator().coordinate(readingItemAt: dir, options: .forUploading, error: &coordError) { tempURL in
            do {
                try fm.copyItem(at: tempURL, to: zipURL)
                copied = true
            } catch {
                copyError = error as NSError
            }
        }
        try? fm.removeItem(at: dir)
        if let coordError = coordError { throw coordError }
        if let copyError = copyError { throw copyError }
        guard copied else {
            throw NSError(domain: "Waybill", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "打包失败"])
        }
        return zipURL
    }

    // MARK: XLSX 导出

    private func exportXLSX() {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var rows: [[String]] = []
        for r in store.receivers where !r.waybillNo.isEmpty {
            // 生成时间用这条记录自己的取号时间，不能用导出时刻
            let created = r.createdAt.map { df.string(from: $0) } ?? ""
            rows.append([
                r.waybillNo, r.product.title, r.name, r.mobile, r.phoneExt ?? "", r.prov, r.city, r.county,
                r.address, r.skuName, store.sender.name, store.sender.mobile,
                store.sender.fullAddress, r.routeCode, r.markDest, created
            ])
        }

        let data = WaybillXLSXExporter.export(rows: rows)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(WaybillXLSXExporter.defaultFileName() + ".xlsx")
        do {
            try data.write(to: url)
            presentSystemShare([url])
        } catch {
            alertText = "XLSX 保存失败：\(error.localizedDescription)"
            showAlert = true
        }
    }
}

// MARK: - 收件人编辑

struct ReceiverEditorView: View {
    @State private var draft: ReceiverEntry
    @State private var pasteText = ""
    @State private var editorKey = 0
    var onSave: (ReceiverEntry) -> Void
    @Environment(\.presentationMode) private var presentationMode

    init(receiver: ReceiverEntry, onSave: @escaping (ReceiverEntry) -> Void) {
        _draft = State(initialValue: receiver)
        self.onSave = onSave
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 8) {
                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $pasteText)
                                .font(.subheadline)
                                .frame(height: 96)
                                .id(editorKey)
                            if pasteText.isEmpty {
                                Text("粘贴姓名[尾数]、手机号、省市区地址，自动拆到下面")
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 8)
                                    .allowsHitTesting(false)
                            }
                        }

                        // 删除 / 粘贴：输入框外面单独一行，左删除、右粘贴，中间留空（与外网查询一致）
                        // 不用 Button：Form 的 Section 会把整块当一行 cell 抢走按钮点击，
                        // 导致点删除/清空被「粘贴」接走，这里改用 contentShape + onTapGesture
                        HStack(spacing: 12) {
                            Text("删除")
                                .font(.body)
                                .foregroundColor(pasteText.isEmpty ? Color.blue.opacity(0.35) : Color.blue)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    guard !pasteText.isEmpty else { return }
                                    pasteText = ""
                                    editorKey += 1
                                }

                            Text("粘贴")
                                .font(.body)
                                .foregroundColor(.blue)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .contentShape(Rectangle())
                                .onTapGesture { pasteFromClipboard() }
                        }

                        // 清空以下内容 / 再次自动填写：单独一行整行宽，左右缩进 34 与外网查询按钮一致
                        Text(actionTitle)
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(actionColor)
                            .foregroundColor(actionEnabled ? Color.white : Color.secondary)
                            .cornerRadius(10)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                guard actionEnabled else { return }
                                if canClearDraft {
                                    clearDraft()
                                } else if canRefillDraft {
                                    applyRecognized()
                                }
                            }
                            .padding(.horizontal, 34)
                    }
                    .padding(.vertical, 2)

                    // 面单类型
                    boxed {
                        Menu {
                            ForEach(WaybillProduct.allCases) { p in
                                Button(p.detail) { draft.product = p }
                            }
                        } label: {
                            HStack {
                                Text("面单类型")
                                Spacer()
                                Text(draft.product.detail)
                                    .font(.subheadline)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2)
                            }
                            .foregroundColor(.primary)
                            .contentShape(Rectangle())
                        }
                    }

                    // 姓名 / 手机号 / 虚拟号转尾数
                    boxed {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text("姓名")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text("手机号")
                                    .frame(width: 130, alignment: .leading)
                                Text("虚拟号转尾数")
                                    .frame(width: 92, alignment: .leading)
                            }
                            .font(.subheadline)
                            .foregroundColor(.primary)

                            HStack(spacing: 6) {
                                borderedField("姓名", text: $draft.name)
                                    .frame(maxWidth: .infinity)
                                borderedField("手机号", text: $draft.mobile, keyboard: .numberPad)
                                    .frame(width: 130)
                                borderedField("尾数", text: Binding(
                                    get: { draft.phoneExt ?? "" },
                                    set: { draft.phoneExt = $0.isEmpty ? nil : $0 }
                                ), keyboard: .numberPad)
                                .frame(width: 92)
                            }
                        }
                    }

                    // 省 / 市 / 区
                    boxed {
                        AreaPickerRow(prov: $draft.prov, city: $draft.city, county: $draft.county)
                    }

                    // 详细地址
                    boxed {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("详细地址")
                                .font(.subheadline)
                                .foregroundColor(.primary)
                            borderedField("详细地址", text: $draft.address)
                        }
                    }

                    // 内件
                    boxed {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("内件")
                                .font(.subheadline)
                                .foregroundColor(.primary)
                            borderedField("商品名称 / 规格", text: $draft.skuName)
                        }
                    }

                    // 单号：填了就直接按这个号生成，不再走接口取新号
                    boxed {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("单号")
                                .font(.subheadline)
                                .foregroundColor(.primary)
                            borderedField("已有单号，可不填", text: $draft.waybillNo, keyboard: .numberPad)
                        }
                    }

                    // 生成必填说明：只描边不填色，跟上面几个块同一套语言
                    Text("收件人姓名，手机，省市区，地址不能为空，否则无法生成单号！填写单号后不再重新获取新单号。")
                        .font(.footnote)
                        .foregroundColor(.primary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.primary, lineWidth: 1)
                        )
                }
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
            .navigationTitle("收件人")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        var entry = draft
                        let no = entry.waybillNo.trimmingCharacters(in: .whitespacesAndNewlines)
                        entry.waybillNo = no
                        // 手填了单号就当已生成，不再走接口；清空单号则退回待生成
                        if no.isEmpty {
                            entry.createdAt = nil
                        } else if entry.createdAt == nil {
                            entry.createdAt = Date()
                        }
                        onSave(entry)
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .onChange(of: pasteText) { _ in applyRecognized() }
        }
        .navigationViewStyle(.stack)
    }

    /// 块级描边方框：整块四周包一圈，浅色/深色都跟主色走
    private func boxed<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.primary, lineWidth: 1)
            )
    }

    /// 带圆角描边的输入框：描边跟主色走，浅色深色都清楚
    private func borderedField(_ placeholder: String, text: Binding<String>,
                               keyboard: UIKeyboardType = .default) -> some View {
        TextField(placeholder, text: text)
            .font(.subheadline)
            .keyboardType(keyboard)
            .foregroundColor(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(Color.primary.opacity(0.35), lineWidth: 1)
            )
    }

    private func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
        pasteText = text
        applyRecognized()
    }

    private func applyRecognized() {
        let trimmed = pasteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let first = WaybillRecognizer.parseBlocks(pasteText).first else { return }
        if !first.name.isEmpty { draft.name = first.name }
        if !first.mobile.isEmpty { draft.mobile = first.mobile }
        if let ext = first.phoneExt { draft.phoneExt = ext }
        if !first.prov.isEmpty { draft.prov = first.prov }
        if !first.city.isEmpty { draft.city = first.city }
        if !first.county.isEmpty { draft.county = first.county }
        if !first.address.isEmpty { draft.address = first.address }
    }

    private var hasDraftContent: Bool {
        !draft.name.isEmpty || !draft.mobile.isEmpty || !(draft.phoneExt ?? "").isEmpty
            || !draft.prov.isEmpty || !draft.city.isEmpty || !draft.county.isEmpty
            || !draft.address.isEmpty || !draft.skuName.isEmpty || !draft.waybillNo.isEmpty
    }

    private var canClearDraft: Bool { hasDraftContent }

    /// 表单已被清空，但输入框里还有内容时，可以再次识别回填
    private var canRefillDraft: Bool {
        !hasDraftContent && !pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var actionEnabled: Bool { canClearDraft || canRefillDraft }

    private var actionTitle: String {
        if canClearDraft { return "清空以下内容" }
        if canRefillDraft { return "再次自动填写" }
        return "清空以下内容"
    }

    private var actionColor: Color {
        if canClearDraft { return .blue }
        if canRefillDraft { return .orange }
        return Color.gray.opacity(0.3)
    }

    private func clearDraft() {
        draft.name = ""
        draft.mobile = ""
        draft.phoneExt = nil
        draft.prov = ""
        draft.city = ""
        draft.county = ""
        draft.address = ""
        draft.skuName = ""
        draft.waybillNo = ""
        draft.createdAt = nil
    }
}

// MARK: - 面单预览（第 N/M 个，左右滑动切换，下滑返回）

struct WaybillPreviewView: View {
    let records: [WaybillRecord]
    @Environment(\.presentationMode) private var presentationMode
    @State private var current: Int
    @State private var pdfData: Data?
    @State private var showShareOptions = false

    init(records: [WaybillRecord], startIndex: Int) {
        self.records = records
        let safe = records.isEmpty ? 0 : min(max(startIndex, 0), records.count - 1)
        _current = State(initialValue: safe)
    }

    private var record: WaybillRecord? {
        guard !records.isEmpty else { return nil }
        return records[min(max(current, 0), records.count - 1)]
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Text("第 \(current + 1)/\(records.count) 个")
                    .font(.headline)
                    .foregroundColor(.primary)
                    .padding(.vertical, 10)

                Group {
                    if let data = pdfData {
                        PDFKitView(data: data, interactive: false)
                            .background(
                                DanhaoSwipeInstaller(
                                    onSwipeLeft: { go(1) },
                                    onSwipeRight: { go(-1) }
                                )
                            )
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("面单预览")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("导出面单", isPresented: $showShareOptions, titleVisibility: .visible) {
                Button("导出图片（PNG）") { shareImage() }
                Button("导出 PDF") { sharePDF() }
                Button("取消", role: .cancel) { }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showShareOptions = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(pdfData == nil)
                }
            }
            .onAppear { loadPDF() }
            .onChange(of: current) { _ in loadPDF() }
        }
        .navigationViewStyle(.stack)
    }

    private func loadPDF() {
        guard let rec = record else {
            pdfData = nil
            return
        }
        pdfData = WaybillRenderer.renderPDF(rec, index: current + 1, total: records.count)
    }

    private func go(_ delta: Int) {
        let count = records.count
        guard count > 1 else { return }
        let next = min(max(current + delta, 0), count - 1)
        guard next != current else { return }
        current = next
    }

    private func sharePDF() {
        guard let url = saveCurrentPDF() else { return }
        presentSystemShare([url])
    }

    private func shareImage() {
        guard let rec = record,
              let image = WaybillRenderer.renderImage(rec, index: current + 1, total: records.count),
              let data = image.pngData() else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("面单_\(rec.product.title)_\(rec.waybillNo).png")
        do {
            try data.write(to: url)
            presentSystemShare([url])
        } catch {
            return
        }
    }

    private func saveCurrentPDF() -> URL? {
        guard let data = pdfData, let rec = record else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("面单_\(rec.product.title)_\(rec.waybillNo).pdf")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }
}

// MARK: - 设置（寄件人 + 邮政接口，行内编辑）

struct WaybillSettingsView: View {
    @Binding var sender: SenderProfile
    @Environment(\.presentationMode) private var presentationMode
    @State private var draft: SenderProfile
    @State private var isEditing = false
    @State private var activeAlert: SettingsAlert?
    /// 加密规则编辑页
    @State private var showMaskEditor = false
    /// 编辑页是点了「完成」还是取消退出
    @State private var maskEditorCommitted = false
    /// 寄件人信息加密开关：只影响面单上打印出来的内容，默认关闭
    @AppStorage(WaybillPrivacy.senderEncryptKey) private var encryptSender = false
    /// 电脑端打印助手地址
    @AppStorage("waybill.printerHost") private var printerHost = "192.168.4.101:8787"

    private enum SettingsAlert: String, Identifiable {
        case clearSender
        case restorePostal
        case restoreAmp
        case exportMissing

        var id: String { rawValue }
    }

    init(sender: Binding<SenderProfile>) {
        _sender = sender
        _draft = State(initialValue: sender.wrappedValue)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    if isEditing {
                        editRow("姓名", "请输入姓名", text: $draft.name)
                        editRow("手机号", "请输入手机号", text: $draft.mobile, keyboard: .numberPad)
                        AreaPickerRow(prov: $draft.prov, city: $draft.city, county: $draft.county)
                        editRow("详细地址", "请输入详细地址", text: $draft.address)
                    } else {
                        infoRow("姓名", draft.name)
                        infoRow("手机号", draft.mobile)
                        infoRow("省 / 市 / 区",
                                [draft.prov, draft.city, draft.county]
                                    .filter { !$0.isEmpty }
                                    .joined(separator: " "))
                        infoRow("详细地址", draft.address)
                    }
                    if isEditing {
                        HStack(spacing: 8) {
                            Text("寄件人信息加密")
                                .font(.subheadline)
                                .foregroundColor(.primary)
                            Toggle("", isOn: $encryptSender)
                                .labelsHidden()
                                .onChange(of: encryptSender) { value in
                                    // 打开开关就进规则页：设哪一项、从第几位到第几位
                                    if value { showMaskEditor = true }
                                }
                            Spacer(minLength: 8)
                            Text("清空以上寄件人信息")
                                .font(.subheadline)
                                .foregroundColor(.red)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7)
                                        .stroke(Color.red, lineWidth: 1)
                                )
                                .contentShape(Rectangle())
                                .onTapGesture { activeAlert = .clearSender }
                        }
                    }
                } header: {
                    Text("寄件人").foregroundColor(.primary)
                }
                .listRowBackground(Color(UIColor.tertiarySystemBackground))

                Section {
                    if isEditing {
                        editRow("网点客户号", "请输入网点客户号", text: $draft.ampSenderNo, keyboard: .numberPad)
                        editRow("接口地址", "请输入接口地址", text: $draft.ampEndpoint)
                        editRow("授权码", "请输入授权码", text: $draft.ampAuthorization)
                        editRow("SM4 密钥", "请输入 SM4 密钥", text: $draft.ampKeyBase64)
                    } else {
                        infoRow("网点客户号", draft.ampSenderNo)
                        infoRow("接口地址", draft.ampEndpoint)
                        infoRow("授权码", draft.ampAuthorization)
                        infoRow("SM4 密钥", draft.ampKeyBase64)
                    }
                    if isEditing {
                        HStack(spacing: 0) {
                            Spacer(minLength: 0)
                            Text("还原默认参数")
                                .font(.subheadline)
                                .foregroundColor(.red)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7)
                                        .stroke(Color.red, lineWidth: 1)
                                )
                                .contentShape(Rectangle())
                                .onTapGesture { activeAlert = .restoreAmp }
                        }
                    }
                } header: {
                    Text("电商标快接口").foregroundColor(.primary)
                }
                .listRowBackground(Color(UIColor.tertiarySystemBackground))

                Section {
                    if isEditing {
                        editRow("网点客户号", "请输入网点客户号", text: $draft.senderNo, keyboard: .numberPad)
                        editRow("密钥", "请输入密钥", text: $draft.key)
                        editRow("接口地址", "请输入接口地址", text: $draft.endpoint)
                    } else {
                        infoRow("网点客户号", draft.senderNo)
                        infoRow("密钥", draft.key)
                        infoRow("接口地址", draft.endpoint)
                    }
                    if isEditing {
                        HStack(spacing: 0) {
                            Spacer(minLength: 0)
                            Text("还原默认参数")
                                .font(.subheadline)
                                .foregroundColor(.red)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7)
                                        .stroke(Color.red, lineWidth: 1)
                                )
                                .contentShape(Rectangle())
                                .onTapGesture { activeAlert = .restorePostal }
                        }
                    }
                } header: {
                    Text("快递包裹/标准快递接口").foregroundColor(.primary)
                }
                .listRowBackground(Color(UIColor.tertiarySystemBackground))

                Section {
                    if isEditing {
                        editRow("电脑地址", "192.168.4.101:8787", text: $printerHost)
                    } else {
                        infoRow("电脑地址", printerHost)
                    }
                } header: {
                    Text("打印助手（电脑端）").foregroundColor(.primary)
                } footer: {
                    Text("电脑上要开着打印助手，手机和电脑在同一个 WiFi 下。地址格式：IP:端口，例如 192.168.4.101:8787")
                        .foregroundColor(.secondary)
                }
                .listRowBackground(Color(UIColor.tertiarySystemBackground))

                Section {
                    NavigationLink(destination: WaybillLayoutSettingsView()) {
                        HStack {
                            Text("已验视 / 内件的位置字号")
                                .foregroundColor(.primary)
                            Spacer()
                        }
                    }
                } header: {
                    Text("面单排版").foregroundColor(.primary)
                } footer: {
                    Text("调「已验视」的文字、字号、加粗和位置，以及「内件」的字号、加粗和位置。改完预览和打印立即生效，三个模板通用。")
                        .foregroundColor(.secondary)
                }
                .listRowBackground(Color(UIColor.tertiarySystemBackground))

                Section {
                    Button {
                        exportPrintHelper()
                    } label: {
                        HStack {
                            Text("导出 Windows 打印助手")
                                .foregroundColor(.blue)
                            Spacer()
                        }
                    }
                } header: {
                    Text("打印助手程序").foregroundColor(.primary)
                } footer: {
                    Text("发到 Windows 电脑上双击运行，窗口里会直接显示这台电脑的地址。Win10/11 自带运行环境，不用另装。")
                        .foregroundColor(.secondary)
                }
                .listRowBackground(Color(UIColor.tertiarySystemBackground))

                Section {
                    HStack {
                        Text("蓝牙打印机").foregroundColor(.primary)
                        Spacer()
                        Text("暂未接入").font(.caption).foregroundColor(.secondary)
                    }
                } header: {
                    Text("蓝牙打印").foregroundColor(.primary)
                } footer: {
                    Text("后续支持手机直连蓝牙标签机直接出纸，不经过电脑。接口先留在这里。")
                        .foregroundColor(.secondary)
                }
                .listRowBackground(Color(UIColor.tertiarySystemBackground))
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("返回") {
                        presentationMode.wrappedValue.dismiss()
                        // commit() 会改 store.sender 触发列表重算，跟关窗抢时序会让窗口状态丢，挪到下一拍写
                        DispatchQueue.main.async { commit() }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(isEditing ? "完成" : "编辑") {
                        if isEditing { commit() }
                        isEditing.toggle()
                    }
                }
            }
            .alert(item: $activeAlert) { item in
                switch item {
                case .clearSender:
                    return Alert(
                        title: Text("清空寄件人信息"),
                        message: Text("姓名、手机、省市区和详细地址会全部清空，接口参数不受影响。"),
                        primaryButton: .destructive(Text("清空")) {
                            draft.name = ""
                            draft.mobile = ""
                            draft.prov = ""
                            draft.city = ""
                            draft.county = ""
                            draft.address = ""
                            commit()
                        },
                        secondaryButton: .cancel(Text("取消")))
                case .restorePostal:
                    return Alert(
                        title: Text("还原默认参数"),
                        message: Text("网点客户号、密钥、接口地址都会恢复成内置默认值。"),
                        primaryButton: .destructive(Text("还原")) {
                            draft.senderNo = SenderProfile.defaultSenderNo
                            draft.key = SenderProfile.defaultKey
                            draft.endpoint = SenderProfile.defaultEndpoint
                            commit()
                        },
                        secondaryButton: .cancel(Text("取消")))
                case .restoreAmp:
                    return Alert(
                        title: Text("还原默认参数"),
                        message: Text("电商标快的网点客户号、接口地址、授权码、SM4 密钥都会恢复成内置默认值。"),
                        primaryButton: .destructive(Text("还原")) {
                            draft.ampSenderNo = SenderProfile.defaultAmpSenderNo
                            draft.ampEndpoint = SenderProfile.defaultAmpEndpoint
                            draft.ampAuthorization = SenderProfile.defaultAmpAuthorization
                            draft.ampKeyBase64 = SenderProfile.defaultAmpKeyBase64
                            commit()
                        },
                        secondaryButton: .cancel(Text("取消")))
                case .exportMissing:
                    return Alert(
                        title: Text("没找到打印助手程序"),
                        message: Text("App 包里缺少 PrintHelper.exe，请重新安装，或直接从电脑的 C:\\WorkHelperPrint 拷一个。"),
                        dismissButton: .default(Text("知道了")))
                }
            }
            .onDisappear {
                DispatchQueue.main.async { commit() }
            }
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $showMaskEditor, onDismiss: {
            // 没点「完成」就退出来，说明没打算启用，开关退回关闭
            if !maskEditorCommitted { encryptSender = false }
            maskEditorCommitted = false
        }) {
            SenderMaskEditorView(sender: draft) {
                maskEditorCommitted = true
            }
        }
    }

    /// 把打包进 App 的 Windows 打印助手导出来分享
    private func exportPrintHelper() {
        guard let src = Bundle.main.url(forResource: "PrintHelper", withExtension: "exe") else {
            activeAlert = .exportMissing
            return
        }
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("打印助手.exe")
        do {
            if FileManager.default.fileExists(atPath: dst.path) {
                try FileManager.default.removeItem(at: dst)
            }
            try FileManager.default.copyItem(at: src, to: dst)
            presentSystemShare([dst])
        } catch {
            activeAlert = .exportMissing
        }
    }

    private func commit() {
        if sender != draft { sender = draft }
    }

    /// 编辑态的行：标题在左、输入框在右，跟非编辑态的信息行一一对应，省市区保持下拉
    private func editRow(_ title: String, _ placeholder: String, text: Binding<String>,
                         keyboard: UIKeyboardType = .default) -> some View {
        HStack {
            Text(title).foregroundColor(.primary)
            TextField(placeholder, text: text)
                .keyboardType(keyboard)
                .multilineTextAlignment(.trailing)
                .foregroundColor(.primary)
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundColor(.primary)
            Spacer()
            Text(value.isEmpty ? "未设置" : value)
                .multilineTextAlignment(.trailing)
                .foregroundColor(.primary)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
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
                Section(footer: Text("支持多段：空行分隔，或每段以「姓名[尾数]」开头。")) {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $text)
                            .frame(minHeight: 180)
                        if text.isEmpty {
                            Text("粘贴姓名[尾数]、手机号、省市区地址，自动拆到下面")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 8)
                                .allowsHitTesting(false)
                        }
                    }
                }
                if !results.isEmpty {
                    Section(header: Text("识别结果（\(results.count) 条）")) {
                        ForEach(results) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.name.isEmpty ? "未识别到姓名" : entry.name)
                                    .font(.headline)
                                Text(entry.displayMobile.isEmpty ? "未识别到手机号" : entry.displayMobile)
                                    .font(.caption)
                                    .foregroundColor(.primary)
                                Text([entry.prov, entry.city, entry.county, entry.address]
                                        .filter { !$0.isEmpty }
                                        .joined(separator: " "))
                                    .font(.caption)
                                    .foregroundColor(.primary)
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
            .onChange(of: text) { _ in
                // 识别过之后又改了文本：旧结果作废，否则「全部添加」加进去的是上一版内容
                if recognized {
                    recognized = false
                    results = []
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct PDFKitView: UIViewRepresentable {
    let data: Data
    var interactive: Bool = true

    final class Coordinator {
        var lastData: Data?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePage
        view.displayDirection = .vertical
        view.backgroundColor = UIColor.secondarySystemBackground
        view.document = PDFDocument(data: data)
        // 预览翻页时不接手势，左右 swipe 和下滑返回交给外层
        view.isUserInteractionEnabled = interactive
        context.coordinator.lastData = data
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        // 翻页时标题变了但内容不跟着变，就是因为这里原来只在 document 为空时才替换。
        // 现在只要数据换了就换文档，否则左右滑动只看到「第 N/M 个」在变、面单还是上一张
        guard context.coordinator.lastData != data else { return }
        context.coordinator.lastData = data
        uiView.document = PDFDocument(data: data)
        uiView.autoScales = true
    }
}
