import Foundation

// MARK: - 省市区层级匹配（数据用包里已有的 area.json：area0 省 / area1 市 / area2 区县）
// 关键：按「省 → 地级市 → 区县」层级匹配，不是数“市”字。
// 例：福建省泉州市晋江市 → 省=福建省，市=泉州市，区=晋江市（晋江是泉州的县级市）

struct AreaMatch {
    var prov: String = ""
    var city: String = ""
    var county: String = ""
    var detail: String = ""
}

final class WaybillAreaParser {
    static let shared = WaybillAreaParser()

    private var provinces: [(name: String, code: String)] = []
    private var citiesByProv: [String: [(name: String, code: String)]] = [:]
    private var countiesByCity: [String: [(name: String, code: String)]] = [:]
    private var provByCity: [String: String] = [:]

    private init() {
        load()
    }

    private func load() {
        guard let path = Bundle.main.path(forResource: "area", ofType: "json",
                                          inDirectory: "gongzuozs_data"),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return }
        var text = String(data: data, encoding: .utf8) ?? ""
        // area.json 不是标准 JSON：键名无引号、用单引号
        text = text.replacingOccurrences(of: "area0:", with: "\"area0\":")
        text = text.replacingOccurrences(of: "area1:", with: "\"area1\":")
        text = text.replacingOccurrences(of: "area2:", with: "\"area2\":")
        text = text.replacingOccurrences(of: "'", with: "\"")
        guard let jsonData = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let area0 = json["area0"] as? [String: String],
              let area1 = json["area1"] as? [String: [[String]]],
              let area2 = json["area2"] as? [String: [[String]]] else { return }

        for (code, name) in area0 {
            provinces.append((name, code))
        }
        provinces.sort { $0.name.count > $1.name.count }

        for (provCode, cities) in area1 {
            var list: [(name: String, code: String)] = []
            for arr in cities where arr.count >= 2 {
                list.append((name: arr[0], code: arr[1]))
                provByCity[arr[1]] = area0[provCode] ?? ""
            }
            list.sort { $0.0.count > $1.0.count }
            citiesByProv[provCode] = list
        }

        for (cityCode, counties) in area2 {
            var list: [(name: String, code: String)] = []
            for arr in counties where arr.count >= 2 {
                list.append((name: arr[0], code: arr[1]))
            }
            list.sort { $0.0.count > $1.0.count }
            countiesByCity[cityCode] = list
        }
    }

    /// 去掉空格、全角空格、逗号、顿号、换行等，只留连续地址文本
    private func normalize(_ raw: String) -> String {
        var text = raw
        for ch in [" ", "　", "\t", "\n", "\r", ",", "，", "、"] {
            text = text.replacingOccurrences(of: ch, with: "")
        }
        return text
    }

    private func shortName(_ full: String) -> String {
        var s = full
        for suffix in ["特别行政区", "维吾尔自治区", "壮族自治区", "回族自治区", "自治区", "省", "市"] {
            if s.hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count))
                break
            }
        }
        return s
    }

    // MARK: - 下拉数据源（按名称拼音 A-Z 排序，菜单里看起来一致）

    func provinceNames() -> [String] {
        provinces.map { $0.name }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func cityNames(province: String) -> [String] {
        guard let pCode = provinceCode(province), let cities = citiesByProv[pCode] else { return [] }
        return cities.map { $0.name }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func countyNames(province: String, city: String) -> [String] {
        guard let pCode = provinceCode(province),
              let cCode = cityCode(provinceCode: pCode, city: city),
              let counties = countiesByCity[cCode] else { return [] }
        return counties
            .filter { $0.name != "市辖区" && $0.name != city }
            .map { $0.name }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// 市未选时列出全省区县（带所属市），选中后由调用方回填市
    func countiesInProvince(_ province: String) -> [(county: String, city: String)] {
        guard let pCode = provinceCode(province), let cities = citiesByProv[pCode] else { return [] }
        var result: [(county: String, city: String)] = []
        for c in cities.sorted(by: { $0.code < $1.code }) {
            guard let counties = countiesByCity[c.code] else { continue }
            for county in counties.sorted(by: { $0.code < $1.code })
            where county.name != "市辖区" && county.name != c.name {
                result.append((county: county.name, city: c.name))
            }
        }
        result.sort { $0.county.localizedStandardCompare($1.county) == .orderedAscending }
        return result
    }

    private func provinceCode(_ name: String) -> String? {
        provinces.first { $0.name == name }?.code
    }

    private func cityCode(provinceCode: String, city: String) -> String? {
        citiesByProv[provinceCode]?.first { $0.name == city }?.code
    }

    /// 解析地址，返回省/市/区县/详细地址。匹配不到的部分留空，交给用户手填。
    func parse(_ raw: String) -> AreaMatch {
        var text = normalize(raw)
        var result = AreaMatch()

        // 1. 省（全称优先，再试简称）
        var provCode = ""
        for p in provinces where text.hasPrefix(p.name) {
            result.prov = p.name
            provCode = p.code
            text = String(text.dropFirst(p.name.count))
            break
        }
        if provCode.isEmpty {
            for p in provinces {
                let short = shortName(p.name)
                guard !short.isEmpty else { continue }
                // 「广西省」这种把简称加「省」的写法，得把「省」一起吞掉，
                // 不然剩下的「省南宁市…」会让后面的市匹配全部失败
                if text.hasPrefix(short + "省") {
                    result.prov = p.name
                    provCode = p.code
                    text = String(text.dropFirst(short.count + 1))
                    break
                }
                if text.hasPrefix(short) {
                    result.prov = p.name
                    provCode = p.code
                    text = String(text.dropFirst(short.count))
                    break
                }
            }
        }

        // 2. 地级市（在该省下面找，取最长匹配）
        var cityCode = ""
        if !provCode.isEmpty, let cities = citiesByProv[provCode] {
            for c in cities where text.hasPrefix(c.name) {
                result.city = c.name
                cityCode = c.code
                text = String(text.dropFirst(c.name.count))
                break
            }
        }

        // 3. 地址省略了地级市（如“福建省晋江市…”）：用区县反查所属市
        if cityCode.isEmpty, !provCode.isEmpty, let cities = citiesByProv[provCode] {
            for c in cities {
                guard let counties = countiesByCity[c.code] else { continue }
                for county in counties where county.name != "市辖区" && county.name != c.name {
                    if text.hasPrefix(county.name) {
                        result.city = c.name
                        result.county = county.name
                        cityCode = c.code
                        text = String(text.dropFirst(county.name.count))
                        break
                    }
                }
                if !result.county.isEmpty { break }
            }
        }

        // 4. 省市都省略（如“泉州市晋江市…”）：直接找地级市，再反查省
        if cityCode.isEmpty {
            for (_, cities) in citiesByProv {
                for c in cities where text.hasPrefix(c.name) {
                    result.city = c.name
                    result.prov = provByCity[c.code] ?? result.prov
                    cityCode = c.code
                    text = String(text.dropFirst(c.name.count))
                    break
                }
                if !result.city.isEmpty { break }
            }
        }

        // 5. 区县（在该市下面找，跳过“市辖区”和与市同名的条目）
        if !cityCode.isEmpty, result.county.isEmpty, let counties = countiesByCity[cityCode] {
            for county in counties where county.name != "市辖区" && county.name != result.city {
                if text.hasPrefix(county.name) {
                    result.county = county.name
                    text = String(text.dropFirst(county.name.count))
                    break
                }
            }
        }

        // 6. 剩余是详细地址；去掉可能残留的省市区重名开头
        var detail = text
        for prefix in [result.prov, result.city, result.county] where !prefix.isEmpty {
            if detail.hasPrefix(prefix) {
                detail = String(detail.dropFirst(prefix.count))
            }
        }
        result.detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }
}
