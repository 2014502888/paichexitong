import SwiftUI
import UIKit

// MARK: - 省/市/区一行三段：级联下拉 + 手动输入兜底
// 省选完自动出市；市可以跳过，直接选全省区县（选“晋江市”会自动回填泉州市）

struct AreaPickerRow: View {
    @Binding var prov: String
    @Binding var city: String
    @Binding var county: String
    @State private var manual = false
    /// 手动输入框按内容实测的宽度，用来做“随内容自适应”
    @State private var provW: CGFloat = 0
    @State private var cityW: CGFloat = 0
    @State private var countyW: CGFloat = 0

    private var parser: WaybillAreaParser { WaybillAreaParser.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("省 / 市 / 区").font(.caption).foregroundColor(.primary)
                Spacer()
                Button(manual ? "下拉选择" : "手动输入") {
                    if manual {
                        if canSwitchToPicker() { manual = false }
                    } else {
                        manual = true
                    }
                }
                .font(.caption)
            }

            if manual {
                HStack(spacing: 6) {
                    manualField("省", title: "省", text: $prov, measured: $provW, baseWidth: 104)
                    manualField("市", title: "市", text: $city, measured: $cityW, baseWidth: 112)
                    manualField("区/县", title: "区/县", text: $county, measured: $countyW, baseWidth: 82)
                }
            } else {
                HStack(spacing: 6) {
                    regionMenu(title: prov, placeholder: "省（必选择）", options: parser.provinceNames()) { name in
                        prov = name
                        city = ""
                        county = ""
                    }
                    regionMenu(title: city, placeholder: "市（可跳过）",
                               options: parser.cityNames(province: prov)) { name in
                        city = name
                        county = ""
                    }
                    countyMenu()
                }
            }
        }
        .padding(.vertical, 2)
        // 手动输入 / 下拉切换时不做布局动画，避免下面内容跟着缩放跳动
        .transaction { $0.animation = nil }
        .onAppear {
            // 识别/旧数据里的地名如果不在最新区划库里，自动切手动，避免吞内容
            if !prov.isEmpty && !canSwitchToPicker() { manual = true }
        }
    }

    private func regionMenu(title: String, placeholder: String, options: [String],
                            onSelect: @escaping (String) -> Void) -> some View {
        Menu {
            Button("不选") { onSelect("") }
            ForEach(options, id: \.self) { name in
                Button(name) { onSelect(name) }
            }
            Button("不选") { onSelect("") }
        } label: {
            menuLabel(title: title, placeholder: placeholder)
        }
    }

    private func countyMenu() -> some View {
        let cityEmpty = city.isEmpty
        let options: [(county: String, city: String)] = cityEmpty
            ? parser.countiesInProvince(prov)
            : parser.countyNames(province: prov, city: city).map { (county: $0, city: city) }

        return Menu {
            Button("不选") { county = "" }
            ForEach(Array(options.enumerated()), id: \.offset) { pair in
                Button(cityEmpty ? "\(pair.element.county)（\(pair.element.city)）" : pair.element.county) {
                    county = pair.element.county
                    if cityEmpty { city = pair.element.city }
                }
            }
            Button("不选") { county = "" }
        } label: {
            menuLabel(title: county, placeholder: cityEmpty ? "区/县（可跳过市）" : "区/县")
        }
    }

    /// 手动输入框：留空时保持原来的固定宽度（占位只显示 省 / 市 / 区，不带括号提示），
    /// 有内容时按文字实际宽度自适应，短则收窄、长则到上限
    private func manualField(_ placeholder: String, title: String, text: Binding<String>,
                             measured: Binding<CGFloat>, baseWidth: CGFloat) -> some View {
        let trimmed = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let isEmpty = trimmed.isEmpty
        let width = isEmpty ? baseWidth : min(max(measured.wrappedValue, 46), baseWidth)

        return TextField(placeholder, text: text)
            .font(.system(size: 11))
            .foregroundColor(.primary)
            .multilineTextAlignment(.leading)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 7)
            .frame(width: width)
            .frame(minHeight: 36)
            .background(Color(UIColor.secondarySystemBackground))
            .cornerRadius(6)
            // 用同样的字符串量一遍宽度，有内容时才按内容收放
            .background(
                Text(isEmpty ? title : trimmed)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .fixedSize()
                    .background(
                        GeometryReader { g in
                            Color.clear
                                .onAppear { measured.wrappedValue = g.size.width + 12 }
                                .onChange(of: g.size.width) { w in measured.wrappedValue = w + 12 }
                        }
                    )
                    .hidden()
            )
    }

    /// 下拉显示的标签：单行 + 自适应宽度，长地名（如新疆维吾尔自治区）自动缩字号到 0.65 倍，
    /// 三段并排一行放得下；文字与箭头都用主色，浅色黑、深色白
    private func menuLabel(title: String, placeholder: String) -> some View {
        HStack(spacing: 3) {
            Text(title.isEmpty ? placeholder : title)
                .font(.system(size: 13))
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .foregroundColor(title.isEmpty ? Color.primary.opacity(0.5) : Color.primary)
            Image(systemName: "chevron.down")
                .font(.system(size: 9))
                .foregroundColor(.primary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .frame(minHeight: 36, alignment: .leading)
        .background(Color(UIColor.secondarySystemBackground))
        .cornerRadius(6)
    }

    /// 手动输入切回下拉前检查：标准全名才允许，匹配不到就留在手动模式
    private func canSwitchToPicker() -> Bool {
        if prov.isEmpty { return true }
        guard parser.provinceNames().contains(prov) else { return false }
        if !city.isEmpty && !parser.cityNames(province: prov).contains(city) { return false }
        if !county.isEmpty {
            if city.isEmpty {
                return parser.countiesInProvince(prov).contains { $0.county == county }
            }
            return parser.countyNames(province: prov, city: city).contains(county)
        }
        return true
    }
}
