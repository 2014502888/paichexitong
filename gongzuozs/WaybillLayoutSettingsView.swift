import SwiftUI
import UIKit

/// 面单排版微调页：上面一张面单预览，点任意一个虚线框就能拖动位置，松手立即生效。
/// 可调的四块：「已验视」「内件」「打印时间」「第N/M」。
/// 字号、加粗、已验视的文字放在下面设置项里，每块都能单独恢复默认。
struct WaybillLayoutSettingsView: View {

    /// 一个可调元素：模板名 + 显示名 + 模板原值（恢复默认的落点）
    private struct Editable {
        let name: String
        let title: String
        /// 非 nil 表示这块允许改文字（目前只有「已验视」）
        let defaultText: String?
        let defaultSize: Double
        let defaultBold: Bool
    }

    private let targets: [Editable] = [
        Editable(name: WaybillLayoutStore.yanyanshiName, title: "已验视",
                 defaultText: "已验视", defaultSize: 15.79, defaultBold: true),
        Editable(name: WaybillLayoutStore.neijianName, title: "内件",
                 defaultText: nil, defaultSize: 9.3, defaultBold: false),
        Editable(name: WaybillLayoutStore.timeName, title: "时间",
                 defaultText: nil, defaultSize: 8.27, defaultBold: false),
        Editable(name: WaybillLayoutStore.pageName, title: "页码",
                 defaultText: nil, defaultSize: 8.27, defaultBold: false)
    ]

    /// 当前全部的微调；字典键是模板元素名，没改过的元素不在里面
    @State private var ovs: [String: WaybillElementOverride] = [:]
    @State private var previewImage: UIImage?
    @State private var selectedName: String = WaybillLayoutStore.yanyanshiName
    @State private var draggingName: String? = nil
    /// 拖动中的临时偏移，单位毫米
    @State private var dragMM: CGSize = .zero
    @State private var resetAsk: ResetAsk?
    /// 打字时的延迟重画任务
    @State private var pendingRedraw: DispatchWorkItem? = nil

    private let previewHeight: CGFloat = 430

    private struct ResetAsk: Identifiable {
        let name: String
        let title: String
        var id: String { name }
    }

    var body: some View {
        List {
            // MARK: 预览 + 拖动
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
                        ForEach(targets, id: \.name) { t in
                            overlayBox(t, in: CGSize(width: imgW, height: imgH))
                        }
                    }
                    .frame(width: imgW, height: imgH)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
                .frame(height: previewHeight)
                .listRowInsets(EdgeInsets(top: 10, leading: 8, bottom: 6, trailing: 8))
                .listRowBackground(Color(UIColor.secondarySystemBackground))
            } header: {
                Text("点框拖动位置")
            } footer: {
                Text("四个虚线框分别是「已验视」「内件」「时间」「第N/M」的位置。点一下选中，按住直接拖，松手立刻生效；拖动时字不跟着走，松手后整张重画，以重画后的为准。")
            }

            // MARK: 选中的是谁 + 方向微调
            Section {
                Picker("", selection: $selectedName) {
                    ForEach(targets, id: \.name) { t in
                        Text(t.title).tag(t.name)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: selectedName) { _ in
                    draggingName = nil
                    dragMM = .zero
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

                HStack {
                    Text("当前偏移")
                    Spacer(minLength: 12)
                    Text(offsetText(selectedName))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            } header: {
                Text("微调")
            } footer: {
                Text("方向键一次 0.5 毫米，手机上拖不准就用它。正数往右往下。")
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            // MARK: 四块的字号 / 加粗 / 文字
            ForEach(targets, id: \.name) { t in
                Section {
                    if let dt = t.defaultText {
                        HStack {
                            Text("文字")
                            Spacer(minLength: 12)
                            TextField(dt, text: textBinding(t))
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    stepperRow("字号", value: sizeBinding(t), in: 6...40, step: 0.5, suffix: " pt")
                    Toggle("加粗", isOn: boldBinding(t))
                    Button("恢复默认（" + t.title + "）") {
                        resetAsk = ResetAsk(name: t.name, title: t.title)
                    }
                    .foregroundColor(.red)
                } header: {
                    Text(t.title)
                } footer: {
                    Text(footerText(t))
                }
                .listRowBackground(Color(UIColor.tertiarySystemBackground))
            }
        }
        .navigationTitle("面单排版")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadValues() }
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

    private func footerText(_ t: Editable) -> String {
        if t.name == WaybillLayoutStore.yanyanshiName {
            return "文字清空就不打印这一行。位置在预览里拖。"
        }
        if t.name == WaybillLayoutStore.neijianName {
            return "内件名称的字号、加粗；内容在每条运单里填。位置默认已经往左收 2mm，要再调就在预览里拖。"
        }
        if t.name == WaybillLayoutStore.timeName {
            return "打印时间默认从离左边 12.81mm 起，跟内件左对齐；要挪就在预览里拖。"
        }
        return "「第N/M个」的字号、加粗和位置，三模板通用。"
    }

    // MARK: - 预览上那几个框

    private func overlayBox(_ t: Editable, in size: CGSize) -> some View {
        let extra: CGSize = (draggingName == t.name) ? dragMM : .zero
        let r = viewRect(t.name, in: size, extra: extra)
        let on = (selectedName == t.name)
        let stroke = on ? StrokeStyle(lineWidth: 2.0) : StrokeStyle(lineWidth: 1.0, dash: [5, 3])
        return Rectangle()
            .stroke(on ? Color.blue : Color.blue.opacity(0.55), style: stroke)
            .background(on ? Color.blue.opacity(0.13) : Color.blue.opacity(0.045))
            .frame(width: r.width, height: r.height)
            .position(x: r.midX, y: r.midY)
            .contentShape(Rectangle())
            .onTapGesture { selectedName = t.name }
            .gesture(dragGesture(t.name, in: size))
    }

    /// 模板坐标 → 预览图上的矩形。模板是 300dpi 网格（76mm = 897.6 单位，130mm = 1535.4 单位）。
    private func viewRect(_ name: String, in size: CGSize, extra: CGSize) -> CGRect {
        guard let tpl = WaybillRenderer.loadTemplate(key: WaybillProduct.parcel.templateKey),
              let el = tpl.elements.first(where: { ($0.name ?? "") == name }) else {
            return CGRect(x: 0, y: 0, width: 0, height: 0)
        }
        let unitPerMM = CGFloat(300.0 / 25.4)
        let gridW = CGFloat(tpl.paperWMm) / 25.4 * 300
        let gridH = CGFloat(tpl.paperHMm) / 25.4 * 300
        let off = offset(name)
        let leftUnit = CGFloat(el.left ?? 0) + CGFloat(off.width + extra.width) * unitPerMM
        let topUnit = CGFloat(el.top ?? 0) + CGFloat(off.height + extra.height) * unitPerMM
        let wUnit = CGFloat(el.w ?? 0)
        let hUnit = CGFloat(el.h ?? 0)
        return CGRect(x: leftUnit / gridW * size.width,
                      y: topUnit / gridH * size.height,
                      width: max(18, wUnit / gridW * size.width),
                      height: max(16, hUnit / gridH * size.height))
    }

    private func dragGesture(_ name: String, in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { g in
                draggingName = name
                selectedName = name
                dragMM = CGSize(width: g.translation.width / max(1, size.width) * 76,
                                height: g.translation.height / max(1, size.height) * 130)
            }
            .onEnded { g in
                let base = offset(name)
                let mmX = g.translation.width / max(1, size.width) * 76
                let mmY = g.translation.height / max(1, size.height) * 130
                draggingName = nil
                dragMM = .zero
                applyOffset(name, dx: base.width + mmX, dy: base.height + mmY)
            }
    }

    // MARK: - 偏移读写

    private func offset(_ name: String) -> CGSize {
        let o = ovs[name]
        return CGSize(width: o?.dxMm ?? 0, height: o?.dyMm ?? 0)
    }

    private func applyOffset(_ name: String, dx: Double, dy: Double) {
        let nx = min(50, max(-50, dx))
        let ny = min(50, max(-50, dy))
        update(name) { ov in
            ov.dxMm = nx
            ov.dyMm = ny
        }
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

    // MARK: - 取值 / 存值

    private func loadValues() {
        let store = WaybillLayoutStore.shared
        store.reload()
        store.migrateNeijianShiftIfNeeded()
        ovs = store.map
        draggingName = nil
        dragMM = .zero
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
        rc.skuName = "好有趣薯片原味 70g×12 包 呀土豆烤肉味 104g×8 包"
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
