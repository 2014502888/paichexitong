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

// MARK: - 打印助手（主页「打印助手」入口，单号生成 + 批量打印）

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

    /// 上一张弹窗关闭的时刻：用来给「返回后马上点下一个入口」留出下滑动画的时间
    @State private var lastSheetClosedAt = Date.distantPast
    /// 连点入口时只认最后一次，早先排队的作废
    @State private var openTicket = GeneratorOpenTicket()
    /// 表格导入改成页内推入：它自己内部还有行编辑/预览弹窗，压两层会被 iOS16 连带关掉
    @State private var showTableImport = false
    /// 设置页同样改成页内推入，不再压在弹窗上
    @State private var showSettings = false
    /// 打印结束时正被弹窗/设置页压着：失败清单先存着，回到本页再补弹
    @State private var pendingFailureReport = ""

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
    /// 打印队列挪到 App 级单例了，退出页面照常往下打，进度在顶部浮条也能看见
    @ObservedObject private var job = PrintJobCenter.shared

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

    private enum GeneratorSheet: Identifiable, Equatable {
        case receiver(ReceiverEntry)
        case preview([WaybillRecord], Int)
        case recognize
        case printLog

        static func == (lhs: GeneratorSheet, rhs: GeneratorSheet) -> Bool {
            lhs.id == rhs.id
        }

        var id: String {
            switch self {
            case .receiver(let r):
                return "receiver-\(r.id.uuidString)"
            case .preview(let records, let index):
                return "preview-\(records.map { $0.waybillNo }.joined(separator: "-"))-\(index)"
            case .recognize:
                return "recognize"
            case .printLog:
                return "printLog"
            }
        }
    }

    /// 只用来给「谁最后点的」发号，避免连点时旧请求把新请求顶掉
    fileprivate final class GeneratorOpenTicket {
        var value = 0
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
        List {
                addSection
                pendingSection
                generatedSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("打印助手")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .interactiveEdgeSwipeBack { presentationMode.wrappedValue.dismiss() }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.body)
                            .foregroundColor(.blue)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 14) {
                        Button("记录") { open(.printLog) }
                        Button("设置") { showSettings = true }
                        Button {
                            exportXLSX()
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .disabled(generatedReceivers.isEmpty)
                    }
                }
            }
            // 这页是从主页推入的普通页面，打印浮条由 App 最外层统一挂着，这里不再重复挂
            .onAppear {
                FullScreenBack.install()
                scheduleFlushPendingFailure()
            }
            // 表格导入走页面推入，留在导航栈里；它内部的编辑/预览弹窗就只压一层
            .background(
                NavigationLink(destination: TableImportPrintView(), isActive: $showTableImport) {
                    EmptyView()
                }
                .hidden()
            )
            .background(
                NavigationLink(destination: WaybillSettingsView(sender: $store.sender), isActive: $showSettings) {
                    EmptyView()
                }
                .hidden()
            )
            .sheet(item: $activeSheet) { sheet in
                sheetContent(sheet)
            }
            // 记下这张窗「开始收起」的时刻（绑定归零就是系统开始关窗）
            .onChange(of: activeSheet) { value in
                if value == nil {
                    lastSheetClosedAt = Date()
                    // 关窗动画走完再补弹，太早会被系统拒掉
                    scheduleFlushPendingFailure()
                }
            }
            .onChange(of: showTableImport) { showing in
                if !showing { scheduleFlushPendingFailure() }
            }
            .onChange(of: showSettings) { showing in
                if !showing { scheduleFlushPendingFailure() }
            }
            .onChange(of: showAlert) { showing in
                if !showing { scheduleFlushPendingFailure(after: 0.3) }
            }
            .confirmationDialog("导出面单", isPresented: $showExportOptions, titleVisibility: .visible) {
                if let record = exportRecord {
                    Button("导出图片（PNG）") { exportImage(record) }
                    Button("导出 PDF") { exportPDF(record) }
                }
                Button("取消", role: .cancel) { exportRecord = nil }
            }
            // 打印跑完：先弹失败清单（有的话），再给一句话结论
            .onChange(of: job.failureReport) { report in
                guard !report.isEmpty else { return }
                // 表格导入页自己会弹同一份清单，这边不再重复弹
                if showTableImport { return }
                // 弹窗或子页压着：先存着，回到本页再补弹
                if activeSheet != nil || showSettings {
                    pendingFailureReport = report
                    return
                }
                alertText = report
                showAlert = true
                // 不清 failureReport：表格导入的批次要靠它判断哪几行真没打出去，
                // 下一次打印开始时 beginPipeline 会自己清空
            }
            .alert(isPresented: $showAlert) {
                Alert(title: Text("提示"), message: Text(alertText), dismissButton: .default(Text("好")))
            }
            .overlay(alignment: .bottom) { toastView }
            .safeAreaInset(edge: .bottom) {
                bottomBar
            }
        .overlay { deleteConfirmOverlay }
    }

    // MARK: 添加收件人

    private var addSection: some View {
        Section {
            Button {
                open(.receiver(ReceiverEntry()))
            } label: {
                Label("添加收件人", systemImage: "plus.circle.fill")
            }
            Button {
                open(.recognize)
            } label: {
                Label("批量粘贴识别", systemImage: "doc.on.clipboard")
            }
            Button {
                showTableImport = true
            } label: {
                Label("表格导入打印", systemImage: "tablecells")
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
            if !receiver.skuName.isEmpty {
                Text("内件 \(receiver.skuName)")
                    .font(.caption)
                    .foregroundColor(.secondary)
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
            open(.receiver(receiver))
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
            if !receiver.skuName.isEmpty {
                Text("内件 \(receiver.skuName)")
                    .font(.caption)
                    .foregroundColor(.secondary)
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
                Text("打印选中（\(selectedGenerated.count)）")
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
        !selectedGenerated.isEmpty && !job.running && !batchRunning
    }

    // MARK: 打印

    /// 交给 App 级打印中枢：逐条算码、逐条 POST 给电脑端打印助手。
    /// 算好一张就塞一张，不再等整批算完才开打
    private func printSelected() {
        guard printEnabled else { return }
        let targets = generatedReceivers.filter { selectedGenerated.contains($0.id) }
        guard !targets.isEmpty else { return }
        let host = printerHost.trimmingCharacters(in: .whitespaces)
        let sender = store.sender

        batchTotal = targets.count
        batchDone = 0
        batchRunning = true
        store.saveSuspended = true

        Task { @MainActor in
            // 先确认电脑上的打印助手在不在，不在就直接提示，不要发一整批全失败
            guard await PrintJobCenter.reachable(host: host) else {
                batchRunning = false
                store.saveSuspended = false
                store.flushReceivers()
                alertText = "连不上电脑上的打印助手（\(host)）。\n确认电脑上的打印助手开着，手机和电脑同一个网络。"
                showAlert = true
                return
            }

            guard job.beginPipeline(host: host, total: targets.count) else {
                batchRunning = false
                store.saveSuspended = false
                store.flushReceivers()
                alertText = "打印助手地址是「\(host)」，不是空的才能打。"
                showAlert = true
                return
            }

            for (i, item) in targets.enumerated() {
                // 客户中途按了停止：别继续白算码
                if !job.running { break }
                // 已经有单号但还没码的行，打印前按地址查一次；不打印就不往服务器传地址
                if item.markDest.isEmpty && !item.waybillNo.isEmpty {
                    let key = item.prov + item.city + item.county + item.address
                    if let hit = RouteCodeCache.shared.lookup(key) {
                        if let idx = store.receivers.firstIndex(where: { $0.id == item.id }) {
                            store.receivers[idx].routeCode = hit.routeCode
                            store.receivers[idx].markDest = hit.datoubi
                        }
                    } else if let r = try? await AmpWaybillService.queryRouteCode(
                        waybillNo: item.waybillNo, receiver: item, sender: sender),
                              !r.datoubi.isEmpty {
                        RouteCodeCache.shared.store(key, routeCode: r.routeCode, datoubi: r.datoubi)
                        if let idx = store.receivers.firstIndex(where: { $0.id == item.id }) {
                            if !r.routeCode.isEmpty { store.receivers[idx].routeCode = r.routeCode }
                            store.receivers[idx].markDest = r.datoubi
                        }
                    }
                }
                batchDone = i + 1
                // 这一张的码已经定了，立刻塞进队列：主线程接着算下一张，打印不间断
                if let idx = store.receivers.firstIndex(where: { $0.id == item.id }) {
                    job.append(makeRecord(store.receivers[idx]))
                } else {
                    job.append(makeRecord(item))
                }
                // 每 50 条落一次盘：整批算完再存，中途杀 App 会把算好的码全丢
                if (i + 1) % 50 == 0 {
                    store.flushReceivers()
                    store.saveSuspended = true
                }
            }

            batchRunning = false
            store.saveSuspended = false
            store.flushReceivers()
            job.closePipeline()
        }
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

    /// 被压住的失败清单：所有遮挡都收掉了才补弹
    private func flushPendingFailureIfNeeded() {
        guard !pendingFailureReport.isEmpty,
              activeSheet == nil,
              !showTableImport,
              !showSettings,
              !showAlert else { return }
        alertText = pendingFailureReport
        pendingFailureReport = ""
        showAlert = true
    }

    /// 弹窗/页面收起动画没走完就弹 alert 会被系统拒掉，等半秒再补
    private func scheduleFlushPendingFailure(after delay: Double = 0.6) {
        guard !pendingFailureReport.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            flushPendingFailureIfNeeded()
        }
    }

    /// 打开弹窗统一走这里
    /// 关键：上一张窗收起时系统还在跑下滑动画，此时立刻弹下一张，新窗会被连着关掉
    /// （表现就是「返回后马上点下一个入口，弹窗自己滑走」）。所以先把绑定归零，
    /// 等动画差不多走完（关窗后 0.45 秒）再真正弹；连点时只认最后一次。
    private func open(_ kind: GeneratorSheet) {
        openTicket.value += 1
        let ticket = openTicket.value
        let gap = Date().timeIntervalSince(lastSheetClosedAt)
        let wait = max(0, 0.45 - gap)
        activeSheet = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            guard ticket == openTicket.value else { return }
            activeSheet = kind
        }
    }

    /// 弹窗内容
    @ViewBuilder
    private func sheetContent(_ sheet: GeneratorSheet) -> some View {
        switch sheet {
        case .receiver(let draft):
            ReceiverEditorView(receiver: draft) { saved in
                // 数据写回晚一拍：别在关窗动画里改列表，避免和弹窗收起的时序抢
                DispatchQueue.main.async { upsertReceiver(saved) }
                // 分拣码统一放到打印前再查，保存时不联网
            }
        case .preview(let records, let index):
            WaybillPreviewView(records: records, startIndex: index)
        case .recognize:
            RecognizeSheet { entries in
                DispatchQueue.main.async {
                    // 带单号的直接算已生成，补一个生成时间：列表里不会出现「生成时间 —」
                    var list = entries
                    for i in list.indices where !list[i].waybillNo.isEmpty && list[i].createdAt == nil {
                        list[i].createdAt = Date()
                    }
                    store.receivers.append(contentsOf: list)
                }
            }
        case .printLog:
            // 记录页走下拉弹层：里面点进单轮明细还是导航推入，所以套一层 NavigationView
            NavigationView {
                PrintLogView()
            }
            .navigationViewStyle(.stack)
        }
    }

    private func upsertReceiver(_ receiver: ReceiverEntry) {
        if let idx = store.receivers.firstIndex(where: { $0.id == receiver.id }) {
            store.receivers[idx] = receiver
        } else {
            store.receivers.append(receiver)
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
                    open(.preview([record], 0))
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
        open(.preview(records, index))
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
    /// 内件是否打印：全局一个开关，面单排版里那个也是它
    @ObservedObject private var printOptions = WaybillPrintOptions.shared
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
                                Text("粘贴姓名[尾数]、手机号、单号、省市区地址，自动拆到下面")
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
                            Text("清空")
                                .font(.body)
                                .foregroundColor(pasteText.isEmpty ? Color.gray : Color.red)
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

                    // 内件（右边开关 = 面单上打不打印内件，与「面单排版 → 内件 → 打印内件内容」是同一个）
                    boxed {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text("内件")
                                    .font(.subheadline)
                                    .foregroundColor(.primary)
                                Spacer(minLength: 8)
                                Text(printOptions.printNeijian ? "打印" : "不打印")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Toggle("", isOn: $printOptions.printNeijian)
                                    .labelsHidden()
                                    .scaleEffect(0.85)
                            }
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
        // 单号、内件只在原来是空的时候才填，避免把手填的覆盖掉
        if draft.waybillNo.isEmpty, !first.waybillNo.isEmpty { draft.waybillNo = first.waybillNo }
        if draft.skuName.isEmpty, !first.skuName.isEmpty { draft.skuName = first.skuName }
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
    /// 改成下拉弹层的几个入口。面单排版要拖动元素、内部还会弹「新增自定义文字」，
    /// 它一旦也套弹层就是 sheet 套 sheet（iOS16 会吞掉第二层），所以它单独保持页内推入。
    @State private var editingEntry: SettingsEntry?

    private enum SettingsEntry: String, Identifiable {
        case sender, printerHost, postal, amp
        var id: String { rawValue }
    }

    init(sender: Binding<SenderProfile>) {
        _sender = sender
        _draft = State(initialValue: sender.wrappedValue)
    }

    var body: some View {
        Form {
            // 1 寄件人信息
            Section {
                entryRow("编辑寄件人信息", .sender)
            } header: {
                Text("寄件人信息").foregroundColor(.primary)
            } footer: {
                Text("寄件人信息修改，支持加密。")
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            // 2 面单排版
            Section {
                NavigationLink(destination: WaybillLayoutSettingsView()) {
                    Text("实时预览编辑").foregroundColor(.blue)
                }
            } header: {
                Text("面单排版").foregroundColor(.primary)
            } footer: {
                Text("支持全部参数的移动、字号、加粗立即生效，三个模版通用")
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            // 3 打印助手
            Section {
                entryRow("编辑IP端口", .printerHost)
            } header: {
                Text("打印助手").foregroundColor(.primary)
            } footer: {
                Text("电脑上要开着打印助手，手机和电脑在同一个 WiFi 下。")
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            // 4 蓝牙打印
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

            // 5 快递包裹/标准快递接口
            Section {
                entryRow("编辑接口信息", .postal)
            } header: {
                Text("快递包裹/标准快递接口").foregroundColor(.primary)
            } footer: {
                Text("快递包裹和标准快递共用的网点客户号、密钥、接口地址。")
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            // 6 电商标快接口
            Section {
                entryRow("编辑接口信息", .amp)
            } header: {
                Text("电商标快接口").foregroundColor(.primary)
            } footer: {
                Text("电商标快用的网点客户号、接口地址、授权码和 SM4 密钥。")
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .interactiveEdgeSwipeBack { presentationMode.wrappedValue.dismiss() }
        .onAppear { FullScreenBack.install() }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    presentationMode.wrappedValue.dismiss()
                    // commit() 会改 store.sender 触发列表重算，跟返回动画抢时序会让状态丢，挪到下一拍写
                    DispatchQueue.main.async { commit() }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.body)
                        .foregroundColor(.blue)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
            }
        }
        .sheet(item: $editingEntry) { entry in
            NavigationView {
                sheetContent(entry)
                    // 下拉弹层左上角统一给一个蓝色「关闭」，点了就回设置页
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button("关闭") { editingEntry = nil }
                                .foregroundColor(.blue)
                        }
                    }
            }
            .navigationViewStyle(.stack)
        }
        .onDisappear {
            DispatchQueue.main.async { commit() }
        }
    }

    /// 行样式跟原来的 NavigationLink 一致：右侧箭头提示还能进去
    private func entryRow(_ title: String, _ entry: SettingsEntry) -> some View {
        Button {
            editingEntry = entry
        } label: {
            HStack {
                Text(title).foregroundColor(.blue)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Color(UIColor.tertiaryLabel))
            }
        }
    }

    /// 弹层内容：这四个都是表单页，下拉关闭时各自 onDisappear 里会 commit
    @ViewBuilder
    private func sheetContent(_ entry: SettingsEntry) -> some View {
        switch entry {
        case .sender:
            SenderInfoSettingsView(draft: $draft, onCommit: { commit() })
        case .printerHost:
            PrinterHostSettingsView()
        case .postal:
            PostalApiSettingsView(draft: $draft, onCommit: { commit() })
        case .amp:
            AmpApiSettingsView(draft: $draft, onCommit: { commit() })
        }
    }

    private func commit() {
        if sender != draft { sender = draft }
    }
}

// MARK: - 粘贴识别（单条填表 / 批量添加共用）

struct RecognizeSheet: View {
    var onRecognized: ([ReceiverEntry]) -> Void
    @Environment(\.presentationMode) private var presentationMode
    @State private var text = ""
    @State private var results: [ReceiverEntry] = []

    private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasText: Bool { !trimmedText.isEmpty }

    private func pasteFromClipboard() {
        guard let str = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty else { return }
        if trimmedText.isEmpty {
            text = str
        } else {
            text += "\n" + str
        }
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    // 输入框卡片：说明文字放在框内，有内容时隐藏
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $text)
                            .frame(minHeight: 170)
                        if text.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("粘贴姓名[尾数]、手机号、单号、省市区地址，自动拆")
                                Text("多段：空行或按「姓名[尾数]」行分段；13位单号（1/8/9开头）会自动认到对应收件人，行尾文字当内件。")
                            }
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                        }
                    }
                    .padding(4)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(UIColor.secondarySystemGroupedBackground))
                    )

                    // 清空 / 粘贴：紧贴输入框下面
                    HStack(spacing: 12) {
                        Button {
                            text = ""
                            results = []
                        } label: {
                            Text("清空")
                                .font(.body)
                                .foregroundColor(hasText ? Color.red : Color.gray)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(BorderlessButtonStyle())
                        .disabled(!hasText)

                        Button {
                            pasteFromClipboard()
                        } label: {
                            Text("粘贴")
                                .font(.body)
                                .foregroundColor(.blue)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(BorderlessButtonStyle())
                    }
                    .padding(.horizontal, 4)

                    // 批量识别：单独一行，紧贴清空/粘贴；左右缩进空出清空/粘贴的位置
                    Button {
                        results = WaybillRecognizer.parseBlocks(text)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                            Text("批量识别")
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(hasText ? Color.blue : Color.gray.opacity(0.35))
                        .foregroundColor(hasText ? .white : .gray)
                        .cornerRadius(10)
                    }
                    .buttonStyle(BorderlessButtonStyle())
                    .disabled(!hasText)
                    .padding(.horizontal, 34)

                    if !results.isEmpty {
                        Text("识别结果（\(results.count) 条）")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .padding(.top, 10)
                            .padding(.horizontal, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, entry in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.name.isEmpty ? "未识别到姓名" : entry.name)
                                        .font(.headline)
                                    Text(entry.displayMobile.isEmpty ? "未识别到手机号" : entry.displayMobile)
                                        .font(.caption)
                                        .foregroundColor(.primary)
                                    if !entry.waybillNo.isEmpty {
                                        Text("单号：\(entry.waybillNo)")
                                            .font(.caption)
                                            .foregroundColor(.blue)
                                    }
                                    if !entry.skuName.isEmpty {
                                        Text("内件：\(entry.skuName)")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    if !entry.fullAddress.isEmpty {
                                        Text(entry.fullAddress)
                                            .font(.caption)
                                            .foregroundColor(.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)

                                if index != results.count - 1 {
                                    Divider().padding(.leading, 14)
                                }
                            }
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(UIColor.secondarySystemGroupedBackground))
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Color(UIColor.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("批量识别")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    // 去掉「识别」：右上角常驻「全部添加」，无内容置灰、有内容蓝色，点了直接识别并全部填入
                    Button {
                        let parsed = results.isEmpty ? WaybillRecognizer.parseBlocks(text) : results
                        onRecognized(parsed)
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        Text("全部添加")
                            .foregroundColor(hasText ? Color.blue : Color.gray)
                    }
                    .disabled(!hasText)
                }
            }
            .onChange(of: text) { _ in
                // 识别过之后又改了文本：旧结果作废，避免「全部添加 / 结果列表」还是上一版内容
                if !results.isEmpty { results = [] }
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
