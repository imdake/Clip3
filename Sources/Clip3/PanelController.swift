import AppKit
import ApplicationServices
import Carbon.HIToolbox
import OSLog
import SwiftUI

#if SWIFT_PACKAGE
import Clip3Core
#endif

// MARK: - 历史窗口与搜索输入

/// 为无标题栏的历史面板提供键盘焦点，管理多次打开时复用的搜索框编辑器。
/// 历史面板必须真正成为键窗口。仅把非激活面板放到最前时，它可能看起来
/// 已经有光标，但键盘事件仍由文本编辑等原应用接收。只有提示浮窗无需激活。
final class HistoryPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    static func makeHistoryWindow() -> HistoryPanel {
        let window = HistoryPanel(
            contentRect: NSRect(x: 0, y: 0, width: 410, height: 540),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = false
        return window
    }

    /// orderOut 只是把窗口从屏幕上移走，并不保证文本框归还了共享的编辑器。
    /// 在本轮结束时释放它。否则下次激活应用时旧编辑器还可能发出失焦回调，
    /// 尤其是连续选择同一条内容、搜索框的值始终没变的时候。
    func endSearchForDismissal() {
        guard let field = initialFirstResponder as? HistorySearchField.Input, field.window === self,
            let editor = field.currentEditor() as? NSTextView, editor === firstResponder
        else { return }
        if editor.hasMarkedText() { _ = field.abortEditing() }
        if !makeFirstResponder(nil) { endEditing(for: field) }
    }

    /// 复用面板时，SwiftUI 可能还没把清空后的 query 同步给 NSTextField。
    /// 只在重新打开前清理，切换类型和列表重绘都不会丢失用户正在编辑的文字。
    func resetSearchForPresentation() {
        guard let field = initialFirstResponder as? HistorySearchField.Input, field.window === self else { return }
        if field.currentEditor() != nil { _ = field.abortEditing() }
        field.stringValue = ""
    }

    /// 编辑 NSTextField 时，真正接收按键的是窗口共享的 NSTextView（field editor）。
    /// 已经在编辑时必须原样保留光标、选区和输入法候选，不重复选中整个查询。
    @discardableResult
    func focusSearch() -> Bool {
        guard attachedSheet == nil, let field = initialFirstResponder as? HistorySearchField.Input,
            field.window === self, field.isEnabled, field.isEditable
        else { return false }
        if let editor = field.currentEditor(), firstResponder === editor { return true }
        guard makeFirstResponder(field) else { return false }
        return field.currentEditor().map { firstResponder === $0 } ?? false
    }
}

// MARK: - 面板会话

/// 同一扇 NSPanel 会反复显示，但目标只能属于某一次显示。
/// 一次插入需要在面板关闭后继续等编辑器响应、恢复剪贴板，期间下一轮可能已经开始。
/// 用引用标识每一轮，即使两次都是同一个 PID、同一个文稿，也不能互相清理状态。
@MainActor
struct PanelSessions<Destination> {
    final class Session {
        let destination: Destination?
        var pendingGeneratedText: String?
        init(destination: Destination?) { self.destination = destination }
    }

    /// 当前能接收搜索和选择操作的面板会话，收起窗口前即清空。
    private(set) var current: Session?
    /// 用户选择了插入且面板已经收起，仍需识别此后发生的外部点击。
    private(set) var returning: Session?
    private var dismissedAt: TimeInterval = 0

    /// 在 AppKit 激活与切换键窗口之前捕获原目标。没有来源的面板仍可以复制、预览，
    /// 但绝不沿用上次的目标，尤其不能把文字插到另一个文稿里。
    mutating func begin(_ destination: Destination?) -> Session {
        let session = Session(destination: destination)
        returning = nil
        current = session
        return session
    }

    /// 必须先脱离当前轮次，再 orderOut。后者会同步触发 windowDidResignKey，
    /// 此时面板已经没有待关闭的轮次，不能再次关闭或取消正在归还焦点的任务。
    mutating func dismiss(
        _ session: Session, forInsertion: Bool = false,
        at time: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard current === session else { return false }
        session.pendingGeneratedText = nil
        current = nil
        if forInsertion {
            returning = session
            dismissedAt = time
        }
        return true
    }

    mutating func finish(_ session: Session) {
        if returning === session { returning = nil }
    }

    /// AI 结果页的关闭动画可能跨过几轮主循环。只允许原面板消费一次结果，
    /// 同一个应用下次唤起的新面板也不能复用上一轮的文字。
    func takeGeneratedText(for session: Session) -> String? {
        guard current === session else { return nil }
        defer { session.pendingGeneratedText = nil }
        return session.pendingGeneratedText
    }

    /// 全局鼠标事件可能延后才交给主线程。分界必须取面板收起时刻，不能取面板
    /// 打开时刻。点击历史正文发生在两者之间，即使晚到也不能取消它自己发起的插入。
    func acceptsOutsideClick(at time: TimeInterval) -> Bool {
        returning != nil && time > dismissedAt
    }

    /// 键窗口交接中 keyWindow 可能暂时为空。如果进程还在前台，也没有其他
    /// 窗口接管键盘，就不能把这段空档当成用户取消。等待明确的离开信号。
    func shouldDismissAfterResign(
        _ session: Session, visible: Bool, key: Bool, sheet: Bool,
        appActive: Bool, anotherWindow: Bool
    ) -> Bool {
        current === session && visible && !key && !sheet && (!appActive || anotherWindow)
    }
}

// MARK: - 面板控制器

/// 协调历史面板、预览窗口和原应用之间的键盘交接。
///
/// 面板在每次唤起时捕获插入目标。用户选定操作后，先核对会话，再由
/// `InsertionTarget` 核对原编辑器。复用的 NSPanel 本身不能标识某一次用户操作。
@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    private let state: AppState
    private let panel: HistoryPanel
    private typealias Session = PanelSessions<InsertionTarget>.Session
    private var sessions = PanelSessions<InsertionTarget>()
    // 只在刚打开、尚未接管键盘的短暂区间允许补一次 makeKey。
    // 隐藏窗口、被其他应用取代或用户已经开始输入后均不再切换键窗口。
    private var awaitingSearchFocus = false
    private var activationObserver: NSObjectProtocol?
    private var outsideClickMonitor: Any?
    private var actionTask: Task<Void, Never>?
    private var toast: NSPanel?
    private var toastTask: Task<Void, Never>?
    private var previews: [UUID: ContentPreviewController] = [:]
    var showSettings: (() -> Void)?

    var isVisible: Bool { panel.isVisible }
    var hasVisiblePreview: Bool { previews.values.contains { $0.window?.isVisible == true } }

    init(state: AppState) {
        self.state = state
        panel = .makeHistoryWindow()
        super.init()
        panel.title = L("Clip3 剪贴板历史")
        // 拖动由 HistoryPanelView 标题区中的 WindowDragArea 发起。
        // 不启用全背景拖动，防止用户在搜索框选字或点击列表时意外移动整个窗口。
        panel.isMovable = true
        panel.isMovableByWindowBackground = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        let root = HistoryPanelView(
            state: state,
            select: { [weak self] id, action in
                self?.select(id, action: action)
            }, insertText: { [weak self] text in self?.insertGeneratedText(text) },
            preview: { [weak self] entry in self?.showPreview(entry) },
            settings: { [weak self] in
                self?.hide()
                self?.showSettings?()
            },
            dismiss: { [weak self] in self?.dismissToSource() },
            focusSearch: { [weak self] in self?.focusVisibleSearch() })
        let hosting = NSHostingView(rootView: LocalizedRoot { root })
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 16
        hosting.layer?.masksToBounds = true
        panel.contentView = hosting
        // 首次按快捷键时输入框就应已挂接到窗口，无需等待 SwiftUI 的 onAppear。
        hosting.layoutSubtreeIfNeeded()

        // 用户主动切到其他应用时，取消回填。不能把后续激活的第三方应用
        // 当作这次历史面板的新目标，也不能在它上面重新抢回搜索焦点。
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                application.processIdentifier != ProcessInfo.processInfo.processIdentifier
            else { return }
            MainActor.assumeIsolated {
                // 正在等待输入框恢复时，用户切到第三个应用就取消，不能把文字写到新窗口。
                guard let self else { return }
                if let target = (self.sessions.current ?? self.sessions.returning)?.destination,
                    target.application.processIdentifier != application.processIdentifier
                {
                    self.actionTask?.cancel()
                }
            }
        }
        // 窗口可见时以实际的应用切换或其他键窗口为准。全局鼠标回调是异步的，
        // 不能据此推断刚刚点的是历史列表外部，更不能在按钮操作派发前清掉目标。
        // 仅在面板已经关闭、等待原输入框恢复期间，用它取消用户已离开的插入。
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.sessions.acceptsOutsideClick(at: event.timestamp) else { return }
                insertionLog.notice("Insertion cancelled by a click after dismissal")
                self.actionTask?.cancel()
            }
        }
    }

    // MARK: - 唤起、焦点交接与收起

    /// 再次唤起会取消尚未发送的旧插入任务，防止用户已开始下一次操作时才插入旧内容。
    func toggle(source: NSRunningApplication? = nil) {
        if panel.isVisible {
            dismissToSource()
            return
        }
        actionTask?.cancel()
        toast?.orderOut(nil)
        // 快捷键和状态栏菜单都在事件发生时捕获来源。再次核对以后才查询原窗口；
        // 如果期间已经切换到另一个应用，就放弃本轮插入，仍可正常复制和预览。
        let external = externalFrontmostApplication() ?? focusedExternalApplication()
        let origin = Self.sourcePID(
            event: source?.processIdentifier, current: external?.processIdentifier,
            own: ProcessInfo.processInfo.processIdentifier)
        let original = [source, external].compactMap { $0 }.first { !$0.isTerminated && $0.processIdentifier == origin }
        let session = sessions.begin(original.map { InsertionTarget(application: $0) })
        if session.destination == nil { insertionLog.notice("No verified source at panel presentation") }
        // 在请求激活之前完成搜索重置、回收旧编辑器和布局，避免激活过程与旧编辑器
        // 的 abortEditing 互相嵌套。展示期间不再中途重置首响应者。
        panel.resetSearchForPresentation()
        state.preparePanel()
        positionPanel()
        panel.contentView?.layoutSubtreeIfNeeded()
        guard sessions.current === session else { return }
        awaitingSearchFocus = true
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        focusVisibleSearch()
        // 激活和 SwiftUI 挂接可能跨一个主循环。只补本次面板的焦点，不能在
        // 用户已关闭、重开、点击其他应用或弹出确认框后再次使 Clip3 成为前台。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sessions.current === session else { return }
            self.completeActivation()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { focusVisibleSearch() }

    func completeActivation() {
        guard awaitingSearchFocus, NSApp.isActive, panel.isVisible, panel.attachedSheet == nil else { return }
        // 设置页一直开着时，应用激活的最后一步可能先把设置窗口恢复成键窗口。
        // 仅为这次快捷键请求纠正一次，之后不再与用户主动选择的窗口争抢键盘。
        if !panel.isKeyWindow { panel.makeKey() }
        focusVisibleSearch()
    }

    /// 激活进程和切换键窗口是独立事件，两者中的后一个负责落实键盘焦点。
    func focusVisibleSearch() {
        guard NSApp.isActive, panel.isVisible, panel.isKeyWindow, panel.attachedSheet == nil else { return }
        if panel.focusSearch() { awaitingSearchFocus = false }
    }

    func hide() {
        guard let session = sessions.current else { return }
        closePanel(session)
    }

    /// 插入操作需要先关闭面板才能继续，因此只有其他关闭方式才取消当前任务。
    private func closePanel(_ session: Session, forInsertion: Bool = false) {
        guard sessions.dismiss(session, forInsertion: forInsertion) else { return }
        awaitingSearchFocus = false
        if !forInsertion { actionTask?.cancel() }
        panel.endSearchForDismissal()
        panel.orderOut(nil)
    }

    /// 主动取消、关闭或复制后将键盘归还给原应用。插入流程自行管理归还时机。
    /// 打开预览、设置或用户切到其他应用时只收起面板，不隐藏 Clip3 的其他窗口。
    private func dismissToSource() {
        let destination = panel.isKeyWindow && NSApp.isActive ? sessions.current?.destination : nil
        hide()
        if let destination { restoreApplication(destination.application) }
    }

    private func restoreApplication(_ application: NSRunningApplication) {
        // Clip3 此时仍在前台，可以直接把激活权交给原应用。不要额外留下
        // yieldActivation 授权，下一轮 ⌥V 必须是一次独立的激活请求。
        guard !application.isTerminated, let front = NSWorkspace.shared.frontmostApplication,
            front.processIdentifier == ProcessInfo.processInfo.processIdentifier
        else { return }
        if !application.activate(options: []) {
            insertionLog.notice("Source activation request declined")
        }
    }

    /// 预览属于独立标准窗口，不附着在历史面板上，因此可自由移动、调整尺寸。
    /// 同一记录复用已有预览，避免连续点击创建大量重复窗口。
    private func showPreview(_ entry: HistoryEntry) {
        guard state.history.entries.contains(where: { $0.id == entry.id }) else { return }
        hide()
        if let existing = previews[entry.id] {
            NSApp.activate()
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = ContentPreviewController(state: state, entry: entry)
        controller.onClose = { [weak self] in self?.previews[entry.id] = nil }
        previews[entry.id] = controller
        NSApp.activate()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        // 激活应用或快速重新打开同一 NSPanel 时，AppKit 可能先发送失焦、再发获焦。
        // 不能在失焦通知里直接清空目标。下一轮主循环再确认是否真的离开当前面板。
        // 已主动 orderOut 的轮次在上面已解绑，旧回调也不能关闭下一次打开的面板。
        guard (notification.object as? NSWindow) === panel else { return }
        checkDeparture()
    }

    /// 此方法由应用失活和键窗口变化共同调用。先检查会话再收起窗口，
    /// 防止旧面板的失活通知晚于下一次热键。主动插入时 current 已经解绑。
    func checkDeparture() {
        guard let session = sessions.current, panel.isVisible, panel.attachedSheet == nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sessions.current === session else { return }
            let anotherWindow = NSApp.keyWindow.map { $0 !== self.panel } ?? false
            guard
                self.sessions.shouldDismissAfterResign(
                    session, visible: self.panel.isVisible, key: self.panel.isKeyWindow,
                    sheet: self.panel.attachedSheet != nil, appActive: NSApp.isActive,
                    anotherWindow: anotherWindow)
            else { return }
            insertionLog.notice("Panel dismissed after confirmed focus change")
            self.closePanel(session)
        }
    }

    // MARK: - 键盘导航与确认

    /// 返回是否消费该按键。中文输入法组词期间必须先交给输入法处理，
    /// 否则回车确认候选字会被错误解释为“执行选中项”。
    func handleKey(_ event: NSEvent) -> Bool {
        guard panel.isVisible, event.window === panel, panel.attachedSheet == nil else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        if event.keyCode == 36 || event.keyCode == 76 {
            // 按住回车产生的重复事件不能启动第二次异步复制，也不能取消第一次插入。
            guard modifiers.isEmpty || modifiers == .command else { return false }
            if !event.isARepeat {
                Self.performReturn(in: state, insertText: modifiers == .command, select: select, preview: showPreview)
            }
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 53:
            dismissToSource()
            return true
        case 125:
            state.moveSelection(1)
            return true
        case 126:
            state.moveSelection(-1)
            return true
        default: return false
        }
    }

    /// 回车与单击共用同一个操作。⌘↩ 始终只插入文字，图片不隐式使用 OCR。
    /// 按 ID 在当前筛选结果中重新查找，避免搜索、删除或后台刷新后操作了另一条记录。
    static func performReturn(
        in state: AppState, insertText: Bool, select: (UUID, HistoryAction) -> Void,
        preview: (HistoryEntry) -> Void
    ) {
        guard let entry = state.filteredEntries.first(where: { $0.id == state.selectedID }) else { return }
        if insertText {
            if entry.canInsertText { select(entry.id, .insertText) }
        } else {
            state.historyClickAction.perform(entry, select: select, preview: preview)
        }
    }

    // MARK: - 来源应用与面板位置

    private func externalFrontmostApplication() -> NSRunningApplication? {
        guard let application = NSWorkspace.shared.frontmostApplication,
            application.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return nil }
        return application
    }

    /// 只合并本轮事件和激活之前的两次采样，不保留“上一个用过的应用”。
    /// 任意一次暂时读不到前台时允许使用另一份，明确冲突时绝不改投另一个进程。
    static func sourcePID(event: pid_t?, current: pid_t?, own: pid_t) -> pid_t? {
        let captured = event == own ? nil : event
        let active = current == own ? nil : current
        if let captured, let active, captured != active { return nil }
        return captured ?? active
    }

    /// 部分快速切换下工作区的前台状态尚未刷新。仅当 Clip3 没有自己的输入焦点时，
    /// 用系统当前的焦点应用交叉核对。没有许可就跳过，不因复制或预览请求额外权限。
    private func focusedExternalApplication() -> NSRunningApplication? {
        // 连续热键时 NSApp 可能仍标记为 active，而历史面板已退出、原编辑器已重新
        // 获得键盘。此时允许核对系统实际的焦点应用。Clip3 自己有键窗口时不做猜测。
        guard !NSApp.isActive || NSApp.keyWindow == nil,
            AXIsProcessTrusted(), !IsSecureEventInputEnabled()
        else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.04)
        var value: CFTypeRef?
        var pid: pid_t = 0
        guard AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID(),
            AXUIElementGetPid(value as! AXUIElement, &pid) == .success,
            pid > 0, pid != ProcessInfo.processInfo.processIdentifier
        else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }

    /// 根据鼠标所在屏幕定位，并限制窗口四边，兼容多屏不同坐标原点和菜单栏高度。
    private func positionPanel() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        guard let screen else { return }
        let area = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let size = panel.frame.size
        let x = min(max(mouse.x - 32, area.minX), area.maxX - size.width)
        let y = min(max(mouse.y - size.height - 14, area.minY), area.maxY - size.height)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // MARK: - 历史操作与 AI 结果插入

    /// 单击、回车和菜单操作按记录 ID 分派，只有显式复制成功才提示“已复制”。
    /// AI 结果可能还未存入历史，单独等待结果页退出后再进入共用的插入流程。
    private func select(_ id: UUID, action: HistoryAction) {
        guard let session = sessions.current else {
            insertionLog.notice("Selection arrived after panel dismissal")
            return
        }
        if action.isInsertion { insertionLog.notice("History insertion selected") }
        session.pendingGeneratedText = nil
        actionTask?.cancel()
        actionTask = Task { @MainActor [weak self] in
            guard let self, self.sessions.current === session else {
                insertionLog.notice("Selection no longer belongs to the current panel")
                return
            }
            do {
                try await action.perform(id: id, in: state) { content in
                    try await self.insert(content, session: session, sourceID: id)
                }
                if !action.isInsertion, sessions.current === session {
                    dismissToSource()
                    showToast(L("已复制"), symbol: "checkmark")
                }
            } catch {
                if action.isInsertion {
                    let reason = (error as? TextInsertion.Failure).map { String(describing: $0) } ?? "cancelled"
                    insertionLog.notice("Insertion stopped: \(reason, privacy: .public)")
                }
                if !Task.isCancelled, !(error is CancellationError) {
                    showToast(error.localizedDescription, symbol: "exclamationmark.triangle")
                }
            }
        }
    }

    private func insertGeneratedText(_ text: String) {
        guard !text.isEmpty, let session = sessions.current else { return }
        actionTask?.cancel()
        session.pendingGeneratedText = text
        // SwiftUI 更新绑定时，AppKit 可能已移除结果页，也可能仍在播放动画。
        // 两种顺序都交给同一入口，避免写死动画时长，也不重复投递。
        if panel.attachedSheet == nil { resumeGeneratedText(for: session) }
    }

    func windowDidEndSheet(_ notification: Notification) {
        guard (notification.object as? NSWindow) === panel, let session = sessions.current,
            session.pendingGeneratedText != nil
        else { return }
        resumeGeneratedText(for: session)
    }

    private func resumeGeneratedText(for session: Session) {
        // 等通知栈退回，再确认面板仍持有本轮会话且没有切换到别的窗口。
        // 等待过程中用户若取消、切走或选择另一条记录，不允许回抢键盘。
        actionTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, let text = sessions.takeGeneratedText(for: session) else { return }
            guard panel.isVisible, panel.attachedSheet == nil, NSApp.isActive,
                NSApp.keyWindow == nil || NSApp.keyWindow === panel
            else {
                checkDeparture()
                return
            }
            do {
                try await insert(.plainText(text), session: session)
            } catch {
                if !Task.isCancelled, !(error is CancellationError) {
                    showToast(error.localizedDescription, symbol: "exclamationmark.triangle")
                }
            }
        }
    }

    /// 归还键盘并在本轮捕获的编辑器中插入一次。成功时不弹提示。
    ///
    /// 历史记录在等待焦点期间仍可能被删除或淘汰，因此在实际交给编辑器前
    /// 需要重新核对 `sourceID`。直接插入 AI 输出无需先将结果保存为历史记录。
    private func insert(_ content: ClipboardContent, session: Session, sourceID: UUID? = nil) async throws {
        try Task.checkCancellation()

        guard sessions.current === session else { throw CancellationError() }
        guard panel.attachedSheet == nil, let destination = session.destination, !destination.application.isTerminated
        else {
            insertionLog.notice(
                "Insertion stopped before dismissal. Source missing: \(session.destination == nil, privacy: .public)")
            throw TextInsertion.Failure.focus
        }
        state.refreshPermissions()
        guard state.pasteAccess.canInsert else { throw TextInsertion.Failure.permission }
        if let active = externalFrontmostApplication(),
            active.processIdentifier != destination.application.processIdentifier
        {
            insertionLog.notice("Foreground changed before dismissal")
            throw TextInsertion.Failure.focus
        }
        try Task.checkCancellation()
        closePanel(session, forInsertion: true)
        defer { sessions.finish(session) }
        guard sessions.returning === session else { throw CancellationError() }
        // 收起搜索面板后把键盘归还给当时的应用。它成为前台之前不尝试写入。
        restoreApplication(destination.application)
        insertionLog.notice("Panel closed. Waiting for the original editor")
        let input = try await destination.readyInput(state: state, for: content.kind)
        try Task.checkCancellation()
        if let sourceID, !state.history.entries.contains(where: { $0.id == sourceID }) { throw CancellationError() }
        try await input.insert(content)
        state.notice = ""
    }

    // MARK: - 操作反馈与清理

    /// 无激活、无焦点的短暂反馈窗，不改变用户正在操作的应用。
    /// 锚定到刚刚操作的面板上沿附近，而不是屏幕底部或当前鼠标位置。
    /// panel 隐藏后仍保留 frame，所以复制并关闭面板后，提示仍出现在用户视线附近。
    private func showToast(_ text: String, symbol: String) {
        state.notice = text
        toastTask?.cancel()
        toast?.orderOut(nil)
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 350, height: 48),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hasShadow = true
        window.contentView = NSHostingView(
            rootView:
                Label(text, systemImage: symbol).font(.system(size: 12, weight: .medium))
                .padding(14).frame(width: 350, height: 48).background(
                    .regularMaterial, in: RoundedRectangle(cornerRadius: 12)))
        let anchor = panel.frame
        // 面板可能已被用户拖到另一块屏幕。以面板实际所在位置选择屏幕，
        // 不使用鼠标屏幕，防止点击完成后移动鼠标让提示跳到另一块显示器。
        let screen =
            NSScreen.screens.max { first, second in
                let firstOverlap = first.frame.intersection(anchor)
                let secondOverlap = second.frame.intersection(anchor)
                return firstOverlap.width * firstOverlap.height < secondOverlap.width * secondOverlap.height
            } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            let bounds = area.insetBy(dx: 12, dy: 12)
            let size = window.frame.size
            let x = min(max(anchor.midX - size.width / 2, bounds.minX), max(bounds.minX, bounds.maxX - size.width))
            let y = min(max(anchor.maxY - size.height - 12, bounds.minY), max(bounds.minY, bounds.maxY - size.height))
            window.setFrameOrigin(NSPoint(x: x, y: y))
        }
        window.orderFrontRegardless()
        toast = window
        toastTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 2_200_000_000) } catch { return }
            self?.toast?.orderOut(nil)
        }
    }

    func cancelPendingInsertion() {
        sessions.current?.pendingGeneratedText = nil
        actionTask?.cancel()
    }

    func shutdown() {
        // 先复制控制器列表：关闭回调会修改 previews，不能边遍历字典边删除。
        for controller in Array(previews.values) { controller.close() }
        previews.removeAll()
        cancelPendingInsertion()
        toastTask?.cancel()
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        panel.orderOut(nil)
        toast?.orderOut(nil)
    }
}
