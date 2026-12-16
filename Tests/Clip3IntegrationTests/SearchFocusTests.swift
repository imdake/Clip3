import AppKit
import Clip3Core
import SwiftUI
import XCTest

@testable import Clip3

final class SearchFocusTests: XCTestCase {
    /// 使用与正式窗口相同的 AppKit 和 SwiftUI 控件，但不让测试窗口上屏或抢走
    /// 当前用户的键盘。给第一响应者输入字符，不直接设置 query，才能发现
    /// “界面看起来已聚焦，实际编辑器没有收到首字”的回归。
    @MainActor
    func testHistorySearchReceivesFirstCharacterOnEveryPresentation() throws {
        let panel = HistoryPanel.makeHistoryWindow()
        defer { panel.close() }
        XCTAssertFalse(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.becomesKeyOnlyIfNeeded)

        var query = ""
        let search = HistorySearchField(query: Binding(get: { query }, set: { query = $0 }))
        let host = NSHostingView(rootView: search.frame(width: 240, height: 36))
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        let field = try XCTUnwrap(panel.initialFirstResponder as? HistorySearchField.Input)
        XCTAssertEqual(field.accessibilityIdentifier(), "historySearch")
        for first in ["C", "中", "🔎", "C", "中", "🔎"] {
            panel.resetSearchForPresentation()
            query = ""
            XCTAssertTrue(panel.focusSearch())
            let editor = try XCTUnwrap(panel.firstResponder as? NSTextView)
            XCTAssertTrue(editor === field.currentEditor())
            editor.insertText(first, replacementRange: editor.selectedRange())
            XCTAssertEqual(query, first)

            // 与点击类型筛选时执行的路径一致。重复聚焦不能把已输入内容选中或清空。
            let caret = editor.selectedRange()
            XCTAssertTrue(panel.focusSearch())
            XCTAssertEqual(editor.selectedRange(), caret)
            editor.insertText("2", replacementRange: editor.selectedRange())
            XCTAssertEqual(query, first + "2")
            // 使用正式关闭逻辑。测试不能在下一轮开始前自行清除 firstResponder，
            // 否则会掩盖上次关闭后搜索框仍保有共享编辑器的问题。
            panel.endSearchForDismissal()
            XCTAssertNil(field.currentEditor())
            XCTAssertFalse(panel.firstResponder === editor)
        }
    }

    /// 在完整的历史视图中复现「左|A右 → 搜索 C → 选择 Clip3」。
    /// 搜索与插入使用两个独立 AppKit 窗口，测试不借用系统总剪贴板或真实用户文稿。
    @MainActor
    func testSearchThenInsertIntoOriginalCaretAndSelection() async throws {
        let name = "\(Clip3Identity.bundleIdentifier).focus.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let board = NSPasteboard(name: .init(name))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
        }
        let state = AppState(defaults: defaults, pasteboard: board, storageDirectory: nil)
        state.setRecording(true)
        for text in ["Clip3", "keep"] {
            board.clearContents()
            board.setString(text, forType: .string)
            state.poll()
        }
        let originalCount = board.changeCount
        let source = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        source.isReleasedWhenClosed = false
        let document = NSTextView(frame: try XCTUnwrap(source.contentView).bounds)
        source.contentView = document
        let panel = HistoryPanel.makeHistoryWindow()
        defer {
            panel.close()
            source.close()
        }
        let view = HistoryPanelView(
            state: state, select: { _, _ in }, insertText: { _ in },
            preview: { _ in }, settings: {}, dismiss: {}, focusSearch: {})
        let host = NSHostingView(rootView: view)
        panel.contentView = host
        for length in [0, 1] {
            document.string = "左A右"
            XCTAssertTrue(source.makeFirstResponder(document))
            document.setSelectedRange(NSRange(location: 1, length: length))
            panel.resetSearchForPresentation()
            state.preparePanel()
            host.layoutSubtreeIfNeeded()
            XCTAssertTrue(panel.focusSearch())
            let search = try XCTUnwrap(panel.firstResponder as? NSTextView)
            XCTAssertEqual(search.string, "")
            search.insertText("C", replacementRange: search.selectedRange())
            XCTAssertEqual(state.query, "C")
            XCTAssertEqual(state.filteredEntries.map(\.text), ["Clip3"])
            XCTAssertEqual(document.string, "左A右")
            XCTAssertEqual(document.selectedRange(), NSRange(location: 1, length: length))
            let entry = try XCTUnwrap(state.filteredEntries.first)
            panel.endSearchForDismissal()
            let input = TextInsertion(
                stillFocused: { source.firstResponder === document },
                replaceSelection: {
                    document.setAccessibilitySelectedText($0)
                    return true
                },
                typeCharacters: nil)
            // 从未设置偏好的真实默认操作开始。这里若手动指定 .insertText，
            // 即使面板误走复制、文稿仍为空，插入引擎的单独测试也可能全部通过。
            var actions: [HistoryAction] = []
            state.historyClickAction.perform(
                entry,
                select: { id, action in
                    XCTAssertEqual(id, entry.id)
                    actions.append(action)
                }, preview: { _ in XCTFail("默认单击不应预览") })
            XCTAssertEqual(actions, [.insertOriginal])
            try await XCTUnwrap(actions.first).perform(id: entry.id, in: state, insert: input.insert)
            XCTAssertEqual(document.string, length == 0 ? "左Clip3A右" : "左Clip3右")
            XCTAssertEqual(board.changeCount, originalCount)
            XCTAssertEqual(board.string(forType: .string), "keep")
        }
    }

    @MainActor
    func testSearchFocusNeverUsesAnotherWindowsField() {
        let history = HistoryPanel.makeHistoryWindow()
        let settings = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        defer {
            history.close()
            settings.close()
        }
        let otherField = HistorySearchField.Input(frame: .zero)
        settings.contentView = otherField
        history.initialFirstResponder = otherField
        XCTAssertFalse(history.focusSearch())
        XCTAssertNil(otherField.currentEditor())
    }
}
