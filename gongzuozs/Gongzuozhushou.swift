import SwiftUI
import UIKit

@main
struct Gongzuozhushou: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .top) {
                GongzuozhushouMainView()
                // 打印中浮条：不管在哪个页面都露在最上面
                PrintBannerOverlay()
            }
        }
    }
}

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        NeiwangHarConfig.shared.load()
        PaicarSession.load()
        return true
    }

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        NeiwangHarImporter.importHar(from: url)
        return true
    }
}
