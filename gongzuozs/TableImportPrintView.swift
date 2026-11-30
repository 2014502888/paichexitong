//
//  TableImportPrintView.swift
//  表格导入打印：选面单类型 → 导入 xlsx → 待打印 / 已打印
//
//  和「批量粘贴识别」的区别：表格里可能有现成单号，也可能没有。
//  - 有号的行：按首位号段反推面单类型（9 包裹 / 1 标准 / 8 电商标快），不受所选类型影响
//  - 没号的行：按导入前选的类型自动取号
//  导进来的数据单独存一个批次，不塞进「单号生成」的待生成列表
//

import SwiftUI
import UIKit
import PDFKit
import UniformTypeIdentifiers
import Combine

// MARK: - 批次数据

struct TableImportItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var row = ImportedWaybillRow()
    /// 打完的那一批会挪到「已打印」
    var printed = false
    var printedAt: Date? = nil
    var routeCode = ""
    var markDest = ""
}

final class TableImportBatchStore: ObservableObject {
    static let shared = TableImportBatchStore()

    /// 待打印和已打印共用一份数据，靠 printed 区分
    @Published var items: [TableImportItem] {
        didSet { save() }
    }

    private let key = "waybill.tableImport.v1"
    /// 批量取号/算码期间挂起存盘，不然每改一条就把整份列表编码写一次
    var suspended = false

    /// 本轮已经交给打印中枢的行 id。放在 store 而不是页面里：
    /// 客户打印中途关掉表格页，页面状态就没了，这些行永远不会被标「已打印」，下次容易重复打
    private var pendingSubmittedIds: [UUID] = []
    private var jobSink: AnyCancellable?

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([TableImportItem].self, from: data) {
            items = decoded
        } else {
            items = []
        }
        // 打印结束由 store 统一收尾，页面还在不在都能落标记
        jobSink = PrintJobCenter.shared.$running
            .receive(on: RunLoop.main)
            .sink { [weak self] running in
                guard let self = self,
                      !running,
                      !self.pendingSubmittedIds.isEmpty else { return }
                self.finishSubmitted()
            }
    }

    func resetSubmitted() {
        pendingSubmittedIds = []
    }

    func noteSubmitted(_ id: UUID) {
        pendingSubmittedIds.append(id)
    }

    private func finishSubmitted() {
        let ids = pendingSubmittedIds
        pendingSubmittedIds = []
        let failed = Self.failedNos(in: PrintJobCenter.shared.failureReport)
        // 逐条改会逐条整表编码，这里同样挂起，最后落一次
        suspended = true
        for i in items.indices where ids.contains(items[i].id) {
            let no = items[i].row.waybillNo
            if failed.isEmpty || !failed.contains(no) {
                items[i].printed = true
                items[i].printedAt = Date()
            }
        }
        suspended = false
        flush()
    }

    /// 从失败清单里抠出没打出去的单号，形如「第3张 9841242812233：连不上电脑」
    private static func failedNos(in report: String) -> Set<String> {
        var set = Set<String>()
        for line in report.split(separator: "\n") {
            guard let colon = line.lastIndex(of: "：") else { continue }
            let head = line[line.startIndex..<colon]
            guard let space = head.lastIndex(of: " ") else { continue }
            let no = String(head[head.index(after: space)...]).trimmingCharacters(in: .whitespaces)
            if !no.isEmpty && no != "(无单号)" { set.insert(no) }
        }
        return set
    }

    private func save() {
        guard !suspended else { return }
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    /// 批量结束手工落一次盘
    func flush() {
        suspended = false
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    /// 已打印的清掉，只留没打的（导入前替换用）
    func removeUnprinted() {
        items.removeAll { !$0.printed }
    }
}

// MARK: - 地址 → 分拣码缓存

/// 同一个地址的分拣码只查一次，查过的存本地
final class RouteCodeCache {
    static let shared = RouteCodeCache()

    struct Hit {
        var routeCode = ""
        var datoubi = ""
    }

    private let key = "waybill.routeCodeCache.v1"
    private var map: [String: [String]] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            map = decoded
        }
    }

    func lookup(_ addr: String) -> Hit? {
        guard let v = map[norm(addr)], v.count >= 2 else { return nil }
        var hit = Hit()
        hit.routeCode = v[0]
        hit.datoubi = v[1]
        return hit
    }

    func store(_ addr: String, routeCode: String, datoubi: String) {
        map[norm(addr)] = [routeCode, datoubi]
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func norm(_ s: String) -> String {
        s.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
    }
}

// MARK: - 取号前置条件

extension ImportedWaybillRow {
    /// 没号的行能不能自动取号：姓名、手机、省市区、详细地址都得有
    var readyForTake: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && hasValidMobile
            && !prov.isEmpty && !city.isEmpty && !county.isEmpty
            && !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - 主页面

struct TableImportPrintView: View {

    @ObservedObject private var batch = TableImportBatchStore.shared
    @ObservedObject private var store = WaybillStore.shared
    @ObservedObject private var job = PrintJobCenter.shared
    @Environment(\.presentationMode) private var presentationMode
    @AppStorage("waybill.printerHost") private var printerHost = "192.168.4.101:8787"

    /// 导入前选的面单类型，只对没号的行生效
    @State private var chosenProduct: WaybillProduct = .parcel

    @State private var busy = false
    @State private var busyText = ""
    @State private var summary: TableImportSummary?
    @State private var alertItem: AlertItem?
    @State private var sheet: SheetKind?
    /// 打印结束时正好开着行编辑/预览：失败清单先存着，关掉弹窗再弹
    @State private var pendingFailureReport = ""

    // 待打印
    @State private var pendingSelecting = false
    @State private var selectedPending: Set<UUID> = []
    @State private var showAllPending = false

    // 已打印
    @State private var printedSelecting = false
    @State private var selectedPrinted: Set<UUID> = []
    @State private var showAllPrinted = false

    @State private var deleteRequest: DeleteRequest?

    @State private var toastText: String?
    @State private var toastToken = 0

    private struct AlertItem: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    private enum SheetKind: Identifiable {
        case editor(TableImportItem)
        case preview([WaybillRecord], Int)

        var id: String {
            switch self {
            case .editor(let item): return "editor-\(item.id.uuidString)"
            case .preview(let records, let index): return "preview-\(index)-\(records.count)"
            }
        }
    }

    private struct DeleteRequest {
        let ids: [UUID]
        let printed: Bool
    }

    // MARK: 分组

    /// 地址没拆全的排最前，其余保持导入顺序（跟汇总的「X 行地址没拆全」同一个口径）
    private var pendingItems: [TableImportItem] {
        let base = batch.items.filter { !$0.printed }
        let bad = base.filter { $0.row.addressIncomplete }
        let rest = base.filter { !$0.row.addressIncomplete }
        return bad + rest
    }

    private var printedItems: [TableImportItem] {
        batch.items.filter { $0.printed }
            .sorted { ($0.printedAt ?? .distantPast) > ($1.printedAt ?? .distantPast) }
    }

    private var visiblePending: [TableImportItem] {
        if pendingSelecting || showAllPending { return pendingItems }
        return Array(pendingItems.prefix(3))
    }

    private var visiblePrinted: [TableImportItem] {
        if printedSelecting || showAllPrinted { return printedItems }
        return Array(printedItems.prefix(3))
    }

    // MARK: 页面

    var body: some View {
            List {
                importSection
                pendingSection
                printedSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("表格导入打印")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            .interactiveEdgeSwipeBack { presentationMode.wrappedValue.dismiss() }
            .onAppear { FullScreenBack.install() }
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
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
            // 打印浮条由 App 最外层统一挂着，这里不再重复挂一条
            .sheet(item: $sheet, onDismiss: { flushPendingFailure() }) { kind in
                switch kind {
                case .editor(let item):
                    TableImportEditorView(row: item.row) { updated in
                        if let idx = batch.items.firstIndex(where: { $0.id == item.id }) {
                            batch.items[idx].row = updated
                            if updated.fjCode.isEmpty {
                                // 地址改过了，旧码作废；等下次打印时按新地址再查
                                batch.items[idx].markDest = ""
                                batch.items[idx].routeCode = ""
                            } else {
                                batch.items[idx].markDest = updated.fjCode
                            }
                        }
                    }
                case .preview(let records, let index):
                    WaybillPreviewView(records: records, startIndex: index)
                }
            }
            .alert(item: $alertItem) { item in
                Alert(title: Text(item.title),
                      message: Text(item.message),
                      dismissButton: .default(Text("好")))
            }
            .overlay { deleteConfirmOverlay }
            .overlay(alignment: .bottom) { toastView }
            // 打印结束后的「已打印」标记由 TableImportBatchStore 统一收尾：
            // 页面被关掉时这边已经销毁，只有 store 还活着
            .onChange(of: job.failureReport) { report in
                guard !report.isEmpty else { return }
                // 行编辑/预览开着：弹窗上面弹 alert 会被系统吞掉，先存着等关窗
                if sheet != nil {
                    pendingFailureReport = report
                    return
                }
                alertItem = AlertItem(title: "打印失败", message: report)
                // 不清 failureReport，store 还要靠它区分哪几行真没打出去
            }
    }

    /// 关掉行编辑/预览后补弹失败清单（等关窗动画走完，不然会被系统拒掉）
    private func flushPendingFailure() {
        guard !pendingFailureReport.isEmpty else { return }
        let report = pendingFailureReport
        pendingFailureReport = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            alertItem = AlertItem(title: "打印失败", message: report)
        }
    }

    // MARK: 导入

    private var importSection: some View {
        Section {
            Button {
                // 从最顶层直接弹系统选择器，不走 sheet：包在 sheet 里点行常常没反应
                TableXLSXPicker.present { url in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        importFile(url)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    // 图标给固定槽宽，下面的「面单类型」用同样的槽宽，两行字样才能左右对齐
                    Image(systemName: "square.and.arrow.down")
                        .frame(width: 20, alignment: .center)
                    Text("导入表格")
                    if busy {
                        Spacer()
                        ProgressView().scaleEffect(0.8)
                        Text(busyText).font(.caption).foregroundColor(.secondary)
                    }
                }
            }
            .disabled(busy)

            // 面单类型：只决定没号的行取什么号
            Menu {
                ForEach(WaybillProduct.allCases) { p in
                    Button {
                        chosenProduct = p
                    } label: {
                        if chosenProduct == p {
                            Label(p.title, systemImage: "checkmark")
                        } else {
                            Text(p.title)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "shippingbox")
                        .foregroundColor(.blue)
                        .frame(width: 20, alignment: .center)
                    Text("面单类型")
                        .foregroundColor(.blue)
                    Spacer()
                    Text(chosenProduct.title)
                        .font(.footnote)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .cornerRadius(6)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .disabled(busy)

            if let s = summary {
                Text(s.text)
                    .font(.subheadline)
                    .foregroundColor(.primary)
            }
        } footer: {
            Text("面单类型只支持没单号的行；有单号的行自动识别面单类型，导入只支持xlsx格式")
        }
    }

    private func importFile(_ url: URL) {
        busy = true
        busyText = "正在读取…"
        let product = chosenProduct

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let out = try WaybillTableImporter.load(url: url, product: product)
                DispatchQueue.main.async {
                    batch.removeUnprinted()
                    batch.items.append(contentsOf: out.rows.map { TableImportItem(row: $0) })
                    summary = out.summary
                    busy = false
                    busyText = ""
                    showAllPending = false
                    pendingSelecting = false
                    selectedPending = []
                }
            } catch {
                DispatchQueue.main.async {
                    busy = false
                    busyText = ""
                    alertItem = AlertItem(title: "导入失败", message: error.localizedDescription)
                }
            }
        }
    }

    // MARK: 待打印

    private var pendingSection: some View {
        Section {
            if pendingItems.isEmpty {
                Text("还没有待打印的")
                    .font(.subheadline)
                    .foregroundColor(.primary)
            }
            ForEach(visiblePending) { item in
                pendingRow(item)
            }
        } header: {
            HStack(spacing: 10) {
                Text("待打印（\(pendingItems.count)个）")
                    .font(.headline)
                    .foregroundColor(.primary)
                    .textCase(nil)
                Spacer()
                if pendingSelecting {
                    Button("全选") { selectedPending = Set(pendingItems.map { $0.id }) }
                        .font(.caption)
                        .disabled(busy || job.running)
                    Button("取消") {
                        pendingSelecting = false
                        selectedPending = []
                    }
                    .font(.caption)
                    .disabled(busy || job.running)
                } else {
                    if pendingItems.count > 3 {
                        Button(showAllPending ? "折叠" : "展开") { showAllPending.toggle() }
                            .font(.caption)
                    }
                    Button("批量") {
                        pendingSelecting = true
                        selectedPending = []
                        showAllPending = true
                    }
                    .font(.caption)
                    .disabled(pendingItems.isEmpty || printedSelecting)
                }
            }
        }
    }

    private func pendingRow(_ item: TableImportItem) -> some View {
        Group {
            if pendingSelecting {
                pendingContent(item)
                    .contentShape(Rectangle())
                    .onTapGesture { togglePending(item) }
            } else {
                pendingContent(item)
            }
        }
        .listRowBackground(Color(UIColor.secondarySystemGroupedBackground))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !pendingSelecting && !busy && !job.running {
                Button(role: .destructive) {
                    askDelete([item.id], printed: false)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }

    private func pendingContent(_ item: TableImportItem) -> some View {
        let row = item.row
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if pendingSelecting {
                    Image(systemName: selectedPending.contains(item.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(row.readyForTake || row.hasNumber ? .blue : Color.secondary)
                }
                Text(row.name.isEmpty ? "未命名" : row.name)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if !pendingSelecting {
                    // 「不全」放在产品前面：它一出现只往左挤，产品标签和编辑按钮保持不动，
                    // 一列行才始终对得齐
                    if row.addressIncomplete {
                        // 跟汇总结算同一个条件，汇总说有 3 行这里就有 3 个红字
                        Text("不全")
                            .font(.footnote)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.red.opacity(0.12))
                            .foregroundColor(.red)
                            .cornerRadius(6)
                    }
                    productTag(row.product)
                    Button {
                        sheet = .editor(item)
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
            }
            if !row.mobile.isEmpty {
                Text(row.mobile).font(.caption).fontWeight(.semibold).foregroundColor(.primary)
            }
            if !row.printAddress.isEmpty {
                Text(row.printAddress)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if row.hasNumber {
                    Text(row.waybillNo)
                        .font(.system(.caption, design: .monospaced))
                        .fontWeight(.semibold)
                    Button {
                        UIPasteboard.general.string = row.waybillNo
                        showToast("已复制单号 \(row.waybillNo)")
                    } label: {
                        Image(systemName: "doc.on.doc").font(.caption)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("导入后取号")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                if !row.goods.isEmpty {
                    Text("内件 \(row.goods)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }

    // MARK: 已打印

    private var printedSection: some View {
        Section {
            if printedItems.isEmpty {
                Text("还没有已打印的")
                    .font(.subheadline)
                    .foregroundColor(.primary)
            }
            ForEach(visiblePrinted) { item in
                printedRow(item)
            }
        } header: {
            HStack(spacing: 10) {
                Text("已打印（\(printedItems.count)个）")
                    .font(.headline)
                    .foregroundColor(.primary)
                    .textCase(nil)
                Spacer()
                if printedSelecting {
                    Button("全选") { selectedPrinted = Set(printedItems.map { $0.id }) }
                        .font(.caption)
                    Button("取消") {
                        printedSelecting = false
                        selectedPrinted = []
                    }
                    .font(.caption)
                } else {
                    if printedItems.count > 3 {
                        Button(showAllPrinted ? "折叠" : "展开") { showAllPrinted.toggle() }
                            .font(.caption)
                    }
                    Button("批量") {
                        printedSelecting = true
                        selectedPrinted = []
                        showAllPrinted = true
                    }
                    .font(.caption)
                    .disabled(printedItems.isEmpty || pendingSelecting || job.running)
                }
            }
        }
    }

    private func printedRow(_ item: TableImportItem) -> some View {
        Group {
            if printedSelecting {
                printedContent(item)
                    .contentShape(Rectangle())
                    .onTapGesture { togglePrinted(item) }
            } else {
                printedContent(item)
            }
        }
        .listRowBackground(Color(UIColor.secondarySystemGroupedBackground))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !printedSelecting {
                Button(role: .destructive) {
                    askDelete([item.id], printed: true)
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }

    private func printedContent(_ item: TableImportItem) -> some View {
        let row = item.row
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if printedSelecting {
                    Image(systemName: selectedPrinted.contains(item.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(.blue)
                }
                Text(row.name.isEmpty ? "未命名" : row.name)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if !printedSelecting {
                    productTag(row.product)
                    Button {
                        let records = printedItems.map { record(for: $0) }
                        if let index = records.firstIndex(where: { $0.waybillNo == row.waybillNo && !row.waybillNo.isEmpty }) {
                            sheet = .preview(records, index)
                        } else if !records.isEmpty {
                            sheet = .preview(records, 0)
                        }
                    } label: {
                        commonTag("预览")
                    }
                    .buttonStyle(.plain)
                    Button {
                        let r = record(for: item)
                        var share: [Any] = []
                        if let image = WaybillRenderer.renderImage(r), let data = image.pngData() {
                            let url = FileManager.default.temporaryDirectory
                                .appendingPathComponent("面单_\(row.product.title)_\(row.waybillNo).png")
                            try? data.write(to: url)
                            share = [url]
                        }
                        if !share.isEmpty { presentSystemShare(share) }
                    } label: {
                        commonTag("导出")
                    }
                    .buttonStyle(.plain)
                }
            }
            if !row.printAddress.isEmpty {
                Text(row.printAddress)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Text(row.waybillNo)
                    .font(.system(.body, design: .monospaced))
                    .fontWeight(.semibold)
                Button {
                    UIPasteboard.general.string = row.waybillNo
                    showToast("已复制单号 \(row.waybillNo)")
                } label: {
                    Image(systemName: "doc.on.doc").font(.caption)
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.top, 2)
            if let at = item.printedAt {
                Text("打印时间 \(Self.timeText(at))")
                    .font(.caption2)
                    .foregroundColor(.primary)
            }
        }
        .padding(.vertical, 4)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static func timeText(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }

    // MARK: 小标签

    private func productTag(_ product: WaybillProduct) -> some View {
        Text(product.title)
            .font(.footnote)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.blue.opacity(0.12))
            .foregroundColor(.blue)
            .cornerRadius(6)
    }

    private func commonTag(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.blue.opacity(0.12))
            .foregroundColor(.blue)
            .cornerRadius(6)
    }

    // MARK: 底部操作条

    @ViewBuilder
    private var bottomBar: some View {
        if pendingSelecting {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        printItems(Array(selectedPending))
                    } label: {
                        barLabel(busy ? busyText : "打印选中（\(selectedPending.count)）",
                                enabled: !selectedPending.isEmpty && !busy && !job.running,
                                danger: false)
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedPending.isEmpty || busy || job.running)
                    Button {
                        askDelete(Array(selectedPending), printed: false)
                    } label: {
                        barLabel("删除选中（\(selectedPending.count)）",
                                 enabled: !selectedPending.isEmpty && !busy && !job.running,
                                 danger: true)
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedPending.isEmpty || busy || job.running)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        } else if printedSelecting {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    bottomAction("复制单号（\(selectedPrinted.count)）",
                                 enabled: !selectedPrinted.isEmpty) { copySelectedWaybills() }
                    bottomAction("导出图片（\(selectedPrinted.count)）",
                                 enabled: !selectedPrinted.isEmpty) { exportSelectedImages() }
                    bottomAction("导出 PDF（\(selectedPrinted.count)）",
                                 enabled: !selectedPrinted.isEmpty) { exportSelectedPDF() }
                    bottomAction("删除选中（\(selectedPrinted.count)）",
                                 enabled: !selectedPrinted.isEmpty, danger: true) {
                        askDelete(Array(selectedPrinted), printed: true)
                    }
                }
                Button {
                    printItems(Array(selectedPrinted))
                } label: {
                    Text("二次打印（\(selectedPrinted.count)）")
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
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    private var printEnabled: Bool {
        !selectedPrinted.isEmpty && !job.running && !busy
    }

    private func barLabel(_ title: String, enabled: Bool, danger: Bool) -> some View {
        Text(title)
            .font(.subheadline)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(enabled ? (danger ? Color.red : Color.blue) : Color(UIColor.tertiarySystemFill))
            .foregroundColor(enabled ? .white : .secondary)
            .cornerRadius(8)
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

    // MARK: 打印 / 取号

    /// 打印选中的行；已打印过的行都有单号，不会再走取号
    private func printItems(_ ids: [UUID]) {
        guard !job.running, !busy else { return }
        let targets = batch.items.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }

        // 先把肯定打不了的挑出去（缺手机、缺地址又没单号），剩下的数量一次定死：
        // 面单上「第几张/共几张」的「共几张」才不会因为中途失败而跳变
        var planned: [TableImportItem] = []
        var skippedRows: [String] = []
        for item in targets {
            let row = item.row
            if row.waybillNo.isEmpty && !row.readyForTake {
                skippedRows.append("第 \(row.sheetRow) 行：缺 \(row.missing.joined(separator: "、"))，先点「编辑」补全")
                continue
            }
            planned.append(item)
        }
        guard !planned.isEmpty else {
            alertItem = AlertItem(title: "没法打印", message: skippedRows.joined(separator: "\n"))
            return
        }

        busy = true
        busyText = "正在检查打印助手…"
        batch.suspended = true

        Task { @MainActor in
            var skipped = skippedRows
            let host = printerHost.trimmingCharacters(in: .whitespaces)
            guard await PrintJobCenter.reachable(host: host) else {
                busy = false
                busyText = ""
                batch.flush()
                alertItem = AlertItem(title: "连不上打印助手",
                                      message: "电脑上的打印助手没开，或者手机和电脑不在同一个网络。\n\n打印助手地址：\(host)")
                return
            }

            // 先开一条空队列：第一张算完就开打，其余算一张塞一张，不再等全部算完
            guard job.beginPipeline(host: host, total: planned.count) else {
                busy = false
                busyText = ""
                batch.flush()
                alertItem = AlertItem(title: "没开始打印",
                                      message: "打印助手地址是「\(host)」，不是空的才能打。先确认电脑上的打印助手开着。")
                return
            }

            batch.resetSubmitted()
            var index = 0

            for item in planned {
                // 客户中途按了停止：别继续白算码
                if !job.running { break }
                index += 1
                busyText = "正在算分拣码 \(index)/\(planned.count)（已发 \(job.done) 张）"
                var row = item.row

                if row.waybillNo.isEmpty {
                    // 取号按原版一张一张调，不并发
                    do {
                        let entry = receiver(from: row)
                        let result = try await PostalWaybillService.take(
                            product: row.product, sender: store.sender, receiver: entry)
                        row.waybillNo = result.waybillNo
                        // 接口没给码时退回这批已有的码，别把面单上的大头笔印空
                        var routeCode = result.routeCode
                        var markDest = result.markDestinationCode
                        if let i = batch.items.firstIndex(where: { $0.id == item.id }) {
                            if routeCode.isEmpty { routeCode = batch.items[i].routeCode }
                            if markDest.isEmpty { markDest = batch.items[i].markDest }
                            batch.items[i].row = row
                            if !routeCode.isEmpty { batch.items[i].routeCode = routeCode }
                            if !markDest.isEmpty {
                                batch.items[i].markDest = markDest
                                batch.items[i].row.fjCode = markDest
                            }
                        }
                        let rec = WaybillRecord(product: row.product,
                                                waybillNo: result.waybillNo,
                                                routeCode: routeCode,
                                                markDest: markDest,
                                                receiver: receiver(from: row),
                                                sender: store.sender)
                        if job.append(rec) { batch.noteSubmitted(item.id) }
                    } catch {
                        skipped.append("第 \(row.sheetRow) 行：\(error.localizedDescription)")
                    }
                    // 每 50 行落一次盘：整批算完再存的话，中途杀 App 会把已取到的真单号全丢
                    if index % 50 == 0 {
                        batch.flush()
                        batch.suspended = true
                    }
                    continue
                }

                // 已经有单号的行：只到这一刻才按地址查一次分拣码/大头笔，
                // 不打印就不往服务器传地址
                var markDest = item.markDest
                var routeCode = item.routeCode
                if markDest.isEmpty {
                    if let hit = RouteCodeCache.shared.lookup(row.address) {
                        markDest = hit.datoubi
                        routeCode = hit.routeCode
                    } else {
                        var entry = receiver(from: row)
                        if entry.waybillNo.isEmpty { entry.waybillNo = "0000000000000" }
                        if let r = try? await AmpWaybillService.queryRouteCode(
                            waybillNo: entry.waybillNo, receiver: entry, sender: store.sender),
                           !r.datoubi.isEmpty {
                            markDest = r.datoubi
                            routeCode = r.routeCode
                            RouteCodeCache.shared.store(row.address, routeCode: r.routeCode, datoubi: r.datoubi)
                        }
                        // 查不到就留空照打，不让一张卡住整条线
                    }
                    if let i = batch.items.firstIndex(where: { $0.id == item.id }) {
                        if !routeCode.isEmpty { batch.items[i].routeCode = routeCode }
                        if !markDest.isEmpty {
                            batch.items[i].markDest = markDest
                            batch.items[i].row.fjCode = markDest
                        }
                    }
                }
                let rec = WaybillRecord(product: row.product,
                                        waybillNo: row.waybillNo,
                                        routeCode: routeCode,
                                        markDest: markDest,
                                        receiver: receiver(from: row),
                                        sender: store.sender)
                if job.append(rec) { batch.noteSubmitted(item.id) }
                if index % 50 == 0 {
                    batch.flush()
                    batch.suspended = true
                }
            }

            // 码全算完了：打印队列里剩下的继续一张一张打，打完自动收尾
            busy = false
            busyText = ""
            batch.flush()
            job.closePipeline()

            pendingSelecting = false
            selectedPending = []
            printedSelecting = false
            selectedPrinted = []

            if !skipped.isEmpty {
                // 具体哪几行、什么原因，全都列出来；只说「见提示」客户找不到提示
                alertItem = AlertItem(title: "有 \(skipped.count) 行没打印",
                                      message: skipped.joined(separator: "\n"))
            }
        }
    }

    private func receiver(from row: ImportedWaybillRow) -> ReceiverEntry {
        var entry = ReceiverEntry()
        entry.name = row.name
        entry.mobile = row.mobile
        entry.prov = row.prov
        entry.city = row.city
        entry.county = row.county
        var tail = row.detail
        let unit = row.company.trimmingCharacters(in: .whitespacesAndNewlines)
        if !unit.isEmpty { tail += unit }
        entry.address = tail
        entry.skuName = row.goods      // 内件
        entry.product = row.product
        entry.waybillNo = row.waybillNo
        return entry
    }

    private func record(for item: TableImportItem) -> WaybillRecord {
        WaybillRecord(product: item.row.product,
                      waybillNo: item.row.waybillNo,
                      routeCode: item.routeCode,
                      markDest: item.markDest,
                      receiver: receiver(from: item.row),
                      sender: store.sender)
    }

    // MARK: 批量操作

    private func copySelectedWaybills() {
        let targets = printedItems.filter { selectedPrinted.contains($0.id) }
            .map { $0.row.waybillNo }
            .filter { !$0.isEmpty }
        guard !targets.isEmpty else { return }
        UIPasteboard.general.string = targets.joined(separator: "\n")
        printedSelecting = false
        selectedPrinted = []
        showAllPrinted = false
        showToast("已复制 \(targets.count) 个单号")
    }

    private func exportSelectedImages() {
        let targets = printedItems.filter { selectedPrinted.contains($0.id) }
        guard !targets.isEmpty else { return }
        var files: [(String, Data)] = []
        for item in targets {
            if let image = WaybillRenderer.renderImage(record(for: item)),
               let data = image.pngData() {
                files.append(("面单_\(item.row.product.title)_\(item.row.waybillNo).png", data))
            }
        }
        guard !files.isEmpty else {
            alertItem = AlertItem(title: "导出失败", message: "面单图片渲染失败")
            return
        }
        do {
            let stamp = Int(Date().timeIntervalSince1970)
            let zip = try makeZip(files: files, folderName: "面单图片_\(stamp)")
            printedSelecting = false
            selectedPrinted = []
            showAllPrinted = false
            presentSystemShare([zip])
        } catch {
            alertItem = AlertItem(title: "打包失败", message: error.localizedDescription)
        }
    }

    private func exportSelectedPDF() {
        let targets = printedItems.filter { selectedPrinted.contains($0.id) }
        guard !targets.isEmpty else { return }
        let doc = PDFDocument()
        for item in targets {
            guard let data = WaybillRenderer.renderPDF(record(for: item)),
                  let one = PDFDocument(data: data) else { continue }
            for index in 0..<one.pageCount {
                if let page = one.page(at: index) {
                    doc.insert(page, at: doc.pageCount)
                }
            }
        }
        guard doc.pageCount > 0 else {
            alertItem = AlertItem(title: "导出失败", message: "面单模板渲染失败")
            return
        }
        let stamp = Int(Date().timeIntervalSince1970)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("面单_PDF_\(targets.count)张_\(stamp).pdf")
        guard doc.write(to: url) else {
            alertItem = AlertItem(title: "导出失败", message: "PDF 保存失败")
            return
        }
        printedSelecting = false
        selectedPrinted = []
        showAllPrinted = false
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
            throw NSError(domain: "Waybill", code: -1, userInfo: [NSLocalizedDescriptionKey: "打包失败"])
        }
        return zipURL
    }

    // MARK: 勾选

    private func togglePending(_ item: TableImportItem) {
        guard pendingSelecting else { return }
        if selectedPending.contains(item.id) { selectedPending.remove(item.id) }
        else { selectedPending.insert(item.id) }
    }

    private func togglePrinted(_ item: TableImportItem) {
        guard printedSelecting else { return }
        if selectedPrinted.contains(item.id) { selectedPrinted.remove(item.id) }
        else { selectedPrinted.insert(item.id) }
    }

    // MARK: 删除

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
                    Text(req.printed
                         ? "要删除 \(req.ids.count) 条已打印记录吗？删除后无法恢复。"
                         : "要删除 \(req.ids.count) 条待打印数据吗？删除后无法恢复。")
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

    private func askDelete(_ ids: [UUID], printed: Bool) {
        guard !ids.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.16)) {
            deleteRequest = DeleteRequest(ids: ids, printed: printed)
        }
    }

    private func cancelDelete() {
        withAnimation(.easeOut(duration: 0.14)) { deleteRequest = nil }
    }

    private func performDelete(_ req: DeleteRequest) {
        batch.items.removeAll { req.ids.contains($0.id) }
        if req.printed {
            selectedPrinted.subtract(req.ids)
            printedSelecting = false
            if printedItems.count <= 3 { showAllPrinted = false }
        } else {
            selectedPending.subtract(req.ids)
            pendingSelecting = false
            if pendingItems.count <= 3 { showAllPending = false }
        }
        withAnimation(.easeOut(duration: 0.14)) { deleteRequest = nil }
    }

    // MARK: 提示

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
                            .fill(Color(UIColor { trait in
                                trait.userInterfaceStyle == .dark
                                    ? UIColor.secondarySystemBackground
                                    : UIColor.systemBackground
                            }))
                            .shadow(color: Color.black.opacity(0.15), radius: 10, y: 3)
                    )
                    .padding(.bottom, 90)
                    .transition(.opacity)
            }
        }
    }

    private func showToast(_ text: String) {
        toastToken += 1
        let token = toastToken
        withAnimation(.easeOut(duration: 0.18)) { toastText = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            guard token == toastToken else { return }
            withAnimation(.easeIn(duration: 0.18)) { toastText = nil }
        }
    }
}

// MARK: - 编辑：地址解析 + 改省市区

struct TableImportEditorView: View {
    @State private var row: ImportedWaybillRow
    var onSave: (ImportedWaybillRow) -> Void
    @Environment(\.presentationMode) private var presentationMode

    private let parser = WaybillAreaParser.shared

    init(row: ImportedWaybillRow, onSave: @escaping (ImportedWaybillRow) -> Void) {
        _row = State(initialValue: row)
        self.onSave = onSave
    }

    private var suggestions: [String] {
        AreaSuggester.suggest(prov: row.prov, city: row.city, detail: row.detail, limit: 6)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Text("表格第 \(row.sheetRow) 行")
                        .font(.subheadline)
                    if !row.address.isEmpty {
                        Text("地址原文：\(row.address)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Text("拆出来：省「\(row.prov.isEmpty ? "空" : row.prov)」市「\(row.city.isEmpty ? "空" : row.city)」区县「\(row.county.isEmpty ? "空" : row.county)」")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } header: {
                    HStack(spacing: 8) {
                        Text("地址解析")
                        Spacer(minLength: 6)
                        // 按真实缺项提示，别把手机问题说成地址问题
                        if row.addressIncomplete {
                            Text("该条地址不全，要正确的地址")
                                .font(.footnote)
                                .foregroundColor(.red)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        } else if row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("该条姓名不全，补齐正确姓名")
                                .font(.footnote)
                                .foregroundColor(.red)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        } else if !row.hasNumber && !row.hasValidMobile {
                            Text("该条电话不全，补齐正确电话")
                                .font(.footnote)
                                .foregroundColor(.red)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        } else if !row.hasNumber && row.county.isEmpty {
                            Text("该条区县为空，补齐正确区县")
                                .font(.footnote)
                                .foregroundColor(.red)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        } else if row.hasNumber {
                            Text("该条已有单号，按原单号打印")
                                .font(.footnote)
                                .foregroundColor(.green)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        } else {
                            Text("该条没有单号，自动获取打印")
                                .font(.footnote)
                                .foregroundColor(.red)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                }

                Section {
                    Menu {
                        ForEach(parser.provinceNames(), id: \.self) { name in
                            Button(name) {
                                row.prov = name
                                row.city = ""
                                row.county = ""
                            }
                        }
                    } label: {
                        pickerRow("省", value: row.prov)
                    }
                    Menu {
                        ForEach(parser.cityNames(province: row.prov), id: \.self) { name in
                            Button(name) {
                                row.city = name
                                row.county = ""
                            }
                        }
                    } label: {
                        pickerRow("市", value: row.city)
                    }
                    Menu {
                        ForEach(parser.countyNames(province: row.prov, city: row.city), id: \.self) { name in
                            Button(name) { row.county = name }
                        }
                    } label: {
                        pickerRow("区县", value: row.county)
                    }
                } header: {
                    Text("改省市区")
                } footer: {
                    Text("保存的时候会按你选的省市区重新拼一遍地址。区县空着的话，这条还是算「不全」，打印按钮不会给它取号。")
                }

                if !suggestions.isEmpty {
                    Section {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(suggestions, id: \.self) { name in
                                    Button {
                                        row.county = name
                                    } label: {
                                        Text(name)
                                            .font(.footnote)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(row.county == name ? Color.blue : Color.blue.opacity(0.12))
                                            .foregroundColor(row.county == name ? .white : .blue)
                                            .cornerRadius(14)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        Text("区县建议")
                    } footer: {
                        Text("地址里出现区县名的排前面，剩下的按名称排。点一下就直接填进上面的「区县」。")
                    }
                }

                Section {
                    TextField("详细地址", text: $row.detail)
                } header: {
                    Text("详细地址")
                }
            }
            .navigationTitle("编辑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        save()
                    }
                }
            }
            .navigationViewStyle(.stack)
        }
    }

    private func pickerRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value.isEmpty ? "请选择" : value)
                .foregroundColor(value.isEmpty ? .secondary : .blue)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func save() {
        var r = row
        let area = RouteCodeIndex.shared.resolve(r.prov + r.city + r.county + r.detail)
        // 省市区以手选的为准；手选空的才用自动拆出来的
        if r.prov.isEmpty { r.prov = area.prov }
        if r.city.isEmpty { r.city = area.city }
        if r.county.isEmpty { r.county = area.county }

        // 详细地址里如果又带了省市区，剪掉，免得面单上重复两遍
        var detail = r.detail
        for p in [r.prov, r.city, r.county] where !p.isEmpty {
            if detail.hasPrefix(p) { detail = String(detail.dropFirst(p.count)) }
        }
        r.detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)

        // 手改了省市区就清掉旧的分拣码，交给接口按新地址重算
        if r.prov != row.prov || r.city != row.city || r.county != row.county || r.detail != row.detail {
            r.fjCode = ""
        }

        onSave(r)
        presentationMode.wrappedValue.dismiss()
    }
}

// MARK: - 文件选择（只让选 .xlsx）

/// 直接从 key window 顶层 present，包在 SwiftUI sheet 里的 document picker 点行不触发代理
struct TableXLSXPicker {

    private static var keepAlive: Coordinator?

    static func present(onPick: @escaping (URL) -> Void) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
              let root = window.rootViewController else { return }

        var top = root
        while let presented = top.presentedViewController {
            top = presented
        }

        // 不限定成 xlsx 的 UTType：限定太窄时系统里看得见文件但点了不响应。
        // 放开成任意文件，选完再按扩展名判断，不是 xlsx 就给中文提示
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        picker.allowsMultipleSelection = false

        let coordinator = Coordinator(onPick: { url in
            TableXLSXPicker.keepAlive = nil
            onPick(url)
        }, onCancel: {
            TableXLSXPicker.keepAlive = nil
        })
        TableXLSXPicker.keepAlive = coordinator
        picker.delegate = coordinator

        top.present(picker, animated: true)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: (URL) -> Void
        private let onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onPick(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
