import AppKit
import ApplicationServices
import Carbon.HIToolbox
import XCTest

@testable import Clip3

/// 只使用 XCTest 自己的编辑器和独立命名板。严禁把此测试的事件发往用户前台应用。
@MainActor
private final class PasteReceiver: NSObject {
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 90))
    let board = NSPasteboard.withUniqueName()
    private(set) var calls = 0

    /// 只有 AppKit 菜单执行了粘贴命令才能进入这里。不能由测试代码直接调用。
    @objc func acceptPaste(_ sender: Any?) {
        calls += 1
        XCTAssertTrue(editor.readSelection(from: board, type: .string))
    }
}

final class PasteCommandTests: XCTestCase {
    @MainActor
    func testOnlyPlainPasteMenuCommandMatches() {
        for title in ["粘贴", "貼上", "Paste"] {
            XCTAssertTrue(PasteCommand.isPaste(title: title, key: "V", modifiers: 0, enabled: true))
        }
        XCTAssertFalse(PasteCommand.isPaste(title: "Paste and Go", key: "V", modifiers: 0, enabled: true))
        XCTAssertFalse(PasteCommand.isPaste(title: "Paste", key: "V", modifiers: 1, enabled: true))
        XCTAssertFalse(PasteCommand.isPaste(title: "粘贴", key: "V", modifiers: 0, enabled: false))
        XCTAssertFalse(PasteCommand.isPaste(title: "粘贴", key: "X", modifiers: 0, enabled: true))
    }

    @MainActor
    func testMenuHandledOrTimedOutNeverPostsTwice() throws {
        var presses = 0
        let posted = try PasteCommand.dispatch(
            menu: {
                presses += 1
                return .success
            },
            validate: {},
            post: {
                XCTFail("菜单已处理，不能再发 ⌘V")
                return false
            })
        XCTAssertTrue(posted)
        do {
            _ = try PasteCommand.dispatch(
                menu: {
                    presses += 1
                    return .cannotComplete
                },
                validate: {},
                post: {
                    XCTFail("超时可能已写入，不能再发 ⌘V")
                    return false
                })
            XCTFail("通信超时必须标记为不确定")
        } catch TextInsertion.Failure.uncertain {}
        XCTAssertEqual(presses, 2)
    }

    @MainActor
    func testPreflightAndRefusedPressNeverSendTwoCommands() throws {
        do {
            _ = try PasteCommand.dispatch(
                menu: nil, validate: { throw TextInsertion.Failure.focus },
                post: {
                    XCTFail("检查发现切换窗口时不能投递")
                    return false
                })
            XCTFail("应停止命令")
        } catch TextInsertion.Failure.focus {}
        for status in [AXError.actionUnsupported, .invalidUIElement, .notImplemented] {
            do {
                _ = try PasteCommand.dispatch(
                    menu: { status }, validate: {},
                    post: {
                        XCTFail("已请求菜单操作，绝不能再用快捷键")
                        return false
                    })
                XCTFail("菜单返回错误应保留未确认状态")
            } catch TextInsertion.Failure.uncertain {}
        }
    }

    @MainActor
    func testCaretFeedbackUsesUTF16AndRequiresCollapsedSelection() {
        let before = NSRange(location: 1, length: 1)
        let after = NSRange(location: 3, length: 0)
        let length = "🚀".utf16.count
        XCTAssertTrue(InsertionTarget.caretMatchesInsertion(before: before, after: after, length: length))
        XCTAssertFalse(InsertionTarget.caretMatchesInsertion(before: nil, after: after, length: length))
        XCTAssertFalse(InsertionTarget.caretMatchesInsertion(before: before, after: nil, length: length))
        XCTAssertFalse(InsertionTarget.caretMatchesInsertion(before: before, after: after, length: 1))
        XCTAssertFalse(
            InsertionTarget.caretMatchesInsertion(
                before: before,
                after: NSRange(location: 3, length: 1), length: length))
    }

    /// 在本机观察到 AppKit 返回 false 时仍实际执行了按下动作。这里有意把否定
    /// 返回值映射为未支持，模拟最坏情况，检查不补发、选区替换和原剪贴板恢复。
    @MainActor
    func testAppKitMenuPressReplacesSelectionOnlyOnce() async throws {
        let receiver = PasteReceiver()
        defer { receiver.board.releaseGlobally() }
        receiver.editor.isRichText = false
        receiver.editor.string = "左A右"
        receiver.editor.setSelectedRange(NSRange(location: 1, length: 1))
        receiver.board.clearContents()
        receiver.board.setString("keep", forType: .string)
        // 孤立的 NSMenuItem 没有应用菜单层级，可能根本不暴露按下动作。
        // 仅在 XCTest 进程安装菜单，不激活该进程，测试结束立即恢复。
        let app = NSApplication.shared
        let previous = app.mainMenu
        defer { app.mainMenu = previous }
        let root = NSMenu(title: "Test")
        root.addItem(withTitle: "Test", action: nil, keyEquivalent: "").submenu = NSMenu(title: "Test")
        let menu = NSMenu(title: "编辑")
        root.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = menu
        menu.autoenablesItems = false
        let paste = menu.addItem(withTitle: "粘贴", action: #selector(PasteReceiver.acceptPaste(_:)), keyEquivalent: "v")
        paste.keyEquivalentModifierMask = [.command]
        paste.target = receiver
        paste.isEnabled = true
        app.mainMenu = root
        menu.update()
        let before = receiver.editor.selectedRange()
        do {
            try await TemporaryPasteboard.paste(
                "Clip3", on: receiver.board,
                stillFocused: { true },
                sendPaste: {
                    try PasteCommand.dispatch(
                        menu: {
                            paste.accessibilityPerformPress() ? .success : .actionUnsupported
                        }, validate: {},
                        post: {
                            XCTFail("按下菜单后不能再发快捷键")
                            return false
                        })
                }, didWrite: { _ in })
        } catch TextInsertion.Failure.uncertain {
            // 允许存在否定返回值，下面必须同时验证实际响应次数、插入内容、选区与恢复。
        }
        XCTAssertTrue(
            InsertionTarget.caretMatchesInsertion(
                before: before,
                after: receiver.editor.selectedRange(), length: "Clip3".utf16.count))
        XCTAssertEqual(receiver.calls, 1)
        XCTAssertEqual(receiver.editor.string, "左Clip3右")
        XCTAssertEqual(receiver.board.string(forType: .string), "keep")
    }

    /// 复现用户的“左A|右”。不再把 sendPaste 直接接到 readSelection 上：
    /// 生成正式版本所用的 CGEvent，转换为 NSEvent 后交给 AppKit 实际解析菜单快捷键。
    /// 此处只向本测试的菜单分派事件，既不激活用户窗口也不发送全局按键。
    @MainActor
    func testSessionKeyEquivalentInsertsAtCaretAndRestores() async throws {
        let receiver = PasteReceiver()
        let domain = "Clip3.default-insert-tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer {
            receiver.board.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }
        let state = AppState(defaults: defaults, pasteboard: receiver.board, storageDirectory: nil)
        state.setRecording(true)
        receiver.board.clearContents()
        receiver.board.setString("Clip3", forType: .string)
        state.poll()
        let entry = try XCTUnwrap(state.history.entries.first)
        state.setRecording(false)
        receiver.editor.isRichText = false
        receiver.editor.string = "左A右"
        receiver.editor.setSelectedRange(NSRange(location: 2, length: 0))
        receiver.board.clearContents()
        receiver.board.setString("keep", forType: .string)
        let menu = NSMenu(title: "Edit")
        menu.autoenablesItems = false
        let paste = menu.addItem(
            withTitle: "Paste", action: #selector(PasteReceiver.acceptPaste(_:)), keyEquivalent: "v")
        paste.keyEquivalentModifierMask = [.command]
        paste.target = receiver
        paste.isEnabled = true

        // 使用和单击正文相同的操作，覆盖“只写剪贴板却没有投递粘贴”的回归。
        // 编辑器采用兼容粘贴。只有最后跨进程的投递替换为测试进程内实际菜单解析。
        var selected: [HistoryAction] = []
        state.historyClickAction.perform(
            entry,
            select: { id, action in
                XCTAssertEqual(id, entry.id)
                selected.append(action)
            }, preview: { _ in XCTFail("默认操作不能走预览") })
        XCTAssertEqual(selected, [.insertOriginal])
        let input = TextInsertion(
            stillFocused: { true }, replaceSelection: nil, typeCharacters: nil,
            paste: { content in
                try await state.pasteTemporarily(content, stillFocused: { true }) {
                    let keys = try XCTUnwrap(PasteCommand.keyEvents())
                    XCTAssertEqual(keys.down.getIntegerValueField(.keyboardEventKeycode), Int64(kVK_ANSI_V))
                    XCTAssertEqual(keys.down.flags, .maskCommand)
                    XCTAssertEqual(keys.up.flags, .maskCommand)
                    XCTAssertEqual(keys.down.type, .keyDown)
                    XCTAssertEqual(keys.up.type, .keyUp)
                    XCTAssertEqual(
                        keys.down.getIntegerValueField(.eventSourceStateID),
                        Int64(CGEventSourceStateID.combinedSessionState.rawValue))
                    let down = try XCTUnwrap(NSEvent(cgEvent: keys.down))
                    return try PasteCommand.dispatch(
                        menu: nil, validate: {},
                        post: { menu.performKeyEquivalent(with: down) })
                }
            }, prefersPaste: true)
        try await XCTUnwrap(selected.first).perform(id: entry.id, in: state, insert: input.insert)
        XCTAssertEqual(receiver.calls, 1)
        XCTAssertEqual(receiver.editor.string, "左AClip3右")
        XCTAssertEqual(receiver.board.string(forType: .string), "keep")
    }
}
