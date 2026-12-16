import AppKit
import Carbon
import OSLog

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// Carbon 用四字节的 “CLP3” 标记本应用的快捷键事件。注册与回调必须共用此值，
/// 否则系统会接收快捷键，但回调会把事件当作其他注册者的事件忽略。
private let clip3HotKeySignature: OSType = 0x434C_5033

/// 通过 Carbon 注册用户选定的组合键，直接接收快捷键事件。
///
/// 唤起面板无需监听其他按键。跨应用插入所需的辅助功能权限单独检查。
/// 回调借用管理器的指针，应用退出时应先调用 `shutdown()` 移除事件处理器。
@MainActor
final class HotKeyManager {
    var onTrigger: ((NSRunningApplication?) -> Void)?
    var onCurrentShortcutWhileSuspended: (() -> Void)?
    var suspended = false
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var identifier: UInt32 = 0
    private var activeShortcut: GlobalShortcut?
    private let logger = Logger(subsystem: Clip3Identity.bundleIdentifier, category: "HotKey")

    /// AppDelegate 属性初始化发生在 NSApplication.run 之前。
    /// 不在 init 中安装 Carbon handler；首次 register 由 didFinishLaunching 调用，
    /// 此时 AppKit 的事件循环已经就绪。
    /// 使用全局 dispatcher target，与 HotKey / KeyboardShortcuts 的全局接收方式一致，
    /// 不把事件投递绑到应用当前激活的窗口或应用级事件分发链。
    private func installHandlerIfNeeded() -> Bool {
        if handler != nil { return true }
        var specification = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var keyID = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &keyID)
                guard status == noErr else { return status }
                guard keyID.signature == clip3HotKeySignature else { return OSStatus(eventNotHandledErr) }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(context).takeUnretainedValue()
                let received = keyID.id
                // 先记录按下组合键这一刻的应用，再把展示窗口交回主队列。连续唤起时，
                // 上一轮归还焦点的通知可能夹在两者之间。这里只记录进程，不读取窗口内容。
                let source = NSWorkspace.shared.frontmostApplication
                DispatchQueue.main.async {
                    guard received == manager.identifier else { return }
                    manager.logger.info("Hotkey received; suspended=\(manager.suspended)")
                    if manager.suspended {
                        manager.onCurrentShortcutWhileSuspended?()
                    } else {
                        manager.onTrigger?(source)
                    }
                }
                return noErr
            }, 1, &specification, Unmanaged.passUnretained(self).toOpaque(), &handler)
        logger.info("Hotkey handler installation status=\(status)")
        return status == noErr && handler != nil
    }

    /// 事务式替换：先尝试注册候选，失败时继续持有旧组合；成功后才释放旧引用。
    /// 这样用户输入冲突键不会使应用失去原有的唤起入口。
    func register(_ shortcut: GlobalShortcut) -> String? {
        if let error = shortcut.validationError { return error }
        guard installHandlerIfNeeded() else { return L("无法安装全局快捷键监听，请重新启动 Clip3。") }
        if let activeShortcut, activeShortcut.keyCode == shortcut.keyCode,
            activeShortcut.modifiers == shortcut.modifiers
        {
            return nil
        }
        var candidate: EventHotKeyRef?
        let nextID = identifier &+ 1
        // 普通共享注册即使遇到其他应用的独占注册也可能返回成功，却收不到事件。
        // 使用独占选项让冲突明确失败，不能把“已登记但无事件”当成可用。
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.modifiers.rawValue,
            EventHotKeyID(signature: clip3HotKeySignature, id: nextID),
            GetEventDispatcherTarget(), UInt32(kEventHotKeyExclusive), &candidate)
        // 只记录按键编码和注册状态，不记录用户实际键入的文本或剪贴板内容。
        logger.info(
            "Hotkey registration keyCode=\(shortcut.keyCode), modifiers=\(shortcut.modifiers.rawValue), status=\(status)"
        )
        guard status == noErr, let candidate else {
            return L("这个快捷键无法注册，可能已被占用（错误 %@）。原快捷键保持不变。", String(describing: status))
        }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = candidate
        identifier = nextID
        activeShortcut = shortcut
        return nil
    }

    /// 应用退出前显式释放 C API 的资源，避免把清理依赖于对象析构时机。
    func shutdown() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
        activeShortcut = nil
    }
}

extension GlobalShortcut {
    /// 存储物理 keyCode，显示标签从当前事件去除修饰键后取得。
    /// 显示时不能使用 Option+V 产生的“√”，否则设置里看不到实际按下的是 V。
    init(event: NSEvent) {
        var modifiers: ShortcutModifiers = []
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        let special: [UInt16: String] = [
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "Esc", 117: "⌦",
            123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        let label = special[event.keyCode] ?? event.characters(byApplyingModifiers: [])?.uppercased() ?? ""
        self.init(keyCode: UInt32(event.keyCode), modifiers: modifiers, keyLabel: label)
    }
}
