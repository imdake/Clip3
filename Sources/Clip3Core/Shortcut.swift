import Foundation

/// 与 Carbon 注册 API 一致的位掩码；放在 Core 层，避免配置模型依赖整个 AppKit。
public struct ShortcutModifiers: OptionSet, Codable, Equatable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    // 这些数值来自 Carbon 的 cmdKey / shiftKey / optionKey / controlKey。
    public static let command = Self(rawValue: 1 << 8)
    public static let shift = Self(rawValue: 1 << 9)
    public static let option = Self(rawValue: 1 << 11)
    public static let control = Self(rawValue: 1 << 12)
    public static let supported: Self = [.command, .shift, .option, .control]

    /// 按 macOS 显示顺序组合修饰键符号，与位掩码的数值顺序无关。
    public var symbols: String {
        var result = ""
        if contains(.control) { result += "⌃" }
        if contains(.option) { result += "⌥" }
        if contains(.shift) { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
    }
}

/// 使用物理键码和修饰键注册的全局快捷键。`keyLabel` 仅用于展示，不参与系统注册。
public struct GlobalShortcut: Codable, Equatable, Sendable {
    public let keyCode: UInt32
    public let modifiers: ShortcutModifiers
    public let keyLabel: String

    public init(keyCode: UInt32, modifiers: ShortcutModifiers, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    public static let `default` = Self(keyCode: 9, modifiers: .option, keyLabel: "V")
    public var display: String { modifiers.symbols + keyLabel }

    /// 只做可明确判断的输入约束。其他应用是否占用最终由系统注册结果决定，
    /// 无法据此保证不会与另一个应用内部的普通快捷键冲突。
    public var validationError: String? {
        guard modifiers.subtracting(.supported).isEmpty else { return L("不支持这个修饰键。") }
        guard !modifiers.intersection([.command, .control, .option]).isEmpty else {
            return L("请至少包含 ⌘、⌃ 或 ⌥ 中的一个修饰键。")
        }
        guard keyCode < 128, !keyLabel.isEmpty else { return L("请选择有效按键。") }
        // 对应美式键位 A、S、Z、X、C、V、Q、W、R、O、P、N、M、H。
        // 仅限制下方的修饰键组合，避免将默认的 ⌥V 也识别为系统粘贴。
        let editingKeys: Set<UInt32> = [0, 1, 6, 7, 8, 9, 12, 13, 15, 31, 35, 45, 46, 4]
        if modifiers == .command || modifiers == [.command, .shift] {
            if editingKeys.contains(keyCode) { return L("请不要占用常用的系统编辑或窗口快捷键。") }
        }
        if modifiers.contains(.command), [UInt32(48), 49].contains(keyCode) {
            return L("请不要占用应用切换或系统搜索快捷键。")
        }
        if keyCode == 53 { return L("Esc 用于取消录入，请选择其他按键。") }
        return nil
    }
}
