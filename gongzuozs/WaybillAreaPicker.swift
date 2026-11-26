import SwiftUI
import UIKit

// MARK: - 省/市/区一行三段：级联下拉 + 手动输入兜底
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
                Text("省 / 市 / 区").font(.caption).foregroundColor(.secondary)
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
                    TextField("省", text: $prov)
                    TextField("市", text: $city)
                    TextField("区/县", text: $county)
                }
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
            } else {
                HStack(spacing: 6) {
                    regionMenu(title: prov, placeholder: "省", options: parser.provinceNames()) { name in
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
        } label: {
            HStack(spacing: 4) {
                Text(title.isEmpty ? placeholder : title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundColor(title.isEmpty ? Color.secondary : Color.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(Color(UIColor.secondarySystemBackground))
            .cornerRadius(6)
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
        } label: {
            HStack(spacing: 4) {
                Text(county.isEmpty ? (cityEmpty ? "区/县（可跳过市）" : "区/县") : county)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundColor(county.isEmpty ? Color.secondary : Color.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(Color(UIColor.secondarySystemBackground))
            .cornerRadius(6)
        }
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
