import AppKit
import ApplicationServices
import Carbon.HIToolbox
import OSLog

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 从打开面板到选定记录，来源始终是同一个运行实例。只记住窗口和控件的引用，
/// 无需取得输入框原文、网页地址或文档标题。每次打开都重新捕获，绝不沿用上一次的目标。
@MainActor
struct InsertionTarget {
    let application: NSRunningApplication
    private let app: AXUIElement
    private let origin: Focus?
    private let usesCustomEditor: Bool
    private let canvasPID: pid_t?
    private nonisolated static let sublimeIDs: Set<String> = ["com.sublimetext.4", "com.sublimetext.3"]

    /// 只有这些应用可以在辅助功能树只提供原窗口和容器时使用系统粘贴。
    /// Chromium 的网页、Electron 的富文本框、Sublime 的编辑画布可能只暴露一个容器。
    /// 对这些控件强制要求 AXValue 或选区可写会漏掉实际可以用 ⌘V 粘贴的位置。
    nonisolated static func usesSystemPaste(_ bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased() else { return false }
        if sublimeIDs.contains(id) { return true }
        return [
            "com.openai.codex", "com.openai.chat", "com.electron.lark", "com.electron.feishu",
            "com.google.antigravity", "com.t3tools.t3code", "com.anthropic.claudefordesktop",
            "com.microsoft.vscode", "com.todesktop.230313mzl4w4u92",
            "com.google.chrome", "com.google.chrome.canary", "org.chromium.chromium", "com.microsoft.edgemac",
            "com.apple.safari", "com.apple.safaritechnologypreview", "org.mozilla.firefox", "com.brave.browser",
            "company.thebrowser.browser", "com.vivaldi.vivaldi", "com.operasoftware.opera",
        ].contains(id)
    }

    init(application: NSRunningApplication) {
        self.application = application
        app = AXUIElementCreateApplication(application.processIdentifier)
        usesCustomEditor = Self.usesSystemPaste(application.bundleIdentifier)
        // 自绘编辑器有时只公开容器，不公开 AX 窗口。仅在正常查询成功且缺失窗口时，
        // 才核对同一进程前后的实际窗口编号。不能用“应用已经在前台”代替窗口核验。
        canvasPID = usesCustomEditor ? application.processIdentifier : nil
        // 唤起时只做轻量读取，避免无响应的应用长期拖住搜索框获得键盘焦点。
        AXUIElementSetMessagingTimeout(app, 0.04)
        if AXIsProcessTrusted(), !IsSecureEventInputEnabled(), !application.isTerminated {
            origin = Focus(app: app, canvasPID: canvasPID)
        } else {
            origin = nil
        }
    }

    // MARK: - 焦点匹配与稳定时间

    /// 切回原应用后的焦点判断分成两层。先确保是原窗口，再判断原输入框是否已就绪。
    /// 看见另一个编辑框、按钮或对话框时绝不强抢焦点。只有暂时退到容器时才尝试恢复。
    enum Resolution: Equatable { case wait, refocus, field, canvas }

    /// 只累计连续、可投递的观测。网页恢复焦点时，同一个 AX 对象可能短暂丢失
    /// 可编辑状态，甚至需要手动重新聚焦。这段时间不能计入新一轮的稳定时长。
    struct FocusStability {
        private var since: ContinuousClock.Instant?

        mutating func observe(
            _ resolution: Resolution, sameAsLast: Bool,
            at now: ContinuousClock.Instant = .now
        ) -> Duration {
            guard resolution == .field || resolution == .canvas else {
                since = nil
                return .zero
            }
            guard sameAsLast, let since else {
                self.since = now
                return .zero
            }
            return now - since
        }
    }

    /// 按目标类型决定何时开始检查，以及需要多长时间确认焦点稳定。
    ///
    /// 网页可能先暴露外层容器，稍后才报告内部编辑框。Sublime 的自绘文稿则可能
    /// 始终只报告窗口本身。即使提前检查，也必须通过 `resolve` 对窗口和控件的核对。
    enum FocusTiming {
        case standard, sublimeText, originalField

        static func forSource(
            bundleID: String?, kind: ContentKind, container: Bool, hasWindow: Bool,
            identifiedEditor: Bool = false
        ) -> Self {
            guard hasWindow else { return .standard }
            // 已记录到具体输入框时，可以在应用激活后立即核对它。图片和富文本
            // 与文字走相同的焦点核对，剪贴板写入后的等待时间仍保持不变。
            if identifiedEditor, InsertionTarget.usesSystemPaste(bundleID) { return .originalField }
            guard kind == .text, container, let bundleID,
                InsertionTarget.sublimeIDs.contains(bundleID.lowercased())
            else { return .standard }
            return .sublimeText
        }

        /// 即便是同一进程，也不能给新的控件、关联容器或刚出现的输入框缩短等待。
        func verified(_ resolution: Resolution, sameField: Bool) -> Self {
            guard sameField else { return .standard }
            switch (self, resolution) {
            case (.originalField, .field), (.sublimeText, .canvas): return self
            default: return .standard
            }
        }

        /// 首次读取和允许写入是两个时刻。Sublime 回到前台时就能记录第一份只读快照，
        /// 第二次采样仍要在至少 20ms 后。这样前台等待与画布稳定计时可以重叠。
        /// 可核对原编辑框时也立即采样，仍要求它连续稳定 40ms。网页外层容器
        /// 或新出现的控件无法通过 verified，继续沿用原有的等待条件。
        func firstProbeDelay(custom: Bool) -> Duration {
            if self != .standard { return .zero }
            return custom ? .milliseconds(70) : .milliseconds(20)
        }

        var minimumActive: Duration { self == .sublimeText ? minimumStable : .milliseconds(300) }
        var minimumStable: Duration { self == .sublimeText ? .milliseconds(20) : .milliseconds(160) }
        var pasteboardDelay: Duration {
            self == .sublimeText ? .milliseconds(10) : TemporaryPasteboard.defaultSettleDelay
        }
    }

    /// 根据两次观察决定下一步。原来有具体编辑框时，只能回到该框。
    /// 原来只能看到容器时，才考虑同一页面上的编辑区，且仅限已适配的应用。
    static func resolve(
        sameWindow: Bool, sameField: Bool, originalEditor: Bool,
        originalContainer: Bool, currentEditor: Bool, currentContainer: Bool,
        blocked: Bool, custom: Bool, withinOriginalPage: Bool = false
    ) -> Resolution {
        guard !blocked, sameWindow else { return .wait }
        if originalEditor {
            if sameField && currentEditor { return .field }
            return currentContainer ? .refocus : .wait
        }
        // 容器消失后，浏览器地址栏也可能成为活动输入框。只接受原页面下的真实编辑器。
        if currentEditor && (sameField || (custom && originalContainer && withinOriginalPage)) { return .field }
        // Electron 在归还焦点时可能先后报告网页和它内部的分组。只接受同一容器或
        // 直接祖先链上可核对的容器，不能仅凭同一个进程或窗口向其他网页发送内容。
        if custom && originalContainer && currentContainer && (sameField || withinOriginalPage) { return .canvas }
        return .wait
    }

    /// “已回到前台”不意味着网页已经恢复键盘焦点。若在容器到输入框的过渡期借用
    /// 剪贴板，最后一次焦点检查会把刚出现的输入框误判为用户切走，从而取消投递。
    /// 每次目标改变重新计时。已适配的网页编辑框需要连续稳定 40 毫秒，网页容器
    /// 则需更长时间等待内部编辑框出现。此时仍未改动剪贴板或向应用发送粘贴命令。
    static func settled(
        _ resolution: Resolution, custom: Bool, activeFor: Duration,
        unchangedFor: Duration, timing: FocusTiming = .standard
    ) -> Bool {
        switch resolution {
        case .field: return !custom || unchangedFor >= .milliseconds(40)
        case .canvas: return custom && activeFor >= timing.minimumActive && unchangedFor >= timing.minimumStable
        case .refocus: return !custom || activeFor >= .milliseconds(200)
        case .wait: return false
        }
    }

    // MARK: - 等待原应用恢复并准备输入

    /// 返回仅对本轮原窗口和控件有效的写入方式。
    ///
    /// 在原应用重新获得前台、编辑器恢复和临时粘贴之间，焦点都可能再次切换。
    /// 因此返回值还保留核对焦点的闭包，调用方不能将它缓存到下一轮面板中复用。
    /// 可重试的准备阶段不会写入正文，实际写入交给 `TextInsertion`。
    func readyInput(state: AppState, for kind: ContentKind) async throws -> TextInsertion {
        guard let origin, !origin.blocked else {
            insertionLog.notice("Source focus unavailable or protected")
            throw TextInsertion.Failure.focus
        }
        let pid = application.processIdentifier
        let sourceTiming = FocusTiming.forSource(
            bundleID: application.bundleIdentifier, kind: kind,
            container: origin.container, hasWindow: origin.window != nil || origin.canvasID != nil,
            identifiedEditor: origin.editor && origin.field != nil)
        let firstProbe = sourceTiming.firstProbeDelay(custom: usesCustomEditor)
        var activeSince: ContinuousClock.Instant?
        var lastFocus: Focus?
        var stability = FocusStability()
        var requestedRefocus = false
        // 仅在最终未就绪时记录最后一个阶段，不记录输入框名称、窗口标题或正文。
        var stage = "activation"
        defer {
            if stage != "ready" { insertionLog.notice("Focus check stopped at \(stage, privacy: .public)") }
        }
        return try await TextInsertion.waitForReadyInput(timeout: .milliseconds(usesCustomEditor ? 1400 : 750)) {
            guard AXIsProcessTrusted() else { throw TextInsertion.Failure.permission }
            guard !application.isTerminated, !IsSecureEventInputEnabled() else { throw TextInsertion.Failure.focus }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            if let front, front != pid, front != ProcessInfo.processInfo.processIdentifier {
                throw CancellationError()
            }
            guard front == pid, application.isActive else {
                stage = "activation"
                activeSince = nil
                lastFocus = nil
                throw TextInsertion.Failure.focus
            }
            // 浏览器成为前台后通常还会发生一次页面 focus 事件。不要在第一个前台通知中发按键。
            let now = ContinuousClock.now
            let start = activeSince ?? now
            activeSince = start
            let elapsed = now - start
            guard elapsed >= firstProbe else { throw TextInsertion.Failure.focus }
            guard let focused = Focus(app: app, canvasPID: canvasPID) else {
                stage = "accessibility-read"
                lastFocus = nil
                throw TextInsertion.Failure.focus
            }
            let sameField = origin.sameElement(as: focused)
            let sameWindow = origin.sameWindow(as: focused)
            guard sameWindow, !focused.blocked else {
                stage = sameWindow ? "protected" : "window-changed"
                lastFocus = nil
                throw TextInsertion.Failure.focus
            }
            let related =
                usesCustomEditor && origin.container && !sameField
                && ((focused.editor && focused.belongsToPage(of: origin))
                    || (focused.container && focused.field != nil
                        && (focused.belongsToPage(of: origin)
                            || (origin.field != nil && origin.belongsToPage(of: focused)))))
            let disposition = Self.resolve(
                sameWindow: sameWindow, sameField: sameField, originalEditor: origin.editor,
                originalContainer: origin.container, currentEditor: focused.editor,
                currentContainer: focused.container, blocked: focused.blocked, custom: usesCustomEditor,
                withinOriginalPage: related
            )
            stage = disposition == .wait ? "control-changed" : "stabilizing"
            let timing = sourceTiming.verified(disposition, sameField: sameField)
            // 提早采样时若发现其他控件，不能把这次读取算进它的稳定时间。
            // 例如 Sublime 的查找框此时刚获得焦点，仍需遵守普通控件的等待条件。
            guard elapsed >= timing.firstProbeDelay(custom: usesCustomEditor) else {
                lastFocus = nil
                throw TextInsertion.Failure.focus
            }
            // 同一对象也可能从容器切换到编辑状态。只有对象和角色都没变才能累计稳定时间。
            // 从第一份快照读取完毕开始计时，慢速 AX 请求本身不能代替第二次确认。
            let unchanged =
                lastFocus.map {
                    $0.sameElement(as: focused) && $0.editor == focused.editor && $0.container == focused.container
                } ?? false
            let stableFor = stability.observe(disposition, sameAsLast: unchanged)
            lastFocus = focused
            guard
                Self.settled(
                    disposition, custom: usesCustomEditor, activeFor: elapsed,
                    unchangedFor: stableFor, timing: timing)
            else { throw TextInsertion.Failure.focus }
            switch disposition {
            case .refocus:
                stage = "refocus"
                // 网页在 blur 后会短暂只报告 AXWebArea。仅恢复捕获过的那个控件一次，
                // 下一轮再次核对真实焦点。设置失败时不能对页面上另一个输入框进行粘贴。
                if !requestedRefocus, let field = origin.field, let window = origin.window,
                    let owner = Self.element(field, kAXWindowAttribute), CFEqual(window, owner),
                    Self.writable(field, kAXFocusedAttribute)
                {
                    requestedRefocus = true
                    _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                }
                throw TextInsertion.Failure.focus
            case .wait:
                throw TextInsertion.Failure.focus
            case .canvas:
                guard origin.window != nil || origin.canvasID != nil else { throw TextInsertion.Failure.focus }
            case .field:
                break
            }

            // 快照、构造按键、异步等待期间都可能切换窗口。每次接触剪贴板和真正投递前
            // 重新验证，焦点一旦转移就不再写入。不能用系统“最新的前台进程”替代原 pid。
            let current = {
                guard !application.isTerminated, application.isActive, AXIsProcessTrusted(),
                    !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                else { return false }
                guard let check = Focus(app: app, canvasPID: canvasPID) else { return false }
                return !check.blocked && focused.sameWindow(as: check) && focused.sameElement(as: check)
                    && (disposition == .canvas ? check.container : check.editor)
            }
            var input = TextInsertion(stillFocused: current, replaceSelection: nil, typeCharacters: nil)
            let maySend = CGPreflightPostEventAccess()
            if !usesCustomEditor, disposition == .field, let field = focused.field {
                let replace: ((String) -> Bool)? =
                    Self.writable(field, kAXSelectedTextAttribute)
                    ? { text in
                        // 长文本单次提交可比只读焦点查询耗时更久，不要因短超时把已写入误判为失败。
                        AXUIElementSetMessagingTimeout(field, 0.25)
                        return AXUIElementSetAttributeValue(
                            field, kAXSelectedTextAttribute as CFString, text as CFString) == .success
                    } : nil
                // 模拟输入保留给明确可编辑且有实际选区的标准控件。对不透明的编辑区只用
                // 应用自己的粘贴命令，不把历史里的字符逐个解释成编辑器的快捷键。
                let canType =
                    maySend && focused.standardText && Self.writable(field, kAXValueAttribute)
                    && Self.selectionRange(field) != nil
                let type: (([UniChar]) -> Bool)? = canType ? { Self.postCharacters($0, to: pid) } : nil
                input = TextInsertion(stillFocused: current, replaceSelection: replace, typeCharacters: type)
            }
            // 只读文档或终端也可能报告 AXTextArea。仅凭角色不允许把带换行的文本送去粘贴。
            let pasteAllowed = usesCustomEditor || input.typeCharacters != nil || focused.explicitlyEditable
            // 已知网页/自绘编辑器会出现 AX 写入返回 success、页面却完全未收到事件的情形。
            // 这类控件始终走同一个粘贴命令。权限缺失要明确报告，不能默默换回 AX 写入。
            if pasteAllowed {
                input.prefersPaste = usesCustomEditor || disposition == .canvas
                input.canBatchPaste = { state.canBatchPaste }
                input.paste = { content in
                    // 投递返回值仅代表请求状态。部分编辑器能提供独立的光标反馈，
                    // 在剪贴板恢复后再次检查同一控件。绝不读取正文或把位置写入日志。
                    let before = content.kind == .text ? focused.field.flatMap(Self.selectionRange) : nil
                    var uncertain = false
                    do {
                        try await state.pasteTemporarily(
                            content, settleDelay: timing.pasteboardDelay, stillFocused: current
                        ) {
                            let version = state.clipboardVersion
                            return try PasteCommand.deliver(
                                to: pid, application: app, stillFocused: current,
                                unchanged: { state.clipboardVersion == version })
                        }
                    } catch TextInsertion.Failure.uncertain {
                        uncertain = true
                    }
                    try Task.checkCancellation()
                    let after = before != nil && current() ? focused.field.flatMap(Self.selectionRange) : nil
                    let matched = Self.caretMatchesInsertion(
                        before: before, after: after, length: content.text.utf16.count)
                    if before != nil && after != nil {
                        insertionLog.notice("Caret matches expected paste position: \(matched, privacy: .public)")
                    } else {
                        insertionLog.notice("Caret feedback unavailable")
                    }
                    // 编辑器也可能改写换行、自动缩进或根本不提供选区。位置不符不代表
                    // 没有插入，不能重发。仅在菜单报错且缺少光标反馈时报告未确认。
                    if uncertain && !matched { throw TextInsertion.Failure.uncertain }
                }
            }
            if input.paste == nil && input.replaceSelection == nil && input.typeCharacters == nil {
                throw maySend ? TextInsertion.Failure.unsupported : TextInsertion.Failure.permission
            }
            stage = "ready"
            insertionLog.notice("Original focus restored. Prefer paste: \(input.prefersPaste, privacy: .public)")
            return input
        }
    }

    /// 一次只投递一组已按完整字符切分的 UTF-16 单元。
    /// 返回 true 表示按键已投递到指定进程，无法保证目标控件已接收或保存内容。
    private static func postCharacters(_ units: [UniChar], to pid: pid_t) -> Bool {
        guard CGPreflightPostEventAccess(), !IsSecureEventInputEnabled(),
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
            let source = CGEventSource(stateID: .privateState),
            let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.postToPid(pid)
        }
        return true
    }

    // MARK: - 窗口与控件快照

    /// 只读取辅助功能元数据，不获取 AXValue 或 AXSelectedText 的内容。
    /// 网页节点可能由独立渲染进程提供，因此以来源应用返回的窗口和焦点对象作为依据。
    @MainActor private struct Focus {
        let window: AXUIElement?
        let field: AXUIElement?
        let blocked: Bool
        let standardText: Bool
        let editor: Bool
        let container: Bool

        let explicitlyEditable: Bool
        let canvasID: CGWindowID?

        init?(app: AXUIElement, canvasPID: pid_t?) {
            // 合并同一个对象的属性读取，避免每按一次快捷键都同步跨进程往返十余次。
            // 区分“确实不提供焦点”和“应用繁忙、读取超时”，后者绝不能降级为窗口粘贴。
            guard
                let source = attributes(
                    app,
                    [
                        kAXFocusedUIElementAttribute, kAXFocusedWindowAttribute,
                        kAXMainWindowAttribute,
                    ])
            else { return nil }
            let control = asElement(source[kAXFocusedUIElementAttribute])
            let active = asElement(source[kAXFocusedWindowAttribute]) ?? asElement(source[kAXMainWindowAttribute])
            guard
                let info = attributes(
                    control,
                    [
                        kAXWindowAttribute, kAXRoleAttribute, kAXSubroleAttribute,
                        kAXEnabledAttribute, "AXReadOnly", "AXEditable",
                    ])
            else { return nil }
            let owner = asElement(info[kAXWindowAttribute])
            let window = active ?? owner
            self.window = window
            guard let windowInfo = attributes(window, [kAXSubroleAttribute, kAXRoleAttribute, kAXModalAttribute])
            else { return nil }
            let role = info[kAXRoleAttribute] as? String
            let subrole = info[kAXSubroleAttribute] as? String
            let windowKind = windowInfo[kAXSubroleAttribute] as? String
            let invalidWindow = active.flatMap { first in owner.map { !CFEqual(first, $0) } } ?? false
            blocked =
                invalidWindow || info[kAXEnabledAttribute] as? Bool == false || info["AXReadOnly"] as? Bool == true
                || subrole == kAXSecureTextFieldSubrole || role == kAXSecureTextFieldSubrole
                || windowKind == kAXDialogSubrole || windowKind == kAXSystemDialogSubrole
                || windowInfo[kAXRoleAttribute] as? String == kAXSheetRole
                || windowInfo[kAXModalAttribute] as? Bool == true
            // 自绘编辑器前后可能分别给出“无控件”和“窗口自身”。二者仅在确实是同一
            // 个窗口时等价，不能把任意两个不同的网页或输入框归为同一个目标。
            if let control, let window, CFEqual(control, window) { field = nil } else { field = control }
            canvasID = window == nil ? canvasPID.flatMap(Self.frontWindowID) : nil
            standardText = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role ?? "")
            explicitlyEditable = info["AXEditable"] as? Bool == true
            editor = standardText || explicitlyEditable || field.map { writable($0, kAXSelectedTextAttribute) } == true
            container =
                !editor
                && [
                    nil, kAXWindowRole, kAXGroupRole, kAXScrollAreaRole, kAXSplitGroupRole,
                    kAXUnknownRole, "AXWebArea", "AXLayoutArea",
                ].contains(role)
        }

        /// 不获取截图或窗口标题，只对没有 AX 窗口的兼容编辑器核对最前面普通窗口的编号。
        private static func frontWindowID(_ pid: pid_t) -> CGWindowID? {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            let windows = list as? [[String: Any]] ?? []
            let window = windows.first {
                $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0
            }
            return window?[kCGWindowNumber as String] as? CGWindowID
        }

        /// 仅在容器变成具体编辑框的少数情形向上查找父节点。地址栏没有 AXWebArea 祖先。
        /// 有明确原容器时要求命中它本身，避免从同窗的另一个标签页、搜索栏或弹窗串写。
        func belongsToPage(of source: Self) -> Bool {
            var node = field
            for _ in 0..<16 {
                guard let child = node, let info = attributes(child, [kAXRoleAttribute, kAXParentAttribute])
                else { return false }
                if let old = source.field, CFEqual(child, old) { return true }
                if source.field == nil && info[kAXRoleAttribute] as? String == "AXWebArea" { return true }
                if info[kAXRoleAttribute] as? String == kAXWindowRole { break }
                node = asElement(info[kAXParentAttribute])
            }
            return false
        }

        func sameWindow(as other: Self) -> Bool {
            if let window { return other.window.map { CFEqual(window, $0) } == true }
            if let canvasID { return canvasID == other.canvasID }
            return editor && sameElement(as: other)
        }

        func sameElement(as other: Self) -> Bool {
            if let field { return other.field.map { CFEqual(field, $0) } == true }
            return other.field == nil
        }
    }

    // MARK: - 辅助功能属性读取与光标反馈

    private static func asElement(_ value: AnyObject?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// 批量查询时每项都可能是 AXError。可选属性不支持时跳过，实际通信失败则整轮作废。
    private static func attributes(_ object: AXUIElement?, _ keys: [String]) -> [String: AnyObject]? {
        guard let object else { return [:] }
        AXUIElementSetMessagingTimeout(object, 0.04)
        var raw: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(object, keys as CFArray, [], &raw)
        if status == .notImplemented || status == .attributeUnsupported {
            // 部分旧控件仅支持单属性查询，仍不把请求超时解释成没有焦点。
            var values: [String: AnyObject] = [:]
            for key in keys {
                var value: CFTypeRef?
                let error = AXUIElementCopyAttributeValue(object, key as CFString, &value)
                guard
                    error == .success || error == .noValue || error == .attributeUnsupported || error == .notImplemented
                else { return nil }
                values[key] = value
            }
            return values
        }
        guard status == .success, let values = raw as? [AnyObject], values.count == keys.count else { return nil }
        var result: [String: AnyObject] = [:]
        for (key, value) in zip(keys, values) {
            if CFGetTypeID(value) == AXValueGetTypeID() {
                var error = AXError.success
                if AXValueGetValue(value as! AXValue, .axError, &error) {
                    if error == .cannotComplete || error == .invalidUIElement || error == .apiDisabled { return nil }
                    continue
                }
            }
            if !(value is NSNull) { result[key] = value }
        }
        return result
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = attribute(parent, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func writable(_ element: AXUIElement, _ key: String) -> Bool {
        var enabled = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, key as CFString, &enabled) == .success && enabled.boolValue
    }

    /// 插入点和选区替换都从原选区起始处计算。AX 使用 UTF-16 偏移。
    /// 仅用于判断光标反馈，既不覆盖选区，也不推断网页最终保存的文本。
    static func caretMatchesInsertion(before: NSRange?, after: NSRange?, length: Int) -> Bool {
        guard let before, let after, length > 0, before.location >= 0, after.length == 0,
            after.location > before.location, after.location != NSNotFound
        else { return false }
        return after.location - before.location == length
    }

    private static func selectionRange(_ field: AXUIElement) -> NSRange? {
        guard let selection = attribute(field, kAXSelectedTextRangeAttribute),
            CFGetTypeID(selection) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(selection as! AXValue, .cfRange, &range),
            range.location >= 0, range.location != NSNotFound, range.length >= 0
        else { return nil }
        return NSRange(location: range.location, length: range.length)
    }
}
