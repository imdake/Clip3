import AppKit
import ApplicationServices
import Carbon.HIToolbox
import OSLog

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 只记录投递阶段和系统返回值。不采集输入框原文、菜单标题、进程名、剪贴板内容或选区位置。
let insertionLog = Logger(subsystem: Clip3Identity.bundleIdentifier, category: "Insertion")

/// 兼容编辑器需要收到真正的“粘贴”命令，才能触发网页的 paste / beforeinput / input。
/// 优先由目标应用执行编辑菜单中的命令。找不到可用菜单项时，向原进程投递一次 ⌘V。
/// 任何可能已经执行过的操作都不会再走第二条路径，以免产生两次插入。
@MainActor
enum PasteCommand {
    /// AX 的菜单修饰位采用反向表示，0 表示只按 Command。必须同时匹配名称和快捷键，
    /// 不能把“粘贴并匹配样式”、粘贴历史、粘贴并前往等浏览器命令当作普通粘贴。
    static func isPaste(title: String?, key: String?, modifiers: Int?, enabled: Bool?) -> Bool {
        guard let title, let key, enabled == true, modifiers == 0 else { return false }
        return ["paste", "粘贴", "貼上", "粘貼"].contains(title.lowercased()) && key.lowercased() == "v"
    }

    /// 在临时内容写入后查找，给应用重新验证菜单可用性的机会。只读顶层“编辑”菜单，
    /// 不展开菜单，不激活别的窗口，不遍历网页或文稿内容，也不缓存上一次的菜单引用。
    private static func pasteItem(in application: AXUIElement, pid: pid_t) -> AXUIElement? {
        let deadline = ContinuousClock.now + .milliseconds(140)
        func value(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
            guard ContinuousClock.now < deadline else { return nil }
            var result: CFTypeRef?
            AXUIElementSetMessagingTimeout(node, 0.04)
            guard AXUIElementCopyAttributeValue(node, key as CFString, &result) == .success else { return nil }
            return result
        }
        func children(_ node: AXUIElement) -> [AXUIElement] {
            guard let items = value(node, kAXChildrenAttribute) as? [AnyObject] else { return [] }
            return items.compactMap { child in
                guard CFGetTypeID(child) == AXUIElementGetTypeID() else { return nil }
                return (child as! AXUIElement)
            }
        }
        guard let bar = value(application, kAXMenuBarAttribute),
            CFGetTypeID(bar) == AXUIElementGetTypeID()
        else { return nil }
        for root in children(bar as! AXUIElement).prefix(16) {
            guard let name = value(root, kAXTitleAttribute) as? String,
                ["edit", "编辑", "編輯"].contains(name.lowercased()),
                let menu = children(root).first
            else { continue }
            for item in children(menu).prefix(48) {
                guard let key = value(item, kAXMenuItemCmdCharAttribute) as? String,
                    key.lowercased() == "v"
                else { continue }
                var owner: pid_t = 0
                if AXUIElementGetPid(item, &owner) == .success, owner == pid,
                    isPaste(
                        title: value(item, kAXTitleAttribute) as? String, key: key,
                        modifiers: value(item, kAXMenuItemCmdModifiersAttribute) as? Int,
                        enabled: value(item, kAXEnabledAttribute) as? Bool),
                    ContinuousClock.now < deadline
                {
                    // 在执行前确认该项确实公开“按下”动作。未公开时直接走会话快捷键。
                    // 不通过试按来检测支持情况，菜单可能已经执行却返回否定的结果。
                    var names: CFArray?
                    guard AXUIElementCopyActionNames(item, &names) == .success,
                        (names as? [String])?.contains(kAXPressAction) == true
                    else { return nil }
                    return item
                }
            }
        }
        return nil
    }

    /// 先准备两个事件再投递，避免只成功创建按下事件。使用组合会话状态，
    /// 两个事件都只带 Command，避免用户唤起面板时按住的 Option 变成另一条快捷键。
    static func keyEvents() -> (down: CGEvent, up: CGEvent)? {
        guard let source = CGEventSource(stateID: .combinedSessionState),
            let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        else { return nil }
        down.flags = .maskCommand
        up.flags = .maskCommand
        return (down, up)
    }

    /// 菜单查找发生在剪贴板借用期内，期间可能发生新复制或切换窗口。所有慢查询都必须
    /// 在最终检查之前完成。检查失败不再尝试粘贴，并交给借用层恢复仍属于自己的版本。
    static func deliver(
        to pid: pid_t, application: AXUIElement,
        stillFocused: () -> Bool, unchanged: () -> Bool
    ) throws -> Bool {
        let item = pasteItem(in: application, pid: pid)
        return try dispatch(
            menu: item.map { element in
                {
                    AXUIElementSetMessagingTimeout(element, 0.35)
                    return AXUIElementPerformAction(element, kAXPressAction as CFString)
                }
            },
            validate: {
                try Task.checkCancellation()
                guard AXIsProcessTrusted() else { throw TextInsertion.Failure.permission }
                guard stillFocused(), !IsSecureEventInputEnabled(),
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                else { throw TextInsertion.Failure.focus }
                guard unchanged() else { throw TextInsertion.Failure.clipboard }
            },
            post: {
                guard CGPreflightPostEventAccess(), let events = keyEvents() else { return false }
                events.down.postToPid(pid)
                events.up.postToPid(pid)
                return true
            }
        )
    }

    /// 在投递前最后核对一次目标与剪贴板版本。
    /// 返回 false 表示未能发送按键。菜单调用结果不明确时抛出 `uncertain`，
    /// 让调用方保留临时内容直到读取期结束，避免目标延迟读取时拿到旧剪贴板内容。
    static func dispatch(
        menu: (() -> AXError)?, validate: () throws -> Void,
        post: () -> Bool
    ) throws -> Bool {
        try validate()
        if let menu {
            let result = menu()
            insertionLog.notice("Paste menu returned AX status \(result.rawValue, privacy: .public)")
            // 一旦请求过菜单，不能再用快捷键重试。即使 AppKit 表示按下失败，
            // 动作也可能已经进入目标的响应链。保留完整的读取窗口，等待选区反馈。
            guard result == .success else { throw TextInsertion.Failure.uncertain }
            return true
        }
        let posted = post()
        insertionLog.notice("Session Cmd-V dispatched: \(posted, privacy: .public)")
        return posted
    }
}
