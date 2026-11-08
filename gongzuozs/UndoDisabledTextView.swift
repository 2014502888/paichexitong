import SwiftUI
import UIKit

/// 禁用撤销（Undo）的多行文本输入组件，替代 SwiftUI TextEditor。
///
/// 为什么：iOS 16.x 上 SwiftUI TextEditor（内部 UITextView + UITextUndoManager）在 arm64e 设备
/// （如 iPhone 15 系列）存在崩溃 bug——用户按键盘撤销键 / 摇一摇撤销时，链路
/// `_UIUndoRedoTextOperation: -> _UITextUndoManager undo -> NSUndoManager undoNestedGroup
/// -> _NSUndoStack popAndInvoke -> objc_msgSend` 会访问已失效指针（EXC_BAD_ACCESS / SIGSEGV，
/// "possible pointer authentication failure"）。且该崩溃仅在撤销栈非空（输入框里打过字）时触发，
/// 表现为"间接性闪退"。
///
/// 解决办法：子类覆写 `undoManager` 返回 nil，把整个撤销栈关掉——键盘撤销键不再触发 undo，
/// 系统也不会再进入那条崩溃链路。输入、多行、滚动、深浅色自适应均保留，与 TextEditor 视觉一致。
///
/// 🆕 两个补充能力：
/// 1. `onPaste`：识别"系统粘贴"（长按输入框 → 粘贴），回调粘贴的原文，供外部记粘贴历史。
///    只在替换整段（多字符/含换行）且内容与剪贴板完全一致时触发，不会把输入法上屏误判成粘贴。
/// 2. `scrollToEndToken`：外部改这个值就让光标落到末尾并滚到末尾（从弹窗返回后统一停在末尾，
///    避免键盘重新出现时 UITextView 自动滚到中间的光标位置）。
struct UndoDisabledTextView: UIViewRepresentable {

    @Binding var text: String
    var font: UIFont = .systemFont(ofSize: 20)
    var isEditable: Bool = true
    /// 每次变化（自增）都会把光标移到末尾并滚到末尾
    var scrollToEndToken: Int = 0
    /// 识别到系统粘贴时回调粘贴原文
    var onPaste: ((String) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = NoUndoTextView()
        tv.font = font
        tv.textColor = .label                       // 浅色黑字 / 深色白字，自适应
        tv.backgroundColor = .systemBackground      // 浅色白底 / 深色黑底，与原 TextEditor 一致
        tv.isEditable = isEditable
        tv.isScrollEnabled = true
        tv.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)  // 替代原 .padding(8)
        tv.delegate = context.coordinator
        context.coordinator.lastToken = scrollToEndToken
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self          // 保证回调闭包不是旧快照
        if uiView.text != text {
            // 程序设置文本（如点「粘贴」按钮）：光标统一落到末尾，滚动跟随，行为可预期
            uiView.text = text
            moveCaretToEnd(uiView)
        }
        if context.coordinator.lastToken != scrollToEndToken {
            context.coordinator.lastToken = scrollToEndToken
            moveCaretToEnd(uiView)
        }
        uiView.isEditable = isEditable
        uiView.font = font
    }

    /// 光标移到末尾并滚到末尾（文本为空时回到顶部）
    private func moveCaretToEnd(_ uiView: UITextView) {
        let length = ((uiView.text ?? "") as NSString).length
        let end = NSRange(location: length, length: 0)
        uiView.selectedRange = end
        // 滚动放到下一帧，此时容器已经完成排版，滚动才生效
        DispatchQueue.main.async {
            if length > 0 {
                uiView.scrollRangeToVisible(end)
            } else {
                uiView.setContentOffset(.zero, animated: false)
            }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: UndoDisabledTextView
        var lastToken: Int = Int.min
        init(_ parent: UndoDisabledTextView) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
        }

        /// 识别系统粘贴：系统粘贴会以"整段替换"的方式进来，替换文本就是剪贴板内容。
        /// 只读一次剪贴板且仅在多字符/带换行时读，避免逐字读剪贴板的开销与提示。
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if text.count > 1 || text.contains("\n") {
                if let clip = UIPasteboard.general.string, !clip.isEmpty, clip == text {
                    parent.onPaste?(text)
                }
            }
            return true
        }
    }
}

/// 覆写 undoManager 返回 nil，彻底关闭撤销栈，绕开 iOS 16 的 TextEditor 撤销崩溃 bug。
final class NoUndoTextView: UITextView {
    override var undoManager: UndoManager? { nil }
}
