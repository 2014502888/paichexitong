import SwiftUI
import UIKit

/// 面单排版：上面一张整面单预览，点哪一块就选中哪一块，蓝色虚框标出来。
/// 选择器按面单从上到下排；位置用方向键微调（一次 0.5mm），字号、加粗在下面调。
/// 自定义文字也进同一个选择器，添加时先弹编辑页，保存后才出现。
struct WaybillLayoutSettingsView: View {

    /// 一个可调元素：模板名 + 显示名 + 模板原值（恢复默认的落点）
    private struct Editable {
        let name: String
        let title: String
        /// 非 nil 表示这块允许改文字（目前只有「已验视」）
        let defaultText: String?
        let defaultSize: Double
        let defaultBold: Bool
        /// 条码没有字号和加粗，只有位置
        let hasFont: Bool
        /// 是否显示加粗开关（「收」是黑底白字圆徽标，加粗没意义）
        let canBold: Bool
        /// 竖排单号可以翻转方向
        let canFlip: Bool
        /// 跟着一起动的元素（历史遗留，现在「收」已经是单个徽标，基本不用）
        let linked: [String]

        init(name: String, title: String, defaultText: String? = nil,
             defaultSize: Double = 12.0, defaultBold: Bool = false,
             hasFont: Bool = true, canBold: Bool = true, canFlip: Bool = false, linked: [String] = []) {
            self.name = name
            self.title = title
            self.defaultText = defaultText
            self.defaultSize = defaultSize
            self.defaultBold = defaultBold
            self.hasFont = hasFont
            self.canBold = canBold
            self.canFlip = canFlip
            self.linked = linked
        }
    }

    /// 顺序就是面单上从上到下的顺序，选择器直接照这个排。
    private let targets: [Editable] = [
        Editable(name: WaybillLayoutStore.productName, title: "产品名",
                 defaultSize: 12.03),
        Editable(name: WaybillLayoutStore.topBarCodeName, title: "大条码",
                 hasFont: false),
        Editable(name: WaybillLayoutStore.bigNoName, title: "大单号",
                 defaultSize: 12.03, defaultBold: true),
        Editable(name: WaybillLayoutStore.sorterName, title: "分拣码",
                 defaultSize: 17.5, defaultBold: true),
        Editable(name: WaybillLayoutStore.shouName, title: "收",
                 defaultSize: 11.28, canBold: false),
        Editable(name: WaybillLayoutStore.rcvNameName, title: "收件姓名",
                 defaultSize: 9.0, defaultBold: true),
        Editable(name: WaybillLayoutStore.rcvPhoneName, title: "收件电话",
                 defaultSize: 9.0, defaultBold: true),
        Editable(name: WaybillLayoutStore.rcvAddrName, title: "收件地址",
                 defaultSize: 10.5, defaultBold: true),
        Editable(name: WaybillLayoutStore.leftNo1Name, title: "左单号1",
                 defaultSize: 7.0, canFlip: true),
        Editable(name: WaybillLayoutStore.rightNo1Name, title: "右单号1",
                 defaultSize: 7.0, canFlip: true),
        Editable(name: WaybillLayoutStore.leftNo2Name, title: "左单号2",
                 defaultSize: 7.0, canFlip: true),
        Editable(name: WaybillLayoutStore.rightNo2Name, title: "右单号2",
                 defaultSize: 7.0, canFlip: true),
        Editable(name: WaybillLayoutStore.jiName, title: "寄",
                 defaultSize: 11.28),
        Editable(name: WaybillLayoutStore.sndNameName, title: "寄件姓名",
                 defaultSize: 8.0),
        Editable(name: WaybillLayoutStore.sndPhoneName, title: "寄件电话",
                 defaultSize: 8.0),
        Editable(name: WaybillLayoutStore.sndAddrName, title: "寄件地址",
                 defaultSize: 8.0),
        Editable(name: WaybillLayoutStore.rightBarCodeName, title: "右下条码",
                 hasFont: false),
        Editable(name: WaybillLayoutStore.rightNoName, title: "右下单号",
                 defaultSize: 8.27, defaultBold: true, canFlip: true),
        Editable(name: WaybillLayoutStore.neijianName, title: "内件",
                 defaultSize: 9.3),
        Editable(name: WaybillLayoutStore.yanyanshiName, title: "已验视",
                 defaultText: "已验视", defaultSize: 15.79, defaultBold: true),
        Editable(name: WaybillLayoutStore.timeName, title: "时间",
                 defaultSize: 8.27),
        Editable(name: WaybillLayoutStore.pageName, title: "页码",
                 defaultSize: 8.27)
    ]

    /// 自定义条目的选择器 tag 前缀，避免跟模板元素名撞
    private static let customPrefix = "c:"

    /// 当前选的是内置元素还是自定义条目
    private enum SlotSel {
        case builtin(Editable)
        case custom(WaybillCustomText)
    }

    /// 当前全部的微调；字典键是模板元素名，没改过的元素不在里面
    @State private var ovs: [String: WaybillElementOverride] = [:]
    /// 自定义文字（每张面单都印）
    @State private var customs: [WaybillCustomText] = []
    @State private var previewImage: UIImage?
    @State private var selectedName: String = WaybillLayoutStore.productName
    @State private var resetAsk: ResetAsk?
    /// 新增自定义时弹出的草稿
    @State private var newDraft: WaybillCustomText?
    /// 打字时的延迟重画任务
    @State private var pendingRedraw: DispatchWorkItem? = nil
    /// 内件是否打印：全局一个开关，编辑页里那个也是它
    @ObservedObject private var printOptions = WaybillPrintOptions.shared

    private let previewHeight: CGFloat = 380
    /// 固定按 76×130 的比例算宽度，不跟着容器尺寸变
    private var previewWidth: CGFloat { previewHeight * 76.0 / 130.0 }

    private struct ResetAsk: Identifiable {
        let name: String
        let title: String
        var id: String { name }
    }

    var body: some View {
        List {
            // MARK: 预览（每块整块都能点）
            Section {
                // 尺寸全用常量。之前用 GeometryReader 的 geo.size.height 算高度，
                // List 首帧测出来的高度不是 380，图片会从 0 一下跳到满尺寸，看着就是抖
                ZStack {
                    if let img = previewImage {
                        Image(uiImage: img)
                            .resizable()
                            // 这里原来用 .none（最近邻）：598px 的预览图放大到 666px 显示时，
                            // 条码和文字边缘会逐像素跳，看着像相机对焦那样闪。换平滑插值就没摩尔纹了
                            .interpolation(.high)
                            .frame(width: previewWidth, height: previewHeight)
                            .clipped()
                            .overlay(Rectangle().stroke(Color.gray.opacity(0.4), lineWidth: 0.5))
                    } else {
                        Rectangle()
                            .fill(Color.white)
                            .frame(width: previewWidth, height: previewHeight)
                            .overlay(ProgressView())
                            .overlay(Rectangle().stroke(Color.gray.opacity(0.4), lineWidth: 0.5))
                    }
                    // 每块铺一层透明热区：整块区域都能点，而且只认轻点，不拦列表滚动
                    ForEach(allTags, id: \.self) { tag in
                        tapArea(tag, in: CGSize(width: previewWidth, height: previewHeight))
                    }
                    markerBox(in: CGSize(width: previewWidth, height: previewHeight))
                }
                .frame(width: previewWidth, height: previewHeight)
                .frame(maxWidth: .infinity)
                .frame(height: previewHeight)
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                .listRowBackground(Color(UIColor.secondarySystemBackground))
            }

            // MARK: 选择 + 位置 + 样式 + 自定义（合成一块，段与段之间不再留大空隙）
            Section {
                // 选择器
                HStack(spacing: 6) {
                    Text("当前")
                    Text("此处选择参数，预览图也可点击")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 8)
                    Picker("", selection: $selectedName) {
                        ForEach(targets, id: \.name) { t in
                            Text(t.title).tag(t.name)
                        }
                        ForEach(customs) { c in
                            Text(c.text.isEmpty ? "（未命名）" : c.text)
                                .tag(WaybillLayoutSettingsView.customPrefix + c.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }

                // 位置
                HStack {
                    Text("位置")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 12)
                    Text(posText())
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                .padding(.top, 6)

                HStack(spacing: 14) {
                    nudgeButton("arrow.left") { nudge(dx: -0.5, dy: 0) }
                    nudgeButton("arrow.right") { nudge(dx: 0.5, dy: 0) }
                    nudgeButton("arrow.up") { nudge(dx: 0, dy: -0.5) }
                    nudgeButton("arrow.down") { nudge(dx: 0, dy: 0.5) }
                    Spacer(minLength: 0)
                }

                // 样式（跟着选中走）
                Text(titleOfSelection())
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .padding(.top, 6)

                if case .builtin(let t)? = slot(selectedName) {
                    if t.defaultText != nil {
                        HStack {
                            Text("文字")
                            Spacer(minLength: 12)
                            TextField(t.defaultText ?? "", text: textBinding(t))
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    if t.hasFont {
                        stepperRow("字号", value: sizeBinding(t), in: 6...40, step: 0.5, suffix: " pt")
                    }
                    if t.hasFont && t.canBold {
                        Toggle("加粗", isOn: boldBinding(t))
                    }
                    // 内件专用：全局开关，和编辑页「内件」右边那个是同一个
                    if t.name == WaybillLayoutStore.neijianName {
                        Toggle("打印内件内容", isOn: $printOptions.printNeijian)
                            .onChange(of: printOptions.printNeijian) { _ in
                                // 开关直接改全局值，不经过 update()，这里手动让预览跟着变
                                refreshPreview()
                            }
                    }
                    if t.canFlip {
                        Toggle("翻转（左边看正序）", isOn: flipBinding(t))
                    }
                    HStack(spacing: 8) {
                        Button("恢复默认（" + t.title + "）") {
                            resetAsk = ResetAsk(name: t.name, title: t.title)
                        }
                        .foregroundColor(.red)
                        Spacer(minLength: 0)
                        Text("三个面单模版通用")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    if !builtinFooter(t).isEmpty {
                        Text(builtinFooter(t))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                } else if case .custom(let c)? = slot(selectedName) {
                    HStack {
                        Text("内容")
                        Spacer(minLength: 12)
                        TextField("文字或符号", text: customTextBinding(c.id))
                            .multilineTextAlignment(.trailing)
                    }
                    stepperRow("字号", value: customSizeBinding(c.id), in: 6...40, step: 0.5, suffix: " pt")
                    Toggle("加粗", isOn: customBoldBinding(c.id))
                    Button("删除这一条") { deleteCustom(c.id) }
                        .foregroundColor(.red)
                    Text("这一条是你自己加的，位置、字号、加粗都只作用在它身上，每张面单都会印。")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                // 自定义文字
                Text("自定义文字")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .padding(.top, 6)

                ForEach(customs) { item in
                    NavigationLink(destination: CustomTextEditView(
                        item: item, isNew: false,
                        validator: { validateCustom($0) },
                        onSave: { saveCustom($0) }
                    )) {
                        HStack {
                            Text(item.text.isEmpty ? "（未命名）" : item.text)
                                .foregroundColor(.primary)
                            Spacer(minLength: 12)
                            Text(String(format: "%.1f·%.1f mm", item.xMm, item.yMm))
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
                .onDelete { idx in
                    var list = customs
                    list.remove(atOffsets: idx)
                    WaybillCustomTextStore.shared.setAll(list)
                    customs = list
                    if slot(selectedName) == nil {
                        selectedName = WaybillLayoutStore.productName
                    }
                    refreshPreview()
                }
                Button {
                    var n = WaybillCustomText()
                    n.text = ""
                    n.xMm = 10
                    n.yMm = 60
                    newDraft = n
                } label: {
                    Label("添加一条", systemImage: "plus.circle.fill")
                }
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))
        }
        .navigationTitle("面单排版")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadValues() }
        .sheet(item: $newDraft) { item in
            NavigationView {
                CustomTextEditView(item: item, isNew: true,
                                   validator: { validateCustom($0) },
                                   onSave: { saved in
                                       saveCustom(saved)
                                       selectedName = WaybillLayoutSettingsView.customPrefix + saved.id
                                   })
            }
            .navigationViewStyle(.stack)
        }
        .alert(item: $resetAsk) { ask in
            Alert(title: Text("恢复默认"),
                  message: Text("把「" + ask.title + "」恢复到模板原样？"),
                  primaryButton: .destructive(Text("恢复")) {
                      WaybillLayoutStore.shared.clear(name: ask.name)
                      loadValues()
                  },
                  secondaryButton: .cancel(Text("取消")))
        }
    }

    // MARK: - 选中项的类型判断

    private func slot(_ tag: String) -> SlotSel? {
        if tag.hasPrefix(WaybillLayoutSettingsView.customPrefix) {
            let id = String(tag.dropFirst(WaybillLayoutSettingsView.customPrefix.count))
            if let c = customs.first(where: { $0.id == id }) {
                return .custom(c)
            }
            return nil
        }
        if let t = targets.first(where: { $0.name == tag }) {
            return .builtin(t)
        }
        return nil
    }

    private func titleOfSelection() -> String {
        if case .builtin(let t)? = slot(selectedName) { return t.title }
        if case .custom? = slot(selectedName) { return "自定义" }
        return "—"
    }

    private func posText() -> String {
        if case .builtin(let t)? = slot(selectedName) {
            let o = offset(t.name)
            return String(format: "右 %.1f · 下 %.1f mm", o.width, o.height)
        }
        if case .custom(let c)? = slot(selectedName) {
            return String(format: "左 %.1f · 上 %.1f mm", c.xMm, c.yMm)
        }
        return "—"
    }

    private func builtinFooter(_ t: Editable) -> String {
        if t.name == WaybillLayoutStore.shouName {
            return "黑底圆 + 白字，圆的直径跟着字号一起变：字号调大，圆和字同步变大。加粗没意义，所以没放。"
        }
        if t.name == WaybillLayoutStore.yanyanshiName {
            return "文字清空就不打印这一行。"
        }
        if t.name == WaybillLayoutStore.rightBarCodeName || t.name == WaybillLayoutStore.topBarCodeName {
            return "条码只能挪位置，字号和加粗对它没有意义，改了也扫不出来。"
        }
        if t.name == WaybillLayoutStore.sorterName {
            return "分拣码（大头笔）是打印上去的字，字号和加粗都能调。"
        }
        if t.name == WaybillLayoutStore.neijianName {
            return "内件内容在每条运单里填，这里只管位置、字号、加粗和打不打印。默认位置已往左收 2mm。"
        }
        return ""
    }

    // MARK: - 预览上的标记与点击

    private func markerBox(in size: CGSize) -> some View {
        let r = markerRect(in: size)
        return Rectangle()
            .stroke(Color.blue, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            .background(Color.blue.opacity(0.10))
            .frame(width: r.width, height: r.height)
            .position(x: r.midX, y: r.midY)
            .allowsHitTesting(false)
    }

    private func markerRect(in size: CGSize) -> CGRect {
        if case .builtin(let t)? = slot(selectedName) {
            return viewRect(t.name, in: size)
        }
        if case .custom(let c)? = slot(selectedName) {
            return customViewRect(c, in: size)
        }
        return CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    /// 预览里所有能点的块（内置 + 自定义）
    private var allTags: [String] {
        targets.map { $0.name } + customs.map { WaybillLayoutSettingsView.customPrefix + $0.id }
    }

    /// 一块的透明点击区。只认轻点（onTapGesture），所以不会跟列表的上下滚动抢手势。
    /// 注意手势必须加在 frame 之后、position 之前：position 返回的视图会撑满父容器，
    /// 手势放它后面会让每块的热区都变成整张图，点哪都选最后一块。
    private func tapArea(_ tag: String, in size: CGSize) -> some View {
        let r = hotRect(tag, in: size)
        return Rectangle()
            .fill(Color.clear)
            .frame(width: r.width, height: r.height)
            .contentShape(Rectangle())
            .onTapGesture {
                if slot(tag) != nil {
                    selectedName = tag
                }
            }
            .position(x: r.midX, y: r.midY)
    }

    /// 热区比实际块往外扩一点（约 1mm），小字也能点中
    private func hotRect(_ tag: String, in size: CGSize) -> CGRect {
        var r: CGRect
        if tag.hasPrefix(WaybillLayoutSettingsView.customPrefix) {
            let id = String(tag.dropFirst(WaybillLayoutSettingsView.customPrefix.count))
            guard let c = customs.first(where: { $0.id == id }) else {
                return CGRect(x: 0, y: 0, width: 1, height: 1)
            }
            r = customViewRect(c, in: size)
        } else {
            r = viewRect(tag, in: size)
        }
        return r.insetBy(dx: -4, dy: -3)
    }

    /// 模板坐标 → 预览图上的矩形。模板是 300dpi 网格（76mm = 897.6 单位，130mm = 1535.4 单位）。
    private func viewRect(_ name: String, in size: CGSize) -> CGRect {
        guard let tpl = WaybillRenderer.loadTemplate(key: WaybillProduct.parcel.templateKey),
              let el = tpl.elements.first(where: { ($0.name ?? "") == name }) else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let unitPerMM = CGFloat(300.0 / 25.4)
        let gridW = CGFloat(tpl.paperWMm) / 25.4 * 300
        let gridH = CGFloat(tpl.paperHMm) / 25.4 * 300
        let off = offset(name)
        let leftUnit = CGFloat(el.left ?? 0) + CGFloat(off.width) * unitPerMM
        let topUnit = CGFloat(el.top ?? 0) + CGFloat(off.height) * unitPerMM
        let wUnit = CGFloat(el.w ?? 0)
        let hUnit = CGFloat(el.h ?? 0)
        return CGRect(x: leftUnit / gridW * size.width,
                      y: topUnit / gridH * size.height,
                      width: max(14, wUnit / gridW * size.width),
                      height: max(10, hUnit / gridH * size.height))
    }

    /// 自定义文字没有模板框，按字数和字号估一个示意框（只用来画蓝框和点选）。
    private func customViewRect(_ c: WaybillCustomText, in size: CGSize) -> CGRect {
        let unitPerMM = CGFloat(300.0 / 25.4)
        let gridW = CGFloat(76.0) * unitPerMM
        let gridH = CGFloat(130.0) * unitPerMM
        let px = CGFloat(c.fontSize) * 300.0 / 72.0
        let chars = CGFloat(max(1, c.text.count))
        let wUnit = max(px * 0.8, chars * px * 0.95)
        let hUnit = max(px * 1.3, 24)
        return CGRect(x: CGFloat(c.xMm) * unitPerMM / gridW * size.width,
                      y: CGFloat(c.yMm) * unitPerMM / gridH * size.height,
                      width: max(14, wUnit / gridW * size.width),
                      height: max(10, hUnit / gridH * size.height))
    }

    // MARK: - 偏移读写

    private func offset(_ name: String) -> CGSize {
        let o = ovs[name]
        return CGSize(width: o?.dxMm ?? 0, height: o?.dyMm ?? 0)
    }

    private func applyOffset(_ name: String, dx: Double, dy: Double) {
        let nx = min(50, max(-50, dx))
        let ny = min(50, max(-50, dy))
        var names: [String] = [name]
        if let t = targets.first(where: { $0.name == name }) {
            names.append(contentsOf: t.linked)
        }
        for n in names {
            var o = ovs[n] ?? WaybillElementOverride()
            o.dxMm = nx
            o.dyMm = ny
            ovs[n] = o
            WaybillLayoutStore.shared.set(o, for: n)
        }
        refreshPreview()
    }

    private func nudge(dx: Double, dy: Double) {
        if case .builtin(let t)? = slot(selectedName) {
            let base = offset(t.name)
            applyOffset(t.name, dx: base.width + dx, dy: base.height + dy)
            return
        }
        if case .custom(let c)? = slot(selectedName) {
            updateCustom(c.id) { item in
                item.xMm = min(76, max(0, item.xMm + dx))
                item.yMm = min(130, max(0, item.yMm + dy))
            }
        }
    }

    private func nudgeButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 40, height: 32)
        }
        .buttonStyle(.bordered)
    }

    // MARK: - 内置元素的绑定

    private func textBinding(_ t: Editable) -> Binding<String> {
        Binding(get: { ovs[t.name]?.text ?? (t.defaultText ?? "") },
                set: { v in
                    update(t.name, debounced: true) { ov in
                        ov.text = (v == (t.defaultText ?? "")) ? nil : v
                    }
                })
    }

    private func sizeBinding(_ t: Editable) -> Binding<Double> {
        Binding(get: { ovs[t.name]?.fontSize ?? t.defaultSize },
                set: { v in
                    update(t.name) { ov in
                        ov.fontSize = (abs(v - t.defaultSize) < 0.001) ? nil : v
                    }
                })
    }

    private func boldBinding(_ t: Editable) -> Binding<Bool> {
        Binding(get: { ovs[t.name]?.bold ?? t.defaultBold },
                set: { v in
                    update(t.name) { ov in
                        ov.bold = (v == t.defaultBold) ? nil : v
                    }
                })
    }

    private func flipBinding(_ t: Editable) -> Binding<Bool> {
        Binding(get: { ovs[t.name]?.flip ?? false },
                set: { v in
                    update(t.name) { ov in
                        ov.flip = v ? true : nil
                    }
                })
    }

    private func update(_ name: String, debounced: Bool = false,
                        _ mutate: (inout WaybillElementOverride) -> Void) {
        var o = ovs[name] ?? WaybillElementOverride()
        mutate(&o)
        ovs[name] = o
        WaybillLayoutStore.shared.set(o, for: name)
        if debounced {
            // 打字时不要每敲一个字就重画整张面单，停手 0.3 秒再画
            pendingRedraw?.cancel()
            let item = DispatchWorkItem { self.refreshPreview() }
            pendingRedraw = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
        } else {
            refreshPreview()
        }
    }

    // MARK: - 自定义文字的绑定

    private func customTextBinding(_ id: String) -> Binding<String> {
        Binding(get: { self.customs.first(where: { $0.id == id })?.text ?? "" },
                set: { v in
                    self.updateCustom(id, debounced: true) { $0.text = v }
                })
    }

    private func customSizeBinding(_ id: String) -> Binding<Double> {
        Binding(get: { self.customs.first(where: { $0.id == id })?.fontSize ?? 10.0 },
                set: { v in
                    self.updateCustom(id) { $0.fontSize = v }
                })
    }

    private func customBoldBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { self.customs.first(where: { $0.id == id })?.bold ?? false },
                set: { v in
                    self.updateCustom(id) { $0.bold = v }
                })
    }

    private func updateCustom(_ id: String, debounced: Bool = false,
                              _ mutate: (inout WaybillCustomText) -> Void) {
        guard var c = customs.first(where: { $0.id == id }) else { return }
        mutate(&c)
        var list = customs
        if let i = list.firstIndex(where: { $0.id == id }) {
            list[i] = c
        }
        WaybillCustomTextStore.shared.setAll(list)
        customs = list
        if debounced {
            pendingRedraw?.cancel()
            let item = DispatchWorkItem { self.refreshPreview() }
            pendingRedraw = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
        } else {
            refreshPreview()
        }
    }

    private func deleteCustom(_ id: String) {
        var list = customs
        list.removeAll { $0.id == id }
        WaybillCustomTextStore.shared.setAll(list)
        customs = list
        if slot(selectedName) == nil {
            selectedName = WaybillLayoutStore.productName
        }
        refreshPreview()
    }

    private func saveCustom(_ item: WaybillCustomText) {
        var list = customs
        if let i = list.firstIndex(where: { $0.id == item.id }) {
            list[i] = item
        } else {
            list.append(item)
        }
        WaybillCustomTextStore.shared.setAll(list)
        customs = list
        refreshPreview()
    }

    /// 名字不能跟内置的重名，也不能跟另一条自定义重名，否则选择器里分不清。
    private func validateCustom(_ c: WaybillCustomText) -> String? {
        let t = c.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty {
            return "内容不能是空的。"
        }
        let reserved = targets.map { $0.title } + ["自定义"]
        if reserved.contains(t) {
            return "「" + t + "」是内置的名字，换一个，不然在选择器里分不清。"
        }
        let dup = customs.contains {
            $0.id != c.id && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == t
        }
        if dup {
            return "已经有一条叫「" + t + "」的自定义了，换一个名字。"
        }
        return nil
    }

    // MARK: - 取值

    private func loadValues() {
        let store = WaybillLayoutStore.shared
        store.reload()
        store.migrateNeijianShiftIfNeeded()
        ovs = store.map
        WaybillCustomTextStore.shared.reload()
        customs = WaybillCustomTextStore.shared.items
        if slot(selectedName) == nil {
            selectedName = WaybillLayoutStore.productName
        }
        // 首帧先让列表把布局落稳，再画 200dpi 的图：同步渲染会卡住第一帧，
        // 表现出来就是刚进页面预览抖一下
        DispatchQueue.main.async { self.refreshPreview() }
    }

    // MARK: - 预览渲染

    /// 用一条样例运单渲染整张面单（200dpi，够看清位置又不至于太重）。
    private func refreshPreview() {
        previewImage = WaybillRenderer.renderImage(sampleRecord(), index: 1, total: 1, renderDpi: 200)
    }

    private func sampleRecord() -> WaybillRecord {
        var r = WaybillRecord()
        r.product = .parcel
        r.waybillNo = "9841242812233"
        r.routeCode = "152-152-A33-PDD"
        r.markDest = "152-152-A33-PDD"

        var rc = ReceiverEntry()
        rc.name = "杨帆"
        rc.mobile = "13800138000"
        rc.prov = "福建省"
        rc.city = "泉州市"
        rc.county = "晋江市"
        rc.address = "陈埭镇洋埭村双龙路 88 号 3 栋 502 室"
        // 内件用重复的「内件」两个字铺满，纯粹看换行和字号合不合适，不写真实品名
        rc.skuName = String(repeating: "内件", count: 20)
        rc.product = .parcel
        r.receiver = rc

        var sd = SenderProfile()
        sd.name = "李秀美"
        sd.mobile = "13900139000"
        sd.prov = "福建省"
        sd.city = "泉州市"
        sd.county = "晋江市"
        sd.address = "陈埭镇湖中村工业区 12 号"
        r.sender = sd

        return r
    }

    // MARK: - 行

    private func stepperRow(_ title: String, value: Binding<Double>,
                            in range: ClosedRange<Double>, step: Double,
                            suffix: String) -> some View {
        Stepper(value: value, in: range, step: step) {
            HStack {
                Text(title)
                Spacer(minLength: 12)
                Text(String(format: "%.1f", value.wrappedValue) + suffix)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
        }
    }
}

/// 单条自定义文字的编辑页：内容、字号、加粗、距左边、距顶部。
/// 新增时从「添加一条」弹出来，保存前先过 validator（撞名就不让存）。
struct CustomTextEditView: View {

    @State private var draft: WaybillCustomText
    @State private var errText: String = ""
    @State private var showErr: Bool = false
    private let isNew: Bool
    private let validator: (WaybillCustomText) -> String?
    private let onSave: (WaybillCustomText) -> Void
    @Environment(\.presentationMode) private var presentationMode

    init(item: WaybillCustomText, isNew: Bool,
         validator: @escaping (WaybillCustomText) -> String?,
         onSave: @escaping (WaybillCustomText) -> Void) {
        _draft = State(initialValue: item)
        self.isNew = isNew
        self.validator = validator
        self.onSave = onSave
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Text("内容")
                    Spacer(minLength: 12)
                    TextField("文字或符号", text: $draft.text)
                        .multilineTextAlignment(.trailing)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
            } footer: {
                Text("字也行、符号也行，比如「易碎」「↑↑」。不能跟内置元素重名。")
            }

            Section {
                Stepper(value: $draft.fontSize, in: 6...40, step: 0.5) {
                    HStack {
                        Text("字号")
                        Spacer(minLength: 12)
                        Text(String(format: "%.1f pt", draft.fontSize))
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                }
                Toggle("加粗", isOn: $draft.bold)
            }

            Section {
                Stepper(value: $draft.xMm, in: 0...76, step: 0.5) {
                    HStack {
                        Text("距左边")
                        Spacer(minLength: 12)
                        Text(String(format: "%.1f mm", draft.xMm))
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                }
                Stepper(value: $draft.yMm, in: 0...130, step: 0.5) {
                    HStack {
                        Text("距顶部")
                        Spacer(minLength: 12)
                        Text(String(format: "%.1f mm", draft.yMm))
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                }
            } footer: {
                Text("纸是 76×130mm，从左上角量。保存后还能在上面用方向键微调。")
            }

            Section {
                Button(isNew ? "保存并加到选择器" : "保存") { trySave() }
                    .foregroundColor(.accentColor)
            }
        }
        .navigationTitle(isNew ? "新增自定义文字" : "编辑自定义文字")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarItems(
            leading: Button("取消") { presentationMode.wrappedValue.dismiss() },
            trailing: Button("保存") { trySave() }
        )
        .alert(isPresented: $showErr) {
            Alert(title: Text("保存不了"),
                  message: Text(errText),
                  dismissButton: .default(Text("知道了")))
        }
    }

    private func trySave() {
        var d = draft
        d.text = d.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let e = validator(d) {
            errText = e
            showErr = true
            return
        }
        onSave(d)
        presentationMode.wrappedValue.dismiss()
    }
}
