import Foundation

/// 一条自定义文字/符号：每张面单都会印上去，可以加多条。
/// 位置直接用毫米（距纸左边、距纸顶部），不跟模板的 898×1536 网格绑定，
/// 所以同一份设置对三个面单模板都成立。
struct WaybillCustomText: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var text: String = "自定义"
    /// 距纸左边的毫米数
    var xMm: Double = 10.0
    /// 距纸顶部的毫米数
    var yMm: Double = 60.0
    var fontSize: Double = 10.0
    var bold: Bool = false
}

/// 自定义文字的存取（UserDefaults）
final class WaybillCustomTextStore {

    static let shared = WaybillCustomTextStore()

    private let key = "waybill.customtext.v1"
    private(set) var items: [WaybillCustomText] = []

    private init() {
        reload()
    }

    func reload() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([WaybillCustomText].self, from: data) else {
            items = []
            return
        }
        items = decoded
    }

    func setAll(_ list: [WaybillCustomText]) {
        items = list
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
