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
    /// 竖排文字翻转：true 表示反方向排（从纸左边看是正序）。只对竖排单号有意义
    var flip: Bool? = nil
    /// 相对模板位置的水平偏移，毫米，正数往右
    var dxMm: Double = 0
    /// 相对模板位置的垂直偏移，毫米，正数往下
    var dyMm: Double = 0

    var isEmpty: Bool {
        return text == nil && fontSize == nil && bold == nil && flip == nil && dxMm == 0 && dyMm == 0
    }
}

/// 面单排版覆盖层：只存用户动过的元素，没动过的照模板原样画。
final class WaybillLayoutStore {

    static let shared = WaybillLayoutStore()

    /// 设置页和渲染器都按元素名取
    static let shouName = "Memo4"
    static let jiName = "Memo18"
    static let rcvNameName = "Memo6"
    static let rcvPhoneName = "Memo2"
    static let rcvAddrName = "Memo3"
    static let sndNameName = "Memo47"
    static let sndPhoneName = "Memo8"
    static let sndAddrName = "Memo9"
    static let yanyanshiName = "Memo16"
    static let neijianName = "Memo46"
    static let timeName = "Memo60"
    static let pageName = "Memo59"
    static let productName = "Memo1"
    static let topBarCodeName = "BarCode3"
    static let bigNoName = "Memo13"
    static let sorterName = "DTB1"
    static let rightBarCodeName = "BarCode4"
    static let rightNoName = "Memo15"
    static let leftNo1Name = "MemoL1"
    static let leftNo2Name = "MemoL2"
    static let rightNo1Name = "MemoL3"
    static let rightNo2Name = "MemoL4"

    private let key = "waybill.layout.override.v1"
    private(set) var map: [String: WaybillElementOverride] = [:]
    /// 打印在后台队列读，设置页在主线程写，字典必须上锁
    private let lock = NSLock()

    private init() {
        reload()
    }

    func reload() {
        var loaded: [String: WaybillElementOverride] = [:]
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: WaybillElementOverride].self, from: data) {
            loaded = decoded
        }
        lock.lock()
        map = loaded
        lock.unlock()
    }

    func override(for name: String?) -> WaybillElementOverride? {
        guard let name = name, !name.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return map[name]
    }

    func set(_ ov: WaybillElementOverride, for name: String) {
        lock.lock()
        if ov.isEmpty {
            map.removeValue(forKey: name)
        } else {
            map[name] = ov
        }
        lock.unlock()
        save()
    }

    func clear(name: String) {
        lock.lock()
        map.removeValue(forKey: name)
        lock.unlock()
        save()
    }

    /// 模板已经把「内件」整体左移 2mm（实测最佳位置）。
    /// 旧版本机子上的 -2mm 偏移要抹掉，否则跟模板叠加成 -4mm 偏左。
    /// 用标记只跑一次，之后用户自己再调到 -2 不会被清掉。
    func migrateNeijianShiftIfNeeded() {
        let flag = "waybill.layout.njShiftMigrated"
        if UserDefaults.standard.bool(forKey: flag) { return }
        UserDefaults.standard.set(true, forKey: flag)

        lock.lock()
        guard var ov = map[Self.neijianName] else {
            lock.unlock()
            return
        }
        let needFix = abs(ov.dxMm + 2.0) < 0.001 && abs(ov.dyMm) < 0.001
        if needFix {
            ov.dxMm = 0
            ov.dyMm = 0
            map[Self.neijianName] = ov
        }
        lock.unlock()
        if needFix { save() }
    }

    private func save() {
        lock.lock()
        let snapshot = map
        lock.unlock()
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
