import SwiftUI
import UIKit

// 申请配置行卡片在滚动坐标空间里的位置（长按拖动排序时用来算落点）
private struct QuickRowFrameKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] { [:] }
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

// MARK: - 快捷申请配置（对应 PaicarQuickEditActivity）

struct PaicarQuickEditView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.presentationMode) private var presentationMode

    @State private var rows: [[String: String]] = []
    @State private var customerList: [PaicarCustomer] = []
    @State private var liaisonList: [PaicarLiaison] = []
    @State private var routeList: [PaicarRoute] = []
    @State private var specList: [PaicarCarSpec] = []
    @State private var loading = true
    @State private var saved = false
    @State private var toastMsg: String?
    @State private var toastError = false
    @State private var expanded: [Bool] = []

    // 长按卡片抬头进入排序模式：排序态全部行折叠、勾选圈临时显示蓝色「－」，能按住行上下拖动；
    // 点右上角「完成」退出，并恢复进入排序前的折叠/展开状态
    @State private var sortMode = false
    @State private var dragIndex: Int? = nil
    @State private var dragOffset: CGFloat = 0
    @State private var dropTarget: Int = 0
    @State private var rowFrames: [Int: CGRect] = [:]
    @State private var expandedBeforeSort: [Bool] = []

    private var isDark: Bool { colorScheme == .dark }
    private var fg: Color { isDark ? .white : .black }
    private var pageBg: Color { isDark ? .black : .white }
    private var inputBg: Color { isDark ? .black : Color(white: 0.96) }
    private var border: Color { isDark ? Color(white: 0.33) : Color(white: 0.8) }
    private var tileBg: Color { Color(white: 0.5).opacity(isDark ? 0.12 : 0.06) }
    private var blue: Color { Color(red: 0.08, green: 0.28, blue: 0.75) }
    private var hintColor: Color { isDark ? Color(white: 0.6) : Color(white: 0.45) }

    var body: some View {
        VStack(spacing: 0) {
            // 抬头：标题+括号副标题两行，屏幕正中心绝对居中（左右按钮叠加，不参与占位）
            ZStack {
                VStack(spacing: 1) {
                    Text("申请配置")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(fg)
                    Text("（按配置批量创建派车单设置）")
                        .font(.system(size: 11))
                        .foregroundColor(hintColor)
                }
                HStack(spacing: 0) {
                    Button {
                        if sortMode { endSortMode() } else { presentationMode.wrappedValue.dismiss() }
                    } label: {
                        Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundColor(.blue).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    Spacer()
                    if sortMode {
                        // 排序态：右侧换成「完成」，退出排序并恢复原来的折叠/展开状态
                        Button("完成") { endSortMode() }
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(blue)
                            .padding(.trailing, 16)
                    } else {
                        Button("添加") { addRow() }
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(blue)
                            .padding(.trailing, 12)
                        Button("保存") { save() }
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(blue)
                            .padding(.trailing, 16)
                    }
                }
            }
            .frame(height: 56)
            .background(pageBg)

            // 排序态去掉 ScrollView：行全部折叠后高度很小，且避免与上下拖动手势抢手势
            if sortMode {
                listContent
            } else {
                ScrollView {
                    listContent
                }
            }
        }
        .background(pageBg)
        .navigationBarHidden(true)
        .interactiveEdgeSwipeBack {
            if sortMode { endSortMode() } else { presentationMode.wrappedValue.dismiss() }
        }
        .onAppear {
            if rows.isEmpty { load() }
        }
        .overlay(
            Group {
                if let msg = toastMsg {
                    PaicarToast(text: msg, dark: isDark, isError: toastError)
                        .onAppear {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                                self.toastMsg = nil
                            }
                        }
                }
            }
        )
    }

    // MARK: 列表
    private var listContent: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if loading {
                    ProgressView().padding(.top, 120)
                } else {
                    ForEach(rows.indices, id: \.self) { i in
                        rowCard(rows[i], index: i)
                            // 记录每行在 quickEditList 坐标空间里的位置，拖动时用它算落点
                            .background(
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: QuickRowFrameKey.self,
                                        value: [i: geo.frame(in: .named("quickEditList"))]
                                    )
                                }
                            )
                            .offset(y: dragIndex == i ? dragOffset : 0)
                            .zIndex(dragIndex == i ? 1 : 0)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(dragIndex == i ? blue : Color.clear, lineWidth: 2)
                            )
                    }
                    .padding(.horizontal, 16)

                    Color.clear.frame(height: 40)
                }
            }
            .coordinateSpace(name: "quickEditList")
            .onPreferenceChange(QuickRowFrameKey.self) { rowFrames = $0 }

            // 排序提示：排序态常显，拖动时显示目标落点
            if sortMode {
                Text(dragIndex != nil
                     ? "拖到第 \(min(dropTarget + 1, max(rows.count, 1))) 部位置松手"
                     : "排序模式：按住任意一行上下拖动，点右上角「完成」退出")
                    .font(.system(size: 12))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(blue))
                    .padding(.top, 8)
            }
        }
        .background(pageBg)
    }

    // MARK: 行卡片

    private func rowCard(_ r: [String: String], index: Int) -> some View {
        let enabled = r["enabled"] == "1"
        let isExpanded = expanded.indices.contains(index) ? expanded[index] : false
        // 展开/折叠不再依赖是否打钩：未打钩的行也可以手动展开查看/填写内容
        let showBody = isExpanded
        // 折叠时的汇总文字：车型 + 邮路，不加空格（如 5.3米晋江南区电商-泉州品牌安踏4），在 ViewBuilder 外拼好
        let routeName = r["routeName"] ?? ""
        let specName = specWithUnit(r["carSpecs"] ?? "")
        let foldedText = specName + routeName
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                // 排序态：勾选圈临时换成蓝色「－」（勾选数据不变），一眼看出当前处于编辑模式
                if sortMode {
                    Text("－")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(blue)
                        .frame(width: 22, height: 22)
                } else {
                    Button {
                        toggleEnabled(index)
                    } label: {
                        Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22))
                            .foregroundColor(enabled ? blue : Color(white: 0.55))
                            .frame(width: 22, height: 22)
                    }
                }
                Text("第 \(index + 1) 部")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(fg)
                if !showBody {
                    // 折叠时：中间空白显示车型 + 邮路（如 5.3米晋江南区电商-泉州品牌安踏4），车型在前不加空格
                    Text(foldedText)
                        .font(.system(size: 12))
                        .foregroundColor(hintColor)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Spacer()
                }
                if !sortMode {
                    Button {
                        toggleExpand(index)
                    } label: {
                        Image(systemName: showBody ? "chevron.up" : "chevron.down")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(hintColor)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    Button {
                        confirmDelete(index)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 15))
                            .foregroundColor(.red)
                    }
                }
            }
            .contentShape(Rectangle())
            // 长按这张卡片的抬头（「第 N 部」这一整行）→ 进入排序模式：全部折叠、勾选圈显示「－」
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.4)
                    .onEnded { _ in
                        beginSortMode(index)
                    }
            )
            // 排序模式下：按住本行即可上下拖动（只在排序态挂载，平时不影响滚动和点击）
            .overlay(
                Group {
                    if sortMode {
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 3, coordinateSpace: .named("quickEditList"))
                                    .onChanged { drag in
                                        if dragIndex == nil {
                                            dragIndex = index
                                            dragOffset = 0
                                            dropTarget = index
                                        }
                                        guard dragIndex == index else { return }
                                        dragOffset = drag.translation.height
                                        updateDropTarget()
                                    }
                                    .onEnded { _ in
                                        guard dragIndex == index else { return }
                                        finishSort()
                                    }
                            )
                    }
                }
            )

            if showBody {
                pickRow("客户", value: r["customerName"] ?? "", hint: "选择客户") {
                    showPicker((index, "customer"))
                }
                HStack(spacing: 8) {
                    Text("件数").font(.system(size: 13)).foregroundColor(fg).frame(width: 56, alignment: .leading)
                    TextField("件数", text: Binding(
                        get: { rows[index]["number"] ?? "" },
                        set: { rows[index]["number"] = $0 }
                    ))
                    .keyboardType(.numberPad)
                    .font(.system(size: 13))
                    .foregroundColor(fg)
                    .accentColor(fg)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(inputBg)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(border, lineWidth: 1))
                    pickRow("车型", value: r["carSpecs"] ?? "", hint: "选择", compact: true) {
                        showPicker((index, "spec"))
                    }
                }
                pickRow("到达时间", value: r["hour"] ?? "", hint: "选择时间") {
                    showPicker((index, "hour"))
                }
                pickRow("联系人", value: r["liaisonName"] ?? "", hint: "选择联系人") {
                    showPicker((index, "liaison"))
                }
                pickRow("邮路", value: r["routeName"] ?? "", hint: "选择邮路") {
                    showPicker((index, "route"))
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(tileBg))
        .padding(.vertical, 4)
    }

    /// 车型规格带"米"单位：服务器值若已带"米"不重复加
    private func specWithUnit(_ s: String) -> String {
        // 接口返回的车型值可能自带空格（如「5.3 米」或尾部空格），先清掉半角/全角空格再拼单位，保证显示「5.3米」
        let clean = s
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return "" }
        return clean.hasSuffix("米") ? clean : clean + "米"
    }

    private func pickRow(_ label: String, value: String, hint: String, compact: Bool = false, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 13)).foregroundColor(fg).frame(width: 56, alignment: .leading)
            Button(action: action) {
                Text(value.isEmpty ? hint + " ▼" : value)
                    .font(.system(size: 13))
                    .foregroundColor(value.isEmpty ? hintColor : fg)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(inputBg)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(border, lineWidth: 1))
            }
        }
    }

    // MARK: 长按抬头进入排序

    /// 长按卡片抬头（「第 N 部」那一整行）→ 进入排序模式：全部折叠、勾选圈显示蓝色「－」
    private func beginSortMode(_ index: Int) {
        guard !sortMode, rows.indices.contains(index) else { return }
        expandedBeforeSort = expanded
        if expanded.contains(true) {
            expanded = Array(repeating: false, count: rows.count)
        }
        sortMode = true
        dragIndex = nil
        dragOffset = 0
        dropTarget = index
    }

    /// 退出排序模式：恢复进入排序前的折叠/展开状态
    private func endSortMode() {
        sortMode = false
        dragIndex = nil
        dragOffset = 0
        dropTarget = 0
        if expandedBeforeSort.count == rows.count {
            expanded = expandedBeforeSort
        }
        expandedBeforeSort = []
    }

    /// 用被拖行中心 + 位移，和各行实测位置比较，得到插入位置（0...rows.count）
    private func updateDropTarget() {
        guard let d = dragIndex, let f = rowFrames[d] else { return }
        let y = f.midY + dragOffset
        var slot = 0
        for i in 0..<rows.count {
            guard let r = rowFrames[i] else { continue }
            if r.midY < y { slot += 1 }
        }
        dropTarget = min(max(slot, 0), rows.count)
    }

    /// 一行拖完：按落点重排（排序模式保持，可继续拖别的行；退出时再恢复折叠状态）
    private func finishSort() {
        guard let from = dragIndex else { return }
        let final = dropTarget > from ? dropTarget - 1 : dropTarget
        if final != from, rows.indices.contains(from), rows.indices.contains(final) {
            rows = moveItem(rows, from: from, to: final)
            expanded = moveItem(expanded, from: from, to: final)
            expandedBeforeSort = moveItem(expandedBeforeSort, from: from, to: final)
        }
        dragIndex = nil
        dragOffset = 0
        dropTarget = 0
    }

    /// 把 from 位置元素移动到最终下标 to（返回新数组，不依赖 SwiftUI 的 move 扩展）
    private func moveItem<T>(_ arr: [T], from: Int, to: Int) -> [T] {
        guard arr.indices.contains(from), from != to else { return arr }
        var a = arr
        let item = a.remove(at: from)
        a.insert(item, at: min(max(to, 0), a.count))
        return a
    }

    private func toggleEnabled(_ idx: Int) {
        guard !sortMode, rows.indices.contains(idx) else { return }
        rows[idx]["enabled"] = rows[idx]["enabled"] == "1" ? "0" : "1"
        // 打钩不默认展开：展开/折叠只由折叠箭头控制（用户新要求）
    }

    private func toggleExpand(_ idx: Int) {
        guard !sortMode, expanded.indices.contains(idx) else { return }
        expanded[idx].toggle()
        // 同步折叠状态到行数据，保存后持久化
        rows[idx]["expanded"] = expanded[idx] ? "1" : "0"
    }

    private func confirmDelete(_ idx: Int) {
        guard !sortMode else { return }
        let name = rows[idx]["customerName"]?.isEmpty == false ? rows[idx]["customerName"]! : "第 \(idx + 1) 部"
        let alert = UIAlertController(title: "删除该配置", message: "确认删除「\(name)」？", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { _ in
            rows.remove(at: idx)
            if expanded.indices.contains(idx) { expanded.remove(at: idx) }
        })
        present(alert)
    }

    private func addRow() {
        rows.append([
            "enabled": "1", "expanded": "1",
            "customerId": "", "customerName": "", "number": "", "carSpecs": "",
            "hour": "", "liaisonId": "", "liaisonName": "",
            "routeId": "", "routeName": "", "shipment": "0",
        ])
        expanded.append(true)
    }

    private func showPicker(_ target: (idx: Int, kind: String)) {
        let title: String
        var items: [(String, String)] = []
        var isTime = false
        switch target.kind {
        case "customer":
            title = "选择客户"
            items = customerList.map { ($0.name, $0.id) }
        case "spec":
            title = "选择车型"
            items = specList.map { ($0.specs, $0.specs) }
        case "liaison":
            title = "选择联系人"
            items = liaisonList.map { ($0.name, $0.id) }
        case "route":
            title = "选择邮路"
            items = routeList.map { ($0.name, $0.id) }
        case "hour":
            title = "到达时间"
            items = ["08:00", "10:00", "16:00", "17:00", "18:00", "19:00", "20:00", "23:00"].map { ($0, $0) }
            isTime = true
        default:
            return
        }
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for (name, id) in items {
            alert.addAction(UIAlertAction(title: name, style: .default) { _ in
                applyPick(target, kind: target.kind, name: name, id: id, isTime: isTime)
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert)
    }

    private func applyPick(_ target: (idx: Int, kind: String), kind: String, name: String, id: String, isTime: Bool) {
        let i = target.idx
        guard rows.indices.contains(i) else { return }
        switch kind {
        case "customer":
            rows[i]["customerId"] = id
            rows[i]["customerName"] = name
        case "spec":
            rows[i]["carSpecs"] = name
            if name.contains("5.3") { rows[i]["number"] = "1000" }
            else if name.contains("7.6") { rows[i]["number"] = "2500" }
            else if name.contains("9.6") { rows[i]["number"] = "3000" }
        case "liaison":
            rows[i]["liaisonId"] = id
            rows[i]["liaisonName"] = name
        case "route":
            rows[i]["routeId"] = id
            rows[i]["routeName"] = name
        case "hour":
            rows[i]["hour"] = name
        default: break
        }
    }

    private func load() {
        loading = true
        Task {
            do {
                let p = try await PaicarProfileHolder.load()
                async let c = PaicarApi.getCustomer(organId: p.organId)
                async let l = PaicarApi.getLiaison(organId: p.organId)
                async let r = PaicarApi.getRouteList(organId: p.organId)
                async let s = PaicarApi.getCarSpecs()
                let (customers, liaisons, routes, specs) = try await (c, l, r, s)
                customerList = customers.map { PaicarCustomer.fromJson($0) }
                liaisonList = liaisons.map { PaicarLiaison.fromJson($0) }
                routeList = routes.map { PaicarRoute.fromJson($0) }
                specList = specs.map { PaicarCarSpec.fromJson($0) }
                loading = false
                let saved = PaicarApi.loadQuickCars()
                var loaded = saved.isEmpty ? defaultRows() : saved
                for i in loaded.indices {
                    if (loaded[i]["customerId"] ?? "").isEmpty,
                       let cname = loaded[i]["customerName"], !cname.isEmpty,
                       let c = customerList.first(where: { $0.name == cname }) {
                        loaded[i]["customerId"] = c.id
                    }
                }
                rows = loaded
                // 折叠状态持久化：有 expanded 字段按保存的恢复（用户手动折叠/展开过）；旧数据无字段默认折叠
                expanded = loaded.map { row in
                    if let e = row["expanded"] { return e == "1" }
                    return false
                }
            } catch PaicarError.authExpired {
                loading = false
            } catch {
                loading = false
                toastMsg = (error as? PaicarError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func defaultRows() -> [[String: String]] {
        return []
    }

    private func save() {
        // 排序模式里不保存（要先点「完成」退出排序）
        if sortMode { return }
        // 校验启用行：必填项缺失则红色提示并阻止保存（未启用的行跳过）
        var incomplete: [String] = []
        for i in rows.indices {
            guard rows[i]["enabled"] == "1" else { continue }
            var missing: [String] = []
            if (rows[i]["customerName"] ?? "").isEmpty { missing.append("客户") }
            if (rows[i]["number"] ?? "").isEmpty { missing.append("件数") }
            if (rows[i]["carSpecs"] ?? "").isEmpty { missing.append("车型") }
            if (rows[i]["liaisonName"] ?? "").isEmpty { missing.append("联系人") }
            if (rows[i]["routeName"] ?? "").isEmpty { missing.append("邮路") }
            if (rows[i]["hour"] ?? "").isEmpty { missing.append("到达时间") }
            if !missing.isEmpty {
                incomplete.append("第 \(i + 1) 部缺：\(missing.joined(separator: "、"))")
            }
        }
        if !incomplete.isEmpty {
            toastError = true
            toastMsg = incomplete.joined(separator: "；")
            return
        }
        var cleaned = rows
        // 保存前同步折叠状态，重新进入时按保存的状态恢复
        for i in cleaned.indices where expanded.indices.contains(i) {
            cleaned[i]["expanded"] = expanded[i] ? "1" : "0"
        }
        for i in cleaned.indices {
            if cleaned[i]["enabled"] == "1" {
                let cname = cleaned[i]["customerName"] ?? ""
                if (cleaned[i]["customerId"] ?? "").isEmpty, !cname.isEmpty,
                   let c = customerList.first(where: { $0.name == cname }) {
                    cleaned[i]["customerId"] = c.id
                }
                let liaName = cleaned[i]["liaisonName"] ?? ""
                if let l = liaisonList.first(where: { $0.name == liaName }) {
                    cleaned[i]["liaisonId"] = l.id
                }
                let routeName = cleaned[i]["routeName"] ?? ""
                if let r = routeList.first(where: { $0.name == routeName }) {
                    cleaned[i]["routeId"] = r.id
                }
            }
        }
        PaicarApi.saveQuickCars(cleaned)
        saved = true
        toastError = false
        toastMsg = "配置已保存"
        // 保存后自动返回派车单列表页（与申请单页一致，toast 短显示跟随返回）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            presentationMode.wrappedValue.dismiss()
        }
    }

    private func present(_ alert: UIAlertController) {
        guard let host = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first?.windows.first?.rootViewController else { return }
        var top = host
        while let presented = top.presentedViewController { top = presented }
        top.present(alert, animated: true)
    }
}
