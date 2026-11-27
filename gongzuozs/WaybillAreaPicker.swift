import SwiftUI
import UIKit

// MARK: - 省/市/区三行：每行一个整宽输入框（下拉/手动共用），级联下拉 + 手动输入兜底
// 省选完自动出市；市可以跳过，直接选全省区县（选“晋江市”会自动回填泉州市）

struct AreaPickerRow: View {
    @Binding var prov: String
    @Binding var city: String
    @Binding var county: String
    @State private var manual = false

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
                // 三行：省、市、区各占一整行，去掉左侧「省/市/区」小标签，输入框从最左开始。
                // 省最长「新疆维吾尔自治区」8 字、市 11 字，整行宽度都放得下，不会再出现 ...
                VStack(spacing: 8) {
                    manualField(text: $prov, placeholder: "省（必填）")
                    manualField(text: $city, placeholder: "市（可跳过）")
                    manualField(text: $county, placeholder: "区/县")
                }
            } else {
                VStack(spacing: 8) {
                    regionMenu(title: prov, placeholder: "省（必选择）",
                               options: parser.provinceNames()) { name in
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

    /// 手动输入框：占满整行，不加左侧标签，长地名（省 8 字 / 市 11 字）整行放得下
    private func manualField(text: Binding<String>, placeholder: String) -> some View {
        TextField(placeholder, text: text)
            .font(.system(size: 13))
            .foregroundColor(.primary)
            .multilineTextAlignment(.leading)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 36)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.primary.opacity(0.35), lineWidth: 1)
            )
            .frame(maxWidth: .infinity)
    }

    /// 下拉显示的标签：占满整行，13 号字，长地名只有极端情况才缩
    private func menuLabel(title: String, placeholder: String) -> some View {
        HStack(spacing: 3) {
            Text(title.isEmpty ? placeholder : title)
                .font(.system(size: 13))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundColor(title.isEmpty ? Color.primary.opacity(0.5) : Color.primary)
            Spacer(minLength: 0)
            Image(systemName: "chevron.down")
                .font(.system(size: 9))
                .foregroundColor(.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 36, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color.primary.opacity(0.35), lineWidth: 1)
        )
        .frame(maxWidth: .infinity)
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
