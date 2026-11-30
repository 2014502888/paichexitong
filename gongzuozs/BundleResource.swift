import Foundation

/// App 包内资源查找：先查 gongzuozs_data 子目录，找不到再退回包根目录。
/// 资源统一收在 gongzuozs_data 里；兜底是防 XcodeGen 的 folder 引用万一没按预期打进包，
/// 整包照样能用——省市区、路由码、面单模板、打印助手都不至于静默失效。
enum BundleResource {
    static let folder = "gongzuozs_data"

    static func url(_ name: String, _ ext: String) -> URL? {
        let bundle = Bundle.main
        return bundle.url(forResource: name, withExtension: ext, subdirectory: folder)
            ?? bundle.url(forResource: name, withExtension: ext)
    }

    static func path(_ name: String, _ ext: String) -> String? {
        let bundle = Bundle.main
        return bundle.path(forResource: name, ofType: ext, inDirectory: folder)
            ?? bundle.path(forResource: name, ofType: ext)
    }
}
