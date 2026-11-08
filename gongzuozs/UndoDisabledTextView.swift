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
/// 2. `resetCaretToken`：外部改这个值就让光标回到开头、内容滚到顶部（点「粘贴」后、从弹窗返回后都适用），
///    避免 UITextView 沿用旧偏移导致上方一大片空白、内容被顶到下面还拉不到底。
struct UndoDisabledTextView: UIViewRepresentable {

    @Binding var text: String
    var font: UIFont = .systemFont(ofSize: 20)
    var isEditable: Bool = true
    /// 每次变化（自增）都会把光标移到开头并滚到顶部
    var resetCaretToken: Int = 0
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
        context.coordinator.lastToken = resetCaretToken
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self          // 保证回调闭包不是旧快照
        if uiView.text != text {
            // 程序设置文本（如点「粘贴」按钮）：光标回开头、内容置顶，行为确定
            uiView.text = text
            moveCaretToTop(uiView)
        }
        if context.coordinator.lastToken != resetCaretToken {
            context.coordinator.lastToken = resetCaretToken
            moveCaretToTop(uiView)
        }
        uiView.isEditable = isEditable
        uiView.font = font
    }

    /// 光标回到开头、内容滚到顶部。
    ///
    /// 关键：设完文本和光标后必须把 contentOffset 归零两次（当帧一次 + 下一帧排版完成后一次）。
    /// 只做「滚到某处」而不归零，UITextView 会沿用旧的偏移量；当新内容比旧偏移短时，
    /// 偏移已经超出可滚动范围，就表现为输入框上方一大片空白、内容被顶到很下面，
    /// 而且往下拉也拉不到底（因为偏移已经超过了 contentSize）。
    private func moveCaretToTop(_ uiView: UITextView) {
        uiView.selectedRange = NSRange(location: 0, length: 0)
        uiView.setContentOffset(.zero, animated: false)
        DispatchQueue.main.async {
            uiView.setContentOffset(.zero, animated: false)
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
