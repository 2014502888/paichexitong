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

    /// 设置页和渲染器都按元素名取（Memo16 = 已验视，Memo46 = 内件，Memo60 = 打印时间，Memo59 = 第N/M）
    static let yanyanshiName = "Memo16"
    static let neijianName = "Memo46"
    static let timeName = "Memo60"
    static let pageName = "Memo59"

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

    /// 模板已经把「内件」整体左移 2mm（实测最佳位置）。
    /// 旧版本机子上的 -2mm 偏移要抹掉，否则跟模板叠加成 -4mm 偏左。
    /// 用标记只跑一次，之后用户自己再调到 -2 不会被清掉。
    func migrateNeijianShiftIfNeeded() {
        let flag = "waybill.layout.njShiftMigrated"
        if UserDefaults.standard.bool(forKey: flag) { return }
        UserDefaults.standard.set(true, forKey: flag)
        guard var ov = map[Self.neijianName] else { return }
        if abs(ov.dxMm + 2.0) < 0.001 && abs(ov.dyMm) < 0.001 {
            ov.dxMm = 0
            ov.dyMm = 0
            set(ov, for: Self.neijianName)
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(map) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
