import Foundation

/// 单个面单元素的用户微调。
/// 偏移用毫米、字号用 pt，都不绑定模板的 898×1536 像素网格，
/// 所以同一份设置对三个模板（电商标快 / 特快专递 / 快递包裹）同时生效。
struct WaybillElementOverride: Codable, Equatable {
    /// 覆盖显示文字；nil 表示用模板里原来的（比如「已验视」）
    var text: String? = nil
    /// 覆盖字号（pt）；nil 表示用模板原字号
    var fontSize: Double? = nil
    /// 覆盖加粗；nil 表示用模板原设置
    var bold: Bool? = nil
    /// 相对模板位置的水平偏移，毫米，正数往右
    var dxMm: Double = 0
    /// 相对模板位置的垂直偏移，毫米，正数往下
    var dyMm: Double = 0

    var isEmpty: Bool {
        return text == nil && fontSize == nil && bold == nil && dxMm == 0 && dyMm == 0
    }
}

/// 面单排版覆盖层：只存用户动过的元素，没动过的照模板原样画。
final class WaybillLayoutStore {

    static let shared = WaybillLayoutStore()

    /// 设置页和渲染器都按元素名取（Memo16 = 已验视，Memo46 = 内件）
    static let yanyanshiName = "Memo16"
    static let neijianName = "Memo46"

    private let key = "waybill.layout.override.v1"
    private(set) var map: [String: WaybillElementOverride] = [:]

    private init() {
        reload()
    }

    func reload() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: WaybillElementOverride].self, from: data) else {
            map = [:]
            return
        }
        map = decoded
    }

    func override(for name: String?) -> WaybillElementOverride? {
        guard let name = name, !name.isEmpty else { return nil }
        return map[name]
    }

    func set(_ ov: WaybillElementOverride, for name: String) {
        if ov.isEmpty {
            map.removeValue(forKey: name)
        } else {
            map[name] = ov
        }
        save()
    }

    func clear(name: String) {
        map.removeValue(forKey: name)
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(map) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
