import AppKit
import SwiftUI
import XCTest

@testable import Clip3

/// 仅构造 XCTest 进程自己的隐藏窗口。没有全局按键投递，也不把任何窗口切到前台。
final class WindowCloseCommandTests: XCTestCase {
    private final class TestWindow: NSWindow {
        var sheetForTest = false
        override var isSheet: Bool { sheetForTest }
        var closeRequests = 0
        override func performClose(_ sender: Any?) { closeRequests += 1 }
    }

    @MainActor
    private func key(
        _ window: NSWindow, modifiers: NSEvent.ModifierFlags = .command,
        symbol: String = "w", repeating: Bool = false
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: symbol,
                charactersIgnoringModifiers: symbol, isARepeat: repeating, keyCode: 13))
    }

    @MainActor
    func testCloseUsesNativeMenuForOrdinaryWindows() throws {
        let window = TestWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let event = try key(window)
        XCTAssertTrue(WindowCloseCommand.matches(event))
        XCTAssertFalse(WindowCloseCommand.matches(try key(window, modifiers: [])))
        XCTAssertFalse(WindowCloseCommand.matches(try key(window, modifiers: [.command, .shift])))
        XCTAssertFalse(WindowCloseCommand.matches(try key(window, modifiers: [.command, .option])))
        XCTAssertFalse(WindowCloseCommand.matches(try key(window, symbol: "q")))
        XCTAssertFalse(WindowCloseCommand.handleSpecialWindow(event, keyWindow: window) { XCTFail() })
        let menu = try XCTUnwrap(WindowCloseCommand.fileMenuItem().submenu)
        let command = try XCTUnwrap(menu.items.first)
        XCTAssertEqual(command.action, #selector(NSWindow.performClose(_:)))
        XCTAssertNil(command.target)
        // 隐藏窗口不参与全局响应链，仅让这个测试菜单的明确目标代替当前键窗口。
        command.target = window
        menu.autoenablesItems = false
        command.isEnabled = true
        XCTAssertTrue(menu.performKeyEquivalent(with: event))
        XCTAssertEqual(window.closeRequests, 1)
    }

    @MainActor
    func testHistoryPanelUsesDismissAndRejectsStaleOrRepeatedEvents() throws {
        let panel = HistoryPanel.makeHistoryWindow()
        let other = HistoryPanel.makeHistoryWindow()
        defer {
            panel.close()
            other.close()
        }
        var dismissals = 0
        let event = try key(panel)
        XCTAssertTrue(WindowCloseCommand.handleSpecialWindow(event, keyWindow: panel) { dismissals += 1 })
        XCTAssertTrue(WindowCloseCommand.handleSpecialWindow(event, keyWindow: other) { dismissals += 1 })
        XCTAssertTrue(
            WindowCloseCommand.handleSpecialWindow(
                try key(panel, repeating: true),
                keyWindow: panel
            ) { dismissals += 1 })
        XCTAssertEqual(dismissals, 1)
    }

    @MainActor
    func testOnlyOptedInSheetCancelsAndDoesNotCloseParent() throws {
        let sheet = TestWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        defer { sheet.close() }
        sheet.sheetForTest = true
        var cancellations = 0
        let event = try key(sheet)
        let view = NSHostingView(rootView: SheetCloseAction { cancellations += 1 })
        sheet.contentView = view
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(WindowCloseCommand.handleSpecialWindow(event, keyWindow: sheet) { XCTFail() })
        XCTAssertEqual(cancellations, 1)
        // 原生确认弹窗没有登记过取消闭包，不能沿用之前的表单逻辑或回退关闭父窗口。
        sheet.contentView = NSView()
        XCTAssertTrue(WindowCloseCommand.handleSpecialWindow(event, keyWindow: sheet) { XCTFail() })
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(sheet.closeRequests, 0)
    }
}
