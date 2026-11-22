import SwiftUI
import UIKit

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
    @State private var toastMsg: String?
    @State private var toastError = false
    @State private var expanded: [Bool] = []

    // 长按卡片抬头进入排序模式（同一个界面，不另开页面）：全部行折叠、勾选圈临时显示蓝色「－」，
    // 每行右侧的展开/删除换成蓝色上/下箭头（第一行只能往下、最后一行只能往上），点右上角「完成」退出
    @State private var sortMode = false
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
                    // 排序模式下副标题直接换成操作提示（不另加提示条，避免遮挡或推动第一行）
                    Text(sortMode
                         ? "点每行右侧蓝色箭头上下移动，完成后点右上角「完成」"
                         : "（按配置批量创建派车单设置）")
                        .font(.system(size: 11))
                        .foregroundColor(sortMode ? blue : hintColor)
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

            // 始终在同一个页面（同一个 ScrollView）里切换，排序态不另开界面、内容不会整体跳动
            ScrollView {
                listContent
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
                                if self.toastMsg == msg { self.toastMsg = nil }
                            }
                        }
                }
            }
        )
    }

    // MARK: 列表
    private var listContent: some View {
        VStack(spacing: 0) {
            if loading {
                ProgressView().padding(.top, 120)
            } else {
                ForEach(rows.indices, id: \.self) { i in
                    rowCard(rows[i], index: i)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Color.clear.frame(height: 40)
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
                if sortMode {
                    // 排序态：展开箭头与删除按钮隐藏，换成蓝色上/下箭头（第一行只能往下、最后一行只能往上）
                    Button {
                        moveRow(index, by: -1)
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(blue)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .disabled(index == 0)
                    .opacity(index == 0 ? 0.3 : 1)
                    Button {
                        moveRow(index, by: 1)
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(blue)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .disabled(index >= rows.count - 1)
                    .opacity(index >= rows.count - 1 ? 0.3 : 1)
                } else {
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

            if showBody {
                pickRow("客户", value: r["customerName"] ?? "", hint: "选择客户") {
                    showPicker((index, "customer"))
                }
                HStack(spacing: 8) {
                    Text("件数").font(.system(size: 13)).foregroundColor(fg).frame(width: 56, alignment: .leading)
                    TextField("件数", text: Binding(
                        get: { rows.indices.contains(index) ? (rows[index]["number"] ?? "") : "" },
                        set: { newValue in
                            // 前一行被删除时 index 可能已越界：旧写法直接 rows[index] 会崩，
                            // 这里只写仍在范围内的行（编辑中删除其他行的极端场景）
                            if rows.indices.contains(index) { rows[index]["number"] = newValue }
                        }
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
                    pickRow("车型", value: r["carSpecs"] ?? "", hint: "选择") {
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

    private func pickRow(_ label: String, value: String, hint: String, action: @escaping () -> Void) -> some View {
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
    }

    /// 退出排序模式：恢复进入排序前的折叠/展开状态
    private func endSortMode() {
        sortMode = false
        if expandedBeforeSort.count == rows.count {
            expanded = expandedBeforeSort
        }
        expandedBeforeSort = []
    }

    /// 排序态：把第 idx 部上移(-1)/下移(+1)一位（数据、折叠状态、待恢复状态一起换位）
    private func moveRow(_ idx: Int, by delta: Int) {
        guard sortMode, rows.indices.contains(idx) else { return }
        let target = idx + delta
        guard rows.indices.contains(target) else { return }
        rows.swapAt(idx, target)
        if expanded.indices.contains(idx), expanded.indices.contains(target) {
            expanded.swapAt(idx, target)
        }
        if expandedBeforeSort.indices.contains(idx), expandedBeforeSort.indices.contains(target) {
            expandedBeforeSort.swapAt(idx, target)
        }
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
        default:
            return
        }
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for (name, id) in items {
            alert.addAction(UIAlertAction(title: name, style: .default) { _ in
                applyPick(target, kind: target.kind, name: name, id: id)
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert)
    }

    private func applyPick(_ target: (idx: Int, kind: String), kind: String, name: String, id: String) {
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
                var loaded = saved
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
