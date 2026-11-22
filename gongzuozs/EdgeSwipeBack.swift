import SwiftUI
import UIKit

// MARK: - 边缘滑动返回
// 左缘右滑跟手pop：由 FullScreenBack 统一驱动系统原生转场（见下方）
// 右缘左滑返回：由 InteractiveSwipeBackModifier 实现（屏幕右边沿45px内、左滑>60pt触发）
enum EdgeSwipeBack {
    static func findNav(_ vc: UIViewController?) -> UINavigationController? {
        if let n = vc as? UINavigationController { return n }
        if let tab = vc as? UITabBarController {
            for c in tab.viewControllers ?? [] {
                if let n = findNav(c) { return n }
            }
        }
        for c in vc?.children ?? [] {
            if let n = findNav(c) { return n }
        }
        return nil
    }

    /// 主导航栈是否已只剩根视图（= 已返回主界面）。
    /// 手势 pop 通知的二次校验：模块内页面（详情/登记/申请配置）手势返回时
    /// 栈里还有派车模块这一层（count=2），只有派车模块根页返回才 count=1。
    static func isMainNavAtRoot() -> Bool {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first?.windows.first,
            let nav = findNav(window.rootViewController) else { return true }
        return nav.viewControllers.count <= 1
    }
}

// MARK: - 交互式边缘返回 modifier

struct InteractiveSwipeBackModifier: ViewModifier {
    let onSwipe: () -> Void
    // 全屏返回已由 FullScreenBack 统一驱动系统原生转场(左缘右滑跟手pop)
    // 这里补一个右缘左滑手势：屏幕右边沿45px内、左滑>60pt，触发返回(与系统pop等效)
    func body(content: Content) -> some View {
        content.highPriorityGesture(
            DragGesture(minimumDistance: 30)
                .onEnded { value in
                    let w = UIScreen.main.bounds.width
                    let sx = value.startLocation.x
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dy) < 80, sx > w - 45, dx < -60 else { return }
                    onSwipe()
                }
        )
    }
}

// MARK: - 全屏返回（自建全屏 pan 驱动系统原生 pop 转场）
// 卡死根因（已修）：旧代码装了这个全屏手势之后，又在 WaiwangView / NeiwangView 里调
// disableSystemPop() 把系统 interactivePopGestureRecognizer 禁用。
// 系统转场对象 _UINavigationInteractiveTransition 的状态机依赖「pop 手势可用」这个前提，
// 被禁用后再由我们手动调 handleNavigationTransition: 驱动，转场只 began 不收尾：
// 导航栏旧 item 已淡出、新 item 未淡入（看起来一片空白），页面被转场层盖住点不动，
// 切后台也不会自动恢复。现在不再禁用系统手势（隐藏返回按钮的页面系统手势默认就拒绝，
// 不会和我们抢），转场状态由我们自己的 pan 手势 began→ended/cancelled 完整闭合。

final class FullScreenPanGesture: UIPanGestureRecognizer {}

// 返回手势过半时的震动 + pop 回根通知（作为自建手势的第二个 target，不影响系统转场驱动）
final class FBSHaptic: NSObject {
    static let shared = FBSHaptic()
    private var generator: UIImpactFeedbackGenerator?

    @objc func track(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            generator = UIImpactFeedbackGenerator(style: .heavy)
            generator?.prepare()
        case .ended:
            let w = UIScreen.main.bounds.width
            let tx = g.translation(in: g.view).x
            let vx = g.velocity(in: g.view).x
            if tx > w * 0.35 || vx > 300 {
                generator?.impactOccurred(intensity: 1.0)
            }
            // 通知不看位移：转场被取消时栈深不变（不会误发），
            // 只有真的 pop 到根才会让栈深变成 1，比按位移估阈值可靠
            notifyIfBackToRoot(g)
            generator = nil
        case .cancelled, .failed:
            generator = nil
        default: break
        }
    }

    private func notifyIfBackToRoot(_ g: UIPanGestureRecognizer) {
        guard let nav = FullScreenBack.nav(of: g.view) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if nav.viewControllers.count <= 1 {
                NotificationCenter.default.post(name: .navigationPopDetected, object: nil)
            }
        }
    }
}

final class FullScreenBackDelegate: NSObject, UIGestureRecognizerDelegate {
    static let shared = FullScreenBackDelegate()

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer,
              let nav = FullScreenBack.nav(of: g.view) else { return false }
        // 页面自行拦截时（如网址助手还有网页历史，需先网页后退）不触发返回
        if FullScreenBack.blockPop { return false }
        // 只有导航栈多于一页才允许返回
        guard nav.viewControllers.count > 1 else { return false }
        // 转场进行中不响应（参照 Telegram 移植版 FullScreenBackTweak）：
        // 此时 UIKit 不允许再开一个 pop 转场，调私有方法也无效，明确拒绝比让它半启动安全
        guard nav.transitionCoordinator == nil else { return false }
        // 页面自己正在被 present / dismiss 的过程中不响应
        guard !nav.isBeingPresented, !nav.isBeingDismissed else { return false }
        // 有 modal（sheet / 弹窗）在展示时不触发 pop 转场：
        // 两种转场叠加会把导航栈卡在中间态（导航栏空白、整页点不动）
        guard nav.presentedViewController == nil else { return false }
        let t = pan.translation(in: g.view)
        // 只响应向右（返回方向）的横向拖动；纵向滚动不抢
        guard t.x > 2, abs(t.x) > abs(t.y) else { return false }
        return true
    }
}

enum FullScreenBack {
    /// 页面内有需要优先处理的返回（网址助手网页历史）时置 true，拦截全屏返回
    static var blockPop = false

    /// 沿 responder 链找手势所在的导航控制器
    static func nav(of view: UIView?) -> UINavigationController? {
        var r: UIResponder? = view?.next
        while let cur = r {
            if let n = cur as? UINavigationController { return n }
            if let vc = cur as? UIViewController, let n = vc.navigationController { return n }
            r = cur.next
        }
        return nil
    }

    private static func install(on nav: UINavigationController) {
        guard let sys = nav.interactivePopGestureRecognizer else { return }
        // 系统手势必须保持 enabled：_UINavigationInteractiveTransition 依赖它做转场状态收尾，
        // 被禁用时再手动调 handleNavigationTransition: 会卡在转场中间态（导航栏空白、整页点不动）
        if !sys.isEnabled { sys.isEnabled = true }
        if nav.view.gestureRecognizers?.contains(where: { $0 is FullScreenPanGesture }) == true { return }
        let sel = NSSelectorFromString("handleNavigationTransition:")
        // KVC 拿到系统转场 target（_UINavigationInteractiveTransition），
        // 全屏手势直接驱动它的 handleNavigationTransition:，复用系统原生 pop 动画。
        // 找不到就安静返回，下一轮 install 再试（不在 UI 线程抛异常）
        guard let target = transitionTarget(of: sys),
              target.responds(to: sel) else { return }
        let g = FullScreenPanGesture(target: target, action: sel)
        g.delegate = FullScreenBackDelegate.shared
        g.maximumNumberOfTouches = 1        // 双指滑动不触发返回
        g.delaysTouchesBegan = false        // 不延迟子视图的触摸，点击手感不受影响
        g.addTarget(FBSHaptic.shared, action: #selector(FBSHaptic.track(_:)))
        nav.view.addGestureRecognizer(g)
    }

    /// 取系统转场 target（_UINavigationInteractiveTransition）。
    /// 只对系统 interactivePopGestureRecognizer 做 KVC：它的 _targets/_target 结构稳定；
    /// 不遍历 nav.view 的其他手势——Swift 接不住 KVC 的 undefined-key 异常，
    /// 遇到没有该 ivar 的手势（如 ScrollView 的 pan）会直接崩。
    private static func transitionTarget(of sys: UIGestureRecognizer) -> NSObject? {
        guard let targets = sys.value(forKey: "_targets") as? [NSObject],
              let wrapper = targets.first else { return nil }
        if let t = wrapper.value(forKey: "_target") as? NSObject { return t }
        if wrapper.responds(to: NSSelectorFromString("handleNavigationTransition:")) { return wrapper }
        return nil
    }

    private static func walk(_ vc: UIViewController?) {
        guard let vc = vc else { return }
        if let n = vc as? UINavigationController { install(on: n) }
        for c in vc.children { walk(c) }
        // 覆盖 sheet / 弹窗里的导航控制器（同 Tweak 的 FSBWalk）
        walk(vc.presentedViewController)
    }

    /// 遍历所有窗口的所有导航控制器，全部装上全屏手势（幂等，可重复调用）
    static func install() {
        DispatchQueue.main.async {
            for scene in UIApplication.shared.connectedScenes {
                guard let ws = scene as? UIWindowScene else { continue }
                for w in ws.windows { walk(w.rootViewController) }
            }
        }
    }
}
extension View {
    func interactiveEdgeSwipeBack(_ onSwipe: @escaping () -> Void) -> some View {
        modifier(InteractiveSwipeBackModifier(onSwipe: onSwipe))
    }
}

// MARK: - 系统导航栏守卫
// iOS 15 上 SwiftUI 的 .navigationBarHidden(true) 只是把导航栏透明化，
// UINavigationBar 仍留在视图层级最上层，会吃掉顶部 44pt 的点击
// （表现为：页面顶部自定义的返回/跳过按钮点不动，下方内容正常点击）。
// 这里用空 VC 直接操作 navigationController：真正 hidden + 禁止交互。

extension Notification.Name {
    /// 相册/相机面板关闭后发送，让守卫重新执行一次导航栏隐藏
    static let paicarRehideNavigationBar = Notification.Name("paicarRehideNavigationBar")
}

struct NavigationBarHiddenKeeper: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController { Keeper() }
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    final class Keeper: UIViewController {
        private var observer: NSObjectProtocol?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
            if observer == nil {
                observer = NotificationCenter.default.addObserver(
                    forName: .paicarRehideNavigationBar, object: nil, queue: .main
                ) { [weak self] _ in self?.apply() }
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            // 离开本页时把交互还回去，避免影响其他使用系统导航栏的页面
            navigationController?.navigationBar.isUserInteractionEnabled = true
        }

        deinit {
            if let o = observer { NotificationCenter.default.removeObserver(o) }
        }

        func apply() {
            DispatchQueue.main.async { [weak self] in
                guard let nav = self?.navigationController else { return }
                nav.setNavigationBarHidden(true, animated: false)
                // 透明但仍在层级里的 bar 会拦截触摸，显式关掉交互
                nav.navigationBar.isUserInteractionEnabled = false
            }
        }
    }
}

