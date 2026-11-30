//
//  RouteCodeIndex.swift
//  地址识别 + 分拣码，移植自 yzjddy 的 Sysdata.db（DZK 地址库 / FJMB 分拣码表）
//
//  和原来 WaybillAreaParser 的区别：
//  原解析要求地址「从头开始逐级前缀匹配」，写成「广西南宁」或者省市区之间少个字就拆不出来；
//  yzjddy 的做法是「地址串里包含省/市/区县的名字就认」，而且只认到市也能出分拣码
//  （FJMB 里区县是 * 的行就是全该市通用的）。这里照这套来。
//

import Foundation

struct RouteCodeMatch {
    var prov = ""
    var city = ""
    var county = ""
    var detail = ""
    /// 快递包裹分拣码，如「060辽K」
    var kbCode = ""
    /// EMS 分拣码
    var emsCode = ""
    /// 1=只认出省，2=到市，3=到区县
    var level = 0
}

final class RouteCodeIndex {

    static let shared = RouteCodeIndex()

    private struct Pack: Decodable {
        let areas: [[String]]
        let fjmb: [[String]]
    }

    private var provList: [(full: String, short: String)] = []
    private var cityList: [String: [(full: String, short: String)]] = [:]
    private var countyList: [String: [(full: String, short: String)]] = [:]
    private var fjMap: [String: (kb: String, ems: String)] = [:]

    private init() { load() }

    private func load() {
        guard let url = Bundle.main.url(forResource: "route_fj", withExtension: "json",
                                        subdirectory: "gongzuozs_data"),
              let data = try? Data(contentsOf: url),
              let pack = try? JSONDecoder().decode(Pack.self, from: data) else { return }

        for row in pack.areas where row.count >= 6 {
            let p = row[0], c = row[1], d = row[2]
            let ps = row[3], cs = row[4], ds = row[5]

            if !p.isEmpty, !provList.contains(where: { $0.full == p }) {
                provList.append((p, ps))
            }
            if !p.isEmpty, !c.isEmpty {
                var list = cityList[p] ?? []
                if !list.contains(where: { $0.full == c }) {
                    list.append((c, cs))
                    cityList[p] = list
                }
            }
            if !p.isEmpty, !c.isEmpty, !d.isEmpty, d != "*" {
                let key = p + "|" + c
                var list = countyList[key] ?? []
                if !list.contains(where: { $0.full == d }) {
                    list.append((d, ds))
                    countyList[key] = list
                }
            }
        }
        // 长名优先，避免「河北」优先命中「河北区」这类短名
        provList.sort { $0.full.count > $1.full.count }

        // 分拣码表的省字段有的写全称有的写简称（「内蒙古」/「内蒙古自治区」），先建好对照
        var provByShort: [String: String] = [:]
        for p in provList {
            provByShort[p.full] = p.full
            if !p.short.isEmpty { provByShort[p.short] = p.full }
        }

        for row in pack.fjmb where row.count >= 5 {
            let p = provByShort[row[0]] ?? row[0]
            fjMap[p + "|" + row[1] + "|" + row[2]] = (kb: row[3], ems: row[4])
        }
    }

    // MARK: 识别

    func resolve(_ raw: String) -> RouteCodeMatch {
        var m = RouteCodeMatch()
        var text = normalize(raw)
        guard !text.isEmpty else { return m }

        // 1. 省：先在整串里找全称，再退到简称
        var provFull = ""
        var provHit = ""
        for p in provList where !p.full.isEmpty {
            if text.contains(p.full) {
                provFull = p.full
                provHit = p.full
                break
            }
        }
        if provFull.isEmpty {
            for p in provList where p.short.count >= 2 {
                if text.contains(p.short) {
                    provFull = p.full
                    provHit = p.short
                    break
                }
            }
        }
        if !provHit.isEmpty, let r = text.range(of: provHit) {
            text.removeSubrange(r)
        }
        m.prov = provFull
        if !provFull.isEmpty { m.level = 1 }

        // 2. 市：在该省的城市里找
        var cityFull = ""
        var cityHit = ""
        /// 省市都没单独写、靠区县反查出来的那个区县
        var preCounty = ""
        if !provFull.isEmpty, let cities = cityList[provFull] {
            for c in cities where !c.full.isEmpty {
                if text.contains(c.full) {
                    cityFull = c.full
                    cityHit = c.full
                    break
                }
            }
            if cityFull.isEmpty {
                for c in cities where c.short.count >= 2 {
                    if text.contains(c.short) {
                        cityFull = c.full
                        cityHit = c.short
                        break
                    }
                }
            }
            // 直辖市：地址写「北京朝阳区」，省市同名只需认一次
            if cityFull.isEmpty, Self.municipalities.contains(provFull) {
                cityFull = provFull
            }
            // 省里没写市（如「福建省晋江市…」）：拿区县反查它属于哪个市
            if cityFull.isEmpty {
                for c in cities {
                    guard let ds = countyList[provFull + "|" + c.full] else { continue }
                    var found = false
                    for d in ds where !d.full.isEmpty {
                        if text.contains(d.full) {
                            cityFull = c.full
                            preCounty = d.full
                            found = true
                            break
                        }
                    }
                    if found { break }
                }
            }
        } else {
            // 地址里没写省（如「泉州市晋江市…」）：全国城市里反查，再回填省
            var found = false
            for (p, cities) in cityList {
                for c in cities where !c.full.isEmpty {
                    if text.contains(c.full) {
                        provFull = p
                        cityFull = c.full
                        cityHit = c.full
                        found = true
                        break
                    }
                }
                if found { break }
            }
            if !provFull.isEmpty {
                m.prov = provFull
                m.level = 1
            }
        }
        if !cityHit.isEmpty, let r = text.range(of: cityHit) {
            text.removeSubrange(r)
        }
        m.city = cityFull
        if !cityFull.isEmpty { m.level = 2 }

        // 3. 区县：只在剩余地址的前一段里找，避免「朝阳路」被当成「朝阳区」
        var countyHit = ""
        if !preCounty.isEmpty {
            m.county = preCounty
            countyHit = preCounty
        } else if !provFull.isEmpty, !cityFull.isEmpty,
                  let counties = countyList[provFull + "|" + cityFull] {
            let head = String(text.prefix(12))
            for d in counties where !d.full.isEmpty {
                if head.contains(d.full) {
                    m.county = d.full
                    countyHit = d.full
                    break
                }
            }
            if m.county.isEmpty {
                for d in counties where d.short.count >= 2 {
                    if head.contains(d.short) {
                        m.county = d.full
                        countyHit = d.short
                        break
                    }
                }
            }
        }
        if !countyHit.isEmpty, let r = text.range(of: countyHit) {
            text.removeSubrange(r)
        }
        if !m.county.isEmpty { m.level = 3 }

        m.detail = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // 4. 分拣码：区县级优先，没有就退到该市的 * 行
        if !provFull.isEmpty, !cityFull.isEmpty {
            if !m.county.isEmpty,
               let f = fjMap[provFull + "|" + cityFull + "|" + m.county] {
                m.kbCode = f.kb
                m.emsCode = f.ems
            }
            if m.kbCode.isEmpty, let f = fjMap[provFull + "|" + cityFull + "|*"] {
                m.kbCode = f.kb
                m.emsCode = f.ems
            }
        }
        return m
    }

    private static let municipalities: Set<String> = ["北京市", "天津市", "上海市", "重庆市"]

    private func normalize(_ raw: String) -> String {
        var text = raw
        for ch in [" ", "　", "\t", "\n", "\r", ",", "，", "、"] {
            text = text.replacingOccurrences(of: ch, with: "")
        }
        return text
    }
}
