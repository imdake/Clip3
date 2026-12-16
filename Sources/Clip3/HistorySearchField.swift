import AppKit
import SwiftUI

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 搜索框由 AppKit 直接管理键盘焦点，SwiftUI 只同步查询和布局。
/// 历史窗口会反复 orderOut / 显示，视图不会每次重新创建。将实际的 NSTextField
/// 交给它所在的窗口，才能在每次唤起时重新建立编辑会话，包括第一次按键之前。
struct HistorySearchField: NSViewRepresentable {
    @Binding var query: String

    final class Input: NSTextField, NSTextFieldDelegate {
        var onChange: ((String) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // 只登记在当前历史面板内。设置窗口、预览窗口及弹出的确认框都有自己的焦点。
            guard let panel = window as? HistoryPanel else { return }
            panel.initialFirstResponder = self
        }

        func controlTextDidChange(_ notification: Notification) {
            // 原生 field editor 处理拼音、组合键和选区。不实现逐个键码转字符的逻辑，
            // 也不在这里调用 makeFirstResponder，避免重置仍在编辑的候选文字。
            onChange?(stringValue)
        }
    }

    func makeNSView(context: Context) -> Input {
        let field = Input(frame: .zero)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        // 长查询只在内部横向滚动，不能挤走右侧四个类型筛选按钮。
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityIdentifier("historySearch")
        field.delegate = field
        return field
    }

    func updateNSView(_ field: Input, context: Context) {
        field.placeholderString = L("搜索历史内容")
        field.onChange = { [binding = $query] text in
            if binding.wrappedValue != text { binding.wrappedValue = text }
        }
        // SwiftUI 更新列表、OCR 进度或悬停状态时不能回写同一个值。重设 stringValue
        // 会影响输入法的 marked text 和光标。只有主动清空等外部变化需要写回控件。
        if field.stringValue != query, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = query
        }
    }
}
