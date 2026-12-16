import AppKit
import Combine
import SwiftUI

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 用 AppKit 启动应用，让菜单栏、面板和设置窗口拥有明确的生命周期。
/// SwiftUI 通过 NSHostingView 嵌入窗口；不会为了显示设置而生成常驻主窗口。
@main
enum Clip3App {
    @MainActor static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        application.delegate = delegate
        // NSApplication.delegate 是弱引用，必须让 delegate 在整个事件循环中保持存活。
        withExtendedLifetime(delegate) { application.run() }
    }
}

/// 持有菜单栏、全局快捷键与各窗口共用的应用状态，协调启动、休眠和正常退出。
///
/// 所有 AppKit 事件都在主执行器上处理。历史面板的来源捕获与焦点归还由
/// `PanelController` 管理，设置窗口保持独立，以便用户在授权期间切换应用。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let state = AppState()
    private let hotKeys = HotKeyManager()
    private var panel: PanelController!
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private var keyMonitor: Any?
    private var subscriptions = Set<AnyCancellable>()
    private var sleepObservers: [NSObjectProtocol] = []
    private var openMenuItem: NSMenuItem!
    private var pauseMenuItem: NSMenuItem!
    private var feedbackMenuItem: NSMenuItem!
    private var terminationRequested = false
    private var languageObserver: NSObjectProtocol?
    private var statusPaused: Bool?
    private var settingsHeader: NSTextField?
    // 只在菜单栏的一次交互中暂存来源。Clip3 成为前台后就不能再从
    // frontmostApplication 推断是哪个输入框唤起了它。
    private var menuSource: NSRunningApplication?

    // MARK: - 启动与系统通知

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        panel = PanelController(state: state)
        panel.showSettings = { [weak self] in self?.openSettings() }
        createStatusItem()
        // 原生菜单不会跟随 SwiftUI 的语言环境自动刷新。重建菜单并同步已打开窗口的标题。
        languageObserver = NotificationCenter.default.addObserver(
            forName: .clip3LanguageChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.installMainMenu()
                NSStatusBar.system.removeStatusItem(self.statusItem)
                self.statusItem = nil
                self.createStatusItem()
                self.settingsWindow?.title = L("Clip3 设置")
                self.welcomeWindow?.title = L("欢迎使用 Clip3")
                self.state.notice = ""
                self.state.refreshPermissions()
            }
        }
        hotKeys.onTrigger = { [weak self] source in self?.panel.toggle(source: source) }
        // 当前已注册的组合会被 Carbon 消费，不一定再次出现为本地 keyDown。
        // 录入时按下原组合也应能结束录入，而不是被“暂停唤起”悄悄吞掉。
        hotKeys.onCurrentShortcutWhileSuspended = { [weak self] in
            guard let self, self.state.isRecordingShortcut else { return }
            self.applyShortcut(self.state.shortcut)
        }
        state.shortcutError = hotKeys.register(state.shortcut)
        installLocalKeyMonitor()
        state.start()

        // @Published 在值写入之前发送通知，下一轮主队列才读取完整状态更新菜单。
        state.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateMenu() }
        }.store(in: &subscriptions)

        let center = NSWorkspace.shared.notificationCenter
        sleepObservers.append(
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.state.stop() }
            })
        sleepObservers.append(
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.state.start() }
            })
        if state.showOnboarding { openWelcome() }
    }

    // MARK: - 应用菜单与菜单栏图标

    /// 通过主菜单把剪切、复制、粘贴等标准命令交给 AppKit 响应链。
    /// 焦点位于搜索框或设置文本框时，由对应的编辑器处理这些命令。
    private func installMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: Clip3Brand.name)
        let historyItem = NSMenuItem(title: L("打开历史"), action: #selector(openHistory), keyEquivalent: "")
        historyItem.target = self
        appMenu.addItem(historyItem)
        appMenu.addItem(NSMenuItem(title: L("设置…"), action: #selector(openSettings), keyEquivalent: ","))
        appMenu.addItem(.separator())
        appMenu.addItem(
            NSMenuItem(title: L("退出 Clip3"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
        // 菜单栏常驻应用没有文稿模板自动建立的文件菜单。普通窗口需要在这里
        // 明确注册“关闭”，由 AppKit 根据当前响应链执行本次操作。
        mainMenu.addItem(WindowCloseCommand.fileMenuItem())
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: L("编辑"))
        for (title, action, key) in [
            (L("撤销"), "undo:", "z"), (L("剪切"), "cut:", "x"), (L("复制"), "copy:", "c"),
            (L("粘贴"), "paste:", "v"), (L("全选"), "selectAll:", "a"),
        ] {
            editMenu.addItem(NSMenuItem(title: title, action: Selector(action), keyEquivalent: key))
        }
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
    }

    private func createStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        openMenuItem = NSMenuItem(title: L("打开历史"), action: #selector(openHistory), keyEquivalent: "")
        pauseMenuItem = NSMenuItem(title: L("暂停记录"), action: #selector(toggleRecording), keyEquivalent: "")
        feedbackMenuItem = NSMenuItem(title: L("历史保存在本机"), action: nil, keyEquivalent: "")
        menu.addItem(openMenuItem)
        menu.addItem(pauseMenuItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L("设置…"), action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(feedbackMenuItem)
        menu.addItem(.separator())
        menu.addItem(
            NSMenuItem(title: L("退出 Clip3"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
        statusItem.menu = menu
        updateMenu()
    }

    private func updateMenu() {
        guard statusItem != nil else { return }
        // 菜单栏使用模板单色图，避免跟随应用主题设置而在透明菜单栏背景上失去对比度。
        // 记录中显示笑脸，暂停时显示双竖线。两个状态共用 16pt 画布。
        let paused = !state.recordingEnabled
        if statusPaused != paused || statusItem.button?.image == nil {
            statusPaused = paused
            statusItem.button?.image = Clip3Brand.statusImage(paused: paused)
            statusItem.button?.imagePosition = .imageOnly
            statusItem.button?.imageScaling = .scaleProportionallyDown
        }
        statusItem.button?.toolTip = L(
            "Clip3 · %@ · %@", state.shortcut.display, state.recordingEnabled ? L("正在记录") : L("已暂停"))
        openMenuItem.title = L("打开历史    %@", String(describing: state.shortcut.display))
        pauseMenuItem.title = state.recordingEnabled ? L("暂停记录") : L("恢复记录")
        feedbackMenuItem.title =
            state.notice.isEmpty ? (state.storageError == nil ? L("历史保存在本机") : L("历史保存异常，请查看设置")) : state.notice
        if state.secureInputEnabled, state.storageError == nil {
            feedbackMenuItem.title = L("系统安全输入已开启，快捷键可能暂不可用")
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        let source = NSWorkspace.shared.frontmostApplication
        menuSource = source?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : source
        state.refreshPermissions()
        updateMenu()
    }

    @objc private func openHistory(_ sender: NSMenuItem) {
        // 应用主菜单和状态栏菜单共用这个方法。只有状态栏菜单在打开时捕获了
        // 来源，不能把上一次取消的菜单记住的应用用于本次主菜单操作。
        let source = sender === openMenuItem ? menuSource : nil
        menuSource = nil
        panel.toggle(source: source)
    }
    @objc private func toggleRecording() {
        if state.showOnboarding { openWelcome() } else { state.setRecording(!state.recordingEnabled) }
    }

    // MARK: - 设置与首次使用

    /// 复用设置窗口及其页面状态。失去焦点时保留窗口，只取消尚未完成的快捷键录入。
    @objc func openSettings() {
        panel.hide()
        state.refreshPermissions()
        if settingsWindow == nil {
            let content = SettingsView(
                state: state, beginRecording: { [weak self] in self?.beginShortcutRecording() },
                cancelRecording: { [weak self] in self?.cancelShortcutRecording() },
                restoreDefault: { [weak self] in self?.applyShortcut(.default) },
                titleChanged: { [weak self] title in self?.settingsHeader?.stringValue = title })
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 560),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false
            )
            window.title = L("Clip3 设置")
            // 设置是持续使用的普通窗口，不采用历史浮层的失焦收起行为。
            // 切换到系统设置授权、点击其他应用或隐藏后台应用时，均保留它；
            // 用户仍可通过关闭按钮收起设置，或主动退出整个 Clip3。
            window.hidesOnDeactivate = false
            window.canHide = false
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.toolbarStyle = .unified
            // toolbarStyle 只指定已有工具栏的外观，不会创建工具栏。
            // 必须安装真正的 NSToolbar，AppKit 才会提供标准 unified 标题栏高度，
            // 将红绿灯与页面标题置于同一条垂直中线，避免挤在普通的窄标题栏里。
            let toolbar = NSToolbar(identifier: "Clip3SettingsToolbar")
            toolbar.displayMode = .iconOnly
            toolbar.allowsUserCustomization = false
            toolbar.autosavesConfiguration = false
            window.toolbar = toolbar
            // 当前页面名称放在标题栏右侧列，和详情内容的左边缘对齐。
            // 不在内容区再绘制一遍标题，因此滚动不会把标题一起带走。
            let accessory = NSTitlebarAccessoryViewController()
            accessory.layoutAttribute = .right
            // right 附件的高度由原生标题栏决定；这里只固定详情列的宽度。
            accessory.view = SettingsHeaderBackgroundView(frame: NSRect(x: 0, y: 0, width: 490, height: 52))
            // 内容区的 Divider 无法绘制到原生标题栏中。
            // 在相同的两列边界补上系统竖向分隔线，并随标题栏高度自动伸展，
            // 使侧栏边界从窗口顶部到内容底部连续，明暗主题交由 AppKit 处理。
            let separator = NSBox()
            separator.boxType = .separator
            separator.translatesAutoresizingMaskIntoConstraints = false
            accessory.view.addSubview(separator)
            let header = NSTextField(labelWithString: L("通用"))
            // 页面标题采用 15pt 系统半粗体，与正文的 13pt 区分层级。
            // 根据字体的固有高度垂直居中，不沿用 13pt 时写死的 18pt 文本框，
            // 避免字号放大后中文、繁体和英文标题出现裁切或基线偏移。
            header.font = .systemFont(ofSize: 15, weight: .semibold)
            header.translatesAutoresizingMaskIntoConstraints = false
            accessory.view.addSubview(header)
            NSLayoutConstraint.activate([
                separator.leadingAnchor.constraint(equalTo: accessory.view.leadingAnchor),
                separator.topAnchor.constraint(equalTo: accessory.view.topAnchor),
                separator.bottomAnchor.constraint(equalTo: accessory.view.bottomAnchor),
                separator.widthAnchor.constraint(equalToConstant: 1),
                header.leadingAnchor.constraint(equalTo: accessory.view.leadingAnchor, constant: 20),
                header.trailingAnchor.constraint(equalTo: accessory.view.trailingAnchor, constant: -20),
                header.centerYAnchor.constraint(equalTo: accessory.view.centerYAnchor),
            ])
            settingsHeader = header
            window.addTitlebarAccessoryViewController(accessory)
            // 设置窗口固定内容尺寸，取消边缘缩放、缩放按钮和全屏入口。
            // 用 contentMin/MaxSize 而不是窗口 frame，避免标题栏高度被重复计入。
            window.contentMinSize = NSSize(width: 700, height: 560)
            window.contentMaxSize = NSSize(width: 700, height: 560)
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            window.collectionBehavior.insert(.fullScreenNone)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: LocalizedRoot { content })
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func openWelcome() {
        if welcomeWindow == nil {
            let content = WelcomeView { [weak self] record in
                guard let self else { return }
                state.completeOnboarding(record: record)
                welcomeWindow?.orderOut(nil)
                openSettings()
            }
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 470, height: 470),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = L("欢迎使用 Clip3")
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: LocalizedRoot { content })
            window.center()
            welcomeWindow = window
        }
        NSApp.activate()
        welcomeWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - 快捷键录入与本地按键分发

    /// 录入期间暂停全局快捷键的唤起动作，保留原组合的注册直到新组合注册成功。
    private func beginShortcutRecording() {
        state.shortcutError = nil
        state.isRecordingShortcut = true
        hotKeys.suspended = true
    }

    private func cancelShortcutRecording() {
        state.isRecordingShortcut = false
        hotKeys.suspended = false
    }

    private func applyShortcut(_ shortcut: GlobalShortcut) {
        // HotKeyManager 先成功注册候选键才释放旧键，设置也只能在成功后持久化。
        if let error = hotKeys.register(shortcut) {
            state.shortcutError = error
        } else {
            state.saveShortcut(shortcut)
        }
        cancelShortcutRecording()
    }

    /// 只处理送入 Clip3 的按键。先让窗口处理关闭命令，再检查快捷键录入和面板导航。
    /// 未被消费的事件原样交回 AppKit，保留编辑和输入法行为。
    private func installLocalKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let consumed = MainActor.assumeIsolated {
                // ⌘W 是窗口命令，不能被设置中的快捷键录入吞掉。历史面板采用
                // 无边框样式，没有可供 performClose 触发的系统关闭按钮。
                if WindowCloseCommand.matches(event) {
                    return WindowCloseCommand.handleSpecialWindow(event, keyWindow: NSApp.keyWindow) {
                        self.panel.toggle()
                    }
                }
                if self.state.isRecordingShortcut {
                    if event.keyCode == 53 {
                        self.cancelShortcutRecording()
                    } else if !event.isARepeat {
                        self.applyShortcut(GlobalShortcut(event: event))
                    }
                    return true
                }
                return self.panel.handleKey(event)
            }
            return consumed ? nil : event
        }
    }

    // MARK: - 焦点变化与应用退出

    func windowWillClose(_ notification: Notification) { cancelShortcutRecording() }
    func windowDidResignKey(_ notification: Notification) { cancelShortcutRecording() }
    func applicationDidBecomeActive(_ notification: Notification) { panel?.completeActivation() }
    func applicationDidResignActive(_ notification: Notification) {
        cancelShortcutRecording()
        panel?.checkDeparture()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 先停止新增工作，再等待临时剪贴板归还和历史保存完成。
    ///
    /// 返回 `.terminateLater` 让主运行循环继续处理恢复与保存回调。保存失败时允许
    /// 用户返回设置重试或明确放弃未保存的修改。重复退出请求共用当前决策。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationRequested else { return .terminateLater }
        terminationRequested = true
        panel.cancelPendingInsertion()
        state.stop()
        state.ai.shutdown()
        Task { @MainActor in
            await state.waitForClipboardRestoration()
            await state.waitForPersistence()
            if let error = state.storageError {
                let alert = NSAlert()
                alert.messageText = L("还有历史未能保存")
                alert.informativeText = error + L("\n返回后可在设置中重试；仍然退出可能丢失未保存的修改。")
                alert.addButton(withTitle: L("返回重试"))
                alert.addButton(withTitle: L("仍然退出"))
                NSApp.activate()
                if alert.runModal() == .alertFirstButtonReturn {
                    terminationRequested = false
                    state.start()
                    sender.reply(toApplicationShouldTerminate: false)
                    openSettings()
                    return
                }
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// 从 Finder 再次打开应用时，优先激活已有的交互窗口，避免打断面板操作。
    /// 没有可见窗口时，按引导完成状态展示欢迎页或设置页。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // hasVisibleWindows 可能包含系统为菜单栏创建的辅助窗口，不能据此判断用户是否
        // 真正看得到界面。检查应用自己的交互窗口和独立预览，避免激活预览时被设置抢焦点。
        let hasUserWindow =
            (panel?.isVisible ?? false) || (panel?.hasVisiblePreview ?? false)
            || (settingsWindow?.isVisible ?? false) || (welcomeWindow?.isVisible ?? false)
        guard !hasUserWindow else { return true }
        if state.showOnboarding { openWelcome() } else { openSettings() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let languageObserver { NotificationCenter.default.removeObserver(languageObserver) }
        state.stop()
        state.ai.shutdown()
        hotKeys.shutdown()
        panel.shutdown()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        for observer in sleepObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }
}

// MARK: - 设置标题栏

/// 设置详情标题栏的背景。只覆盖右侧标题区，侧栏继续保留系统原生材质。
/// 直接在 draw 中读取语义色，避免把某一次深色模式解析出的 CGColor 缓存下来，
/// 导致用户切换系统外观后标题栏仍停留在旧主题。
private final class SettingsHeaderBackgroundView: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // 深色模式采用更深的系统底层背景色，让标题区与正文形成明确层次；
        // 浅色模式保留标准窗口背景，不硬编码黑色或 RGB 值。
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (isDark ? NSColor.underPageBackgroundColor : NSColor.windowBackgroundColor).setFill()
        bounds.fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
