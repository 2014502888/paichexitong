import SwiftUI
import UIKit

/// 面单排版：上面一张整面单预览，当前在调哪一块，就用蓝色虚框标在它身上。
/// 用方向键移动（一次 0.5mm），字号、加粗在下面调，恢复默认只恢复当前选中的那块。
/// 十二块可选：已验视、内件、时间、页码、产品名、大单号、右下条码、右下单号、左单号1/2、右单号1/2。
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
        /// 竖排单号可以翻转方向
        let canFlip: Bool
        /// 跟着一起动的元素（比如「收」字外头那个圆圈）
        let linked: [String]

        init(name: String, title: String, defaultText: String? = nil,
             defaultSize: Double = 12.0, defaultBold: Bool = false,
             hasFont: Bool = true, canFlip: Bool = false, linked: [String] = []) {
            self.name = name
            self.title = title
            self.defaultText = defaultText
            self.defaultSize = defaultSize
            self.defaultBold = defaultBold
            self.hasFont = hasFont
            self.canFlip = canFlip
            self.linked = linked
        }
    }

    private let targets: [Editable] = [
        Editable(name: WaybillLayoutStore.shouName, title: "收",
                 defaultSize: 11.28, linked: [WaybillLayoutStore.shouCircleName]),
        Editable(name: WaybillLayoutStore.rcvNameName, title: "收件姓名",
                 defaultSize: 9.0, defaultBold: true),
        Editable(name: WaybillLayoutStore.rcvPhoneName, title: "收件电话",
                 defaultSize: 9.0, defaultBold: true),
        Editable(name: WaybillLayoutStore.rcvAddrName, title: "收件地址",
                 defaultSize: 10.5, defaultBold: true),
        Editable(name: WaybillLayoutStore.jiName, title: "寄",
                 defaultSize: 11.28),
        Editable(name: WaybillLayoutStore.sndNameName, title: "寄件姓名",
                 defaultSize: 8.0),
        Editable(name: WaybillLayoutStore.sndPhoneName, title: "寄件电话",
                 defaultSize: 8.0),
        Editable(name: WaybillLayoutStore.sndAddrName, title: "寄件地址",
                 defaultSize: 8.0),
        Editable(name: WaybillLayoutStore.yanyanshiName, title: "已验视",
                 defaultText: "已验视", defaultSize: 15.79, defaultBold: true),
        Editable(name: WaybillLayoutStore.neijianName, title: "内件",
                 defaultSize: 9.3),
        Editable(name: WaybillLayoutStore.timeName, title: "时间",
                 defaultSize: 8.27),
        Editable(name: WaybillLayoutStore.pageName, title: "页码",
                 defaultSize: 8.27),
        Editable(name: WaybillLayoutStore.productName, title: "产品名",
                 defaultSize: 12.03),
        Editable(name: WaybillLayoutStore.bigNoName, title: "大单号",
                 defaultSize: 12.03, defaultBold: true),
        Editable(name: WaybillLayoutStore.rightBarCodeName, title: "右下条码",
                 hasFont: false),
        Editable(name: WaybillLayoutStore.rightNoName, title: "右下单号",
                 defaultSize: 8.27, defaultBold: true, canFlip: true),
        Editable(name: WaybillLayoutStore.leftNo1Name, title: "左单号1",
                 defaultSize: 7.0, canFlip: true),
        Editable(name: WaybillLayoutStore.leftNo2Name, title: "左单号2",
                 defaultSize: 7.0, canFlip: true),
        Editable(name: WaybillLayoutStore.rightNo1Name, title: "右单号1",
                 defaultSize: 7.0, canFlip: true),
        Editable(name: WaybillLayoutStore.rightNo2Name, title: "右单号2",
                 defaultSize: 7.0, canFlip: true)
    ]

    /// 当前全部的微调；字典键是模板元素名，没改过的元素不在里面
    @State private var ovs: [String: WaybillElementOverride] = [:]
    /// 自定义文字（每张面单都印）
    @State private var customs: [WaybillCustomText] = []
    @State private var previewImage: UIImage?
    @State private var selectedName: String = WaybillLayoutStore.yanyanshiName
    @State private var resetAsk: ResetAsk?
    /// 打字时的延迟重画任务
    @State private var pendingRedraw: DispatchWorkItem? = nil

    private let previewHeight: CGFloat = 430

    private struct ResetAsk: Identifiable {
        let name: String
        let title: String
        let linked: [String]
        var id: String { name }
    }

    private var current: Editable {
        targets.first(where: { $0.name == selectedName }) ?? targets[0]
    }

    var body: some View {
        List {
            // MARK: 预览（只标当前在调的这块）
            Section {
                GeometryReader { geo in
                    let imgH = min(geo.size.height, previewHeight)
                    let imgW = imgH * 76.0 / 130.0
                    ZStack {
                        if let img = previewImage {
                            Image(uiImage: img)
                                .resizable()
                                .interpolation(.none)
                                .frame(width: imgW, height: imgH)
                                .overlay(Rectangle().stroke(Color.gray.opacity(0.4), lineWidth: 0.5))
                        } else {
                            Rectangle()
                                .fill(Color.white)
                                .frame(width: imgW, height: imgH)
                                .overlay(ProgressView())
                                .overlay(Rectangle().stroke(Color.gray.opacity(0.4), lineWidth: 0.5))
                        }
                        markerBox(current, in: CGSize(width: imgW, height: imgH))
                    }
                    .frame(width: imgW, height: imgH)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
                .frame(height: previewHeight)
                .listRowInsets(EdgeInsets(top: 10, leading: 8, bottom: 6, trailing: 8))
                .listRowBackground(Color(UIColor.secondarySystemBackground))
            } header: {
                Text("预览")
            } footer: {
                Text("蓝色虚框标的就是下面正在调的那一块。改完松手，这张图会重画一遍。")
            }

            // MARK: 选谁
            Section {
                Picker("当前", selection: $selectedName) {
                    ForEach(targets, id: \.name) { t in
                        Text(t.title).tag(t.name)
                    }
                }
                .pickerStyle(.menu)
            } footer: {
                Text("点开可以换一块调，下面所有设置都跟着换到这一块。")
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            // MARK: 位置
            Section {
                HStack {
                    Text("当前偏移")
                    Spacer(minLength: 12)
                    Text(offsetText(selectedName))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }

                HStack(spacing: 14) {
                    nudgeButton("arrow.left") { nudge(selectedName, dx: -0.5, dy: 0) }
                    nudgeButton("arrow.right") { nudge(selectedName, dx: 0.5, dy: 0) }
                    nudgeButton("arrow.up") { nudge(selectedName, dx: 0, dy: -0.5) }
                    nudgeButton("arrow.down") { nudge(selectedName, dx: 0, dy: 0.5) }
                    Spacer(minLength: 8)
                    Button("归零") { applyOffset(selectedName, dx: 0, dy: 0) }
                        .buttonStyle(.bordered)
                }
            } header: {
                Text("位置")
            } footer: {
                Text("一次 0.5 毫米。正数往右往下，负数往左往上；归零是回到模板原位。")
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            // MARK: 样式（跟着选中走）
            Section {
                if current.defaultText != nil {
                    HStack {
                        Text("文字")
                        Spacer(minLength: 12)
                        TextField(current.defaultText ?? "", text: textBinding(current))
                            .multilineTextAlignment(.trailing)
                    }
                }
                if current.hasFont {
                    stepperRow("字号", value: sizeBinding(current), in: 6...40, step: 0.5, suffix: " pt")
                    Toggle("加粗", isOn: boldBinding(current))
                }
                if current.canFlip {
                    Toggle("翻转（左边看正序）", isOn: flipBinding(current))
                }
                Button("恢复默认（" + current.title + "）") {
                    resetAsk = ResetAsk(name: current.name, title: current.title, linked: current.linked)
                }
                .foregroundColor(.red)
            } header: {
                Text(current.title)
            } footer: {
                Text(footerText(current))
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))
            // MARK: 自定义文字
            Section {
                ForEach(customs) { item in
                    NavigationLink(destination: CustomTextEditView(item: item, onSave: { updated in
                        saveCustom(updated)
                    })) {
                        HStack {
                            Text(item.text.isEmpty ? "（空）" : item.text)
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
                    refreshPreview()
                }
                Button("添加一条") { addCustom() }
            } header: {
                Text("自定义文字")
            } footer: {
                Text("每张面单都印，可以加多条，左滑删除。比如「易碎」「↑↑」这种随时要出现的字或符号。")
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))
        }
        .navigationTitle("面单排版")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadValues() }
        .alert(item: $resetAsk) { ask in
            Alert(title: Text("恢复默认"),
                  message: Text("把「" + ask.title + "」恢复到模板原样？"),
                  primaryButton: .destructive(Text("恢复")) {
                      WaybillLayoutStore.shared.clear(name: ask.name)
                      for l in ask.linked {
                          WaybillLayoutStore.shared.clear(name: l)
                      }
                      loadValues()
                  },
                  secondaryButton: .cancel(Text("取消")))
        }
    }

    private func footerText(_ t: Editable) -> String {
        if t.name == WaybillLayoutStore.yanyanshiName {
            return "文字清空就不打印这一行。"
        }
        if t.name == WaybillLayoutStore.rightBarCodeName {
            return "条码只能挪位置，字号和加粗对它没有意义。"
        }
        if t.name == WaybillLayoutStore.neijianName {
            return "内件内容在每条运单里填，这里只管位置、字号、加粗。默认位置已往左收 2mm。"
        }
        return "位置、字号、加粗都只作用在这一块；三个面单模板通用。"
    }

    // MARK: - 预览上的标记

    private func markerBox(_ t: Editable, in size: CGSize) -> some View {
        let r = viewRect(t.name, in: size)
        return Rectangle()
            .stroke(Color.blue, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            .background(Color.blue.opacity(0.10))
            .frame(width: r.width, height: r.height)
            .position(x: r.midX, y: r.midY)
            .allowsHitTesting(false)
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

    // MARK: - 偏移读写

    private func offset(_ name: String) -> CGSize {
        let o = ovs[name]
        return CGSize(width: o?.dxMm ?? 0, height: o?.dyMm ?? 0)
    }

    private func applyOffset(_ name: String, dx: Double, dy: Double) {
        let nx = min(50, max(-50, dx))
        let ny = min(50, max(-50, dy))
        // 「收」字外头那个圆圈要跟着一起挪，不然字和圈会分开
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

    private func nudge(_ name: String, dx: Double, dy: Double) {
        let base = offset(name)
        applyOffset(name, dx: base.width + dx, dy: base.height + dy)
    }

    private func offsetText(_ name: String) -> String {
        let o = offset(name)
        return String(format: "右 %.1f mm / 下 %.1f mm", o.width, o.height)
    }

    private func nudgeButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 40, height: 32)
        }
        .buttonStyle(.bordered)
    }

    // MARK: - 绑定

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

    // MARK: - 自定义文字

    private func addCustom() {
        var item = WaybillCustomText()
        item.text = "自定义"
        item.xMm = 10
        item.yMm = 60
        var list = customs
        list.append(item)
        WaybillCustomTextStore.shared.setAll(list)
        customs = list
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

    // MARK: - 取值

    private func loadValues() {
        let store = WaybillLayoutStore.shared
        store.reload()
        store.migrateNeijianShiftIfNeeded()
        ovs = store.map
        WaybillCustomTextStore.shared.reload()
        customs = WaybillCustomTextStore.shared.items
        refreshPreview()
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
struct CustomTextEditView: View {

    @State private var draft: WaybillCustomText
    private let onSave: (WaybillCustomText) -> Void
    @Environment(\.presentationMode) private var presentationMode

    init(item: WaybillCustomText, onSave: @escaping (WaybillCustomText) -> Void) {
        _draft = State(initialValue: item)
        self.onSave = onSave
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Text("内容")
                    Spacer(minLength: 12)
                    TextField("自定义", text: $draft.text)
                        .multilineTextAlignment(.trailing)
                }
            } footer: {
                Text("字也行、符号也行，比如「易碎」「↑↑」。清空就不印。")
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
                Text("纸是 76×130mm，从左上角量。")
            }

            Section {
                Button("保存") {
                    onSave(draft)
                    presentationMode.wrappedValue.dismiss()
                }
            }
        }
        .navigationTitle("自定义文字")
        .navigationBarTitleDisplayMode(.inline)
    }
}
