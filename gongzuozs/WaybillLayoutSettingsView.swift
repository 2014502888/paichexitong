import SwiftUI

/// 面单排版微调页：只暴露「已验视」和「内件」这两行最常改的东西——
/// 文字、字号、加粗、位置。改完立即写进 WaybillLayoutStore，预览和打印马上生效。
struct WaybillLayoutSettingsView: View {

    // 模板原值，作为「还没改过」时的初值，也是「恢复默认」的落点
    private let yysDefaultText = "已验视"
    private let yysDefaultSize: Double = 15.79
    private let yysDefaultBold = true
    private let njDefaultSize: Double = 9.3
    private let njDefaultBold = false

    @State private var yysText = "已验视"
    @State private var yysSize: Double = 15.79
    @State private var yysBold = true
    @State private var yysDx: Double = 0
    @State private var yysDy: Double = 0

    @State private var njSize: Double = 9.3
    @State private var njBold = false
    @State private var njDx: Double = 0
    @State private var njDy: Double = 0

    @State private var resetTarget: ResetTarget?

    /// 恢复默认的目标；同一视图只挂一个 alert，避免 iOS 15 上多个 alert 互相顶掉
    private enum ResetTarget: String, Identifiable {
        case yanyanshi
        case neijian
        var id: String { rawValue }
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Text("文字")
                    Spacer(minLength: 12)
                    TextField("已验视", text: $yysText)
                        .multilineTextAlignment(.trailing)
                        .onChange(of: yysText) { _ in persistYys() }
                }
                stepperRow("字号", value: $yysSize, in: 6...40, step: 0.5, suffix: " pt")
                    .onChange(of: yysSize) { _ in persistYys() }
                Toggle("加粗", isOn: $yysBold)
                    .onChange(of: yysBold) { _ in persistYys() }
                stepperRow("左右移动", value: $yysDx, in: -50...50, step: 0.5, suffix: " mm")
                    .onChange(of: yysDx) { _ in persistYys() }
                stepperRow("上下移动", value: $yysDy, in: -50...50, step: 0.5, suffix: " mm")
                    .onChange(of: yysDy) { _ in persistYys() }
            } header: {
                Text("已验视")
            } footer: {
                Text("正数往右、往下，负数往左、往上。文字清空就不打印这一行。")
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            Section {
                stepperRow("字号", value: $njSize, in: 6...40, step: 0.5, suffix: " pt")
                    .onChange(of: njSize) { _ in persistNj() }
                Toggle("加粗", isOn: $njBold)
                    .onChange(of: njBold) { _ in persistNj() }
                stepperRow("左右移动", value: $njDx, in: -50...50, step: 0.5, suffix: " mm")
                    .onChange(of: njDx) { _ in persistNj() }
                stepperRow("上下移动", value: $njDy, in: -50...50, step: 0.5, suffix: " mm")
                    .onChange(of: njDy) { _ in persistNj() }
            } header: {
                Text("内件")
            } footer: {
                Text("内件名称的字号、加粗和位置。内件内容本身在每条运单里填。")
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            Section {
                Button("恢复默认（已验视）") { resetTarget = .yanyanshi }
                    .foregroundColor(.red)
                Button("恢复默认（内件）") { resetTarget = .neijian }
                    .foregroundColor(.red)
            } footer: {
                Text("只改这两行，其它内容一律不动；三个面单模板（电商标快 / 特快专递 / 快递包裹）同时生效。")
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))
        }
        .navigationTitle("面单排版")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { loadValues() }
        .alert(item: $resetTarget) { target in
            let label = (target == .yanyanshi) ? "已验视" : "内件"
            let name = (target == .yanyanshi)
                ? WaybillLayoutStore.yanyanshiName
                : WaybillLayoutStore.neijianName
            return Alert(title: Text("恢复默认"),
                         message: Text("把「" + label + "」恢复到模板原样？"),
                         primaryButton: .destructive(Text("恢复")) {
                             WaybillLayoutStore.shared.clear(name: name)
                             loadValues()
                         },
                         secondaryButton: .cancel(Text("取消")))
        }
    }

    // MARK: - 取值 / 存值

    private func loadValues() {
        let store = WaybillLayoutStore.shared
        store.reload()

        let yys = store.override(for: WaybillLayoutStore.yanyanshiName)
        yysText = yys?.text ?? yysDefaultText
        yysSize = yys?.fontSize ?? yysDefaultSize
        yysBold = yys?.bold ?? yysDefaultBold
        yysDx = yys?.dxMm ?? 0
        yysDy = yys?.dyMm ?? 0

        let nj = store.override(for: WaybillLayoutStore.neijianName)
        njSize = nj?.fontSize ?? njDefaultSize
        njBold = nj?.bold ?? njDefaultBold
        njDx = nj?.dxMm ?? 0
        njDy = nj?.dyMm ?? 0
    }

    private func persistYys() {
        var ov = WaybillLayoutStore.shared.override(for: WaybillLayoutStore.yanyanshiName)
            ?? WaybillElementOverride()
        ov.text = (yysText == yysDefaultText) ? nil : yysText
        ov.fontSize = (abs(yysSize - yysDefaultSize) < 0.001) ? nil : yysSize
        ov.bold = (yysBold == yysDefaultBold) ? nil : yysBold
        ov.dxMm = yysDx
        ov.dyMm = yysDy
        WaybillLayoutStore.shared.set(ov, for: WaybillLayoutStore.yanyanshiName)
    }

    private func persistNj() {
        var ov = WaybillLayoutStore.shared.override(for: WaybillLayoutStore.neijianName)
            ?? WaybillElementOverride()
        ov.fontSize = (abs(njSize - njDefaultSize) < 0.001) ? nil : njSize
        ov.bold = (njBold == njDefaultBold) ? nil : njBold
        ov.dxMm = njDx
        ov.dyMm = njDy
        WaybillLayoutStore.shared.set(ov, for: WaybillLayoutStore.neijianName)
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
