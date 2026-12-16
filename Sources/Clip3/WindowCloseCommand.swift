import AppKit
import SwiftUI

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 只处理 Clip3 自己的窗口。常规窗口保留系统的菜单、响应链、关闭校验和代理回调。
/// 历史浮层和 SwiftUI 表单有自己的退出流程，不能直接 close() 销毁它们。
@MainActor
enum WindowCloseCommand {
    static func fileMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let file = NSMenu(title: L("文件"))
        // 保持 target 为 nil。AppKit 会从当前键窗口的第一响应者开始查找目标，
        // 保证从文本编辑器、图片滚动区或搜索框按键时只影响当前窗口。
        file.addItem(withTitle: L("关闭"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
            .keyEquivalentModifierMask = .command
        item.submenu = file
        return item
    }

    static func matches(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
            && event.charactersIgnoringModifiers?.lowercased() == "w"
    }

    /// 调用方已确认是 ⌘W。返回 false 表示保留按键，交给原生文件菜单处理。
    /// 按住快捷键、前一个窗口刚刚关闭或当前有确认对话框时，不能顺带关闭背后的窗口。
    static func handleSpecialWindow(_ event: NSEvent, keyWindow: NSWindow?, dismissHistory: () -> Void) -> Bool {
        guard !event.isARepeat, let keyWindow, event.window == nil || event.window === keyWindow,
            keyWindow.attachedSheet == nil
        else { return true }
        if let modal = NSApp.modalWindow, modal !== keyWindow { return true }
        if keyWindow is HistoryPanel {
            dismissHistory()
            return true
        }
        if keyWindow.isSheet {
            // 仅显式接入的表单复用“取消”。不猜测系统警告框的默认按钮，
            // 也不能在确认清除或发送之前触发其默认操作。
            SheetCloseAction.cancel(in: keyWindow)
            return true
        }
        return false
    }
}

/// SwiftUI 的表单可能正在编辑文本，键盘焦点在 AppKit 共享的 field editor。
/// 通过表单所在的具体窗口关联取消动作，无需抢走编辑器焦点或模拟 Esc。
struct SheetCloseAction: NSViewRepresentable {
    let cancel: () -> Void

    final class Anchor: NSView {
        // 窗口和承载视图都由 SwiftUI 管理。使用弱引用，表单关闭后不会保留草稿或 API Key。
        static let anchors = NSMapTable<NSWindow, Anchor>.weakToWeakObjects()
        var cancel: (() -> Void)?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window, Self.anchors.object(forKey: window) === self {
                Self.anchors.removeObject(forKey: window)
            }
            super.viewWillMove(toWindow: newWindow)
            if let newWindow { Self.anchors.setObject(self, forKey: newWindow) }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor(frame: .zero) }
    func updateNSView(_ view: Anchor, context: Context) { view.cancel = cancel }

    @MainActor static func cancel(in window: NSWindow) {
        Anchor.anchors.object(forKey: window)?.cancel?()
    }
}
