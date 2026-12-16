import AppKit
import XCTest

@testable import Clip3

/// 同一个面板、同一个编辑器连续使用时，不能依靠 PID 或窗口对象区分新旧操作。
/// 用独立命名板和进程内的 NSTextView 验证插入顺序。没有任何按键发往外部程序。
final class PanelSessionTests: XCTestCase {
    @MainActor
    func testGeneratedTextIsConsumedOnceByItsOriginalSession() {
        var sessions = PanelSessions<Int>()
        let first = sessions.begin(42)
        first.pendingGeneratedText = "第一轮"
        XCTAssertEqual(sessions.takeGeneratedText(for: first), "第一轮")
        XCTAssertNil(sessions.takeGeneratedText(for: first))

        first.pendingGeneratedText = "取消后丢弃"
        XCTAssertTrue(sessions.dismiss(first))
        XCTAssertNil(first.pendingGeneratedText)
        let second = sessions.begin(42)
        second.pendingGeneratedText = "第二轮"
        XCTAssertNil(sessions.takeGeneratedText(for: first))
        XCTAssertEqual(sessions.takeGeneratedText(for: second), "第二轮")
        XCTAssertNil(sessions.takeGeneratedText(for: second))
    }

    /// 复现录屏中连续单击相同内容的节奏。无论选择时键窗口是否曾经短暂变为 nil，
    /// 面板内的点击都不能触发外部取消。只有归还焦点期间新发生的点击才可以中止插入。
    @MainActor
    func testSixSelectionsInSameWindowDoNotCancelThemselves() {
        var sessions = PanelSessions<Int>()
        for index in 1...6 {
            let session = sessions.begin(42)
            let click = Double(index)
            XCTAssertFalse(
                sessions.shouldDismissAfterResign(
                    session, visible: true, key: false,
                    sheet: false, appActive: true, anotherWindow: false))
            XCTAssertTrue(
                sessions.shouldDismissAfterResign(
                    session, visible: true, key: false,
                    sheet: false, appActive: true, anotherWindow: true))
            XCTAssertFalse(sessions.acceptsOutsideClick(at: click))
            XCTAssertTrue(sessions.dismiss(session, forInsertion: true, at: click + 0.05))
            XCTAssertFalse(sessions.acceptsOutsideClick(at: click))
            XCTAssertFalse(sessions.acceptsOutsideClick(at: click + 0.05))
            XCTAssertTrue(sessions.acceptsOutsideClick(at: click + 0.1))
            XCTAssertTrue(sessions.returning === session)
            sessions.finish(session)
            XCTAssertFalse(sessions.acceptsOutsideClick(at: click + 0.2))
        }
    }

    @MainActor
    func testResignCanCloseOnlyTheSessionThatActuallyLostFocus() throws {
        var sessions = PanelSessions<Int>()
        let first = sessions.begin(42)
        XCTAssertTrue(sessions.dismiss(first, forInsertion: true))
        XCTAssertNil(sessions.current, "主动隐藏必须先解绑，再让 AppKit 回调")
        let second = sessions.begin(42)

        // 模拟第一轮的失焦、旧鼠标点击以及剪贴板恢复依次晚到。
        XCTAssertFalse(
            sessions.shouldDismissAfterResign(
                first, visible: true, key: false, sheet: false, appActive: false, anotherWindow: false))
        XCTAssertFalse(sessions.dismiss(first))
        XCTAssertFalse(sessions.acceptsOutsideClick(at: 1.99))
        sessions.finish(first)
        XCTAssertTrue(sessions.current === second)
        XCTAssertEqual(sessions.current?.destination, 42)

        // 刚激活时短暂失焦，随后恢复为键窗口。对话框也会暂时获得键盘。
        XCTAssertFalse(
            sessions.shouldDismissAfterResign(
                second, visible: true, key: true, sheet: false, appActive: false, anotherWindow: false))
        XCTAssertFalse(
            sessions.shouldDismissAfterResign(
                second, visible: true, key: false, sheet: true, appActive: false, anotherWindow: false))
        XCTAssertFalse(
            sessions.shouldDismissAfterResign(
                second, visible: false, key: false, sheet: false, appActive: false, anotherWindow: false))
        XCTAssertTrue(
            sessions.shouldDismissAfterResign(
                second, visible: true, key: false, sheet: false, appActive: false, anotherWindow: false))
        XCTAssertFalse(sessions.acceptsOutsideClick(at: 2.1))
        XCTAssertTrue(sessions.dismiss(second))
        XCTAssertNil(sessions.current)
        XCTAssertNil(sessions.returning)
    }

    @MainActor
    func testDelayedCompletionCannotClearNewReturnOrSupplyAnOldTarget() {
        var sessions = PanelSessions<String>()
        let first = sessions.begin("原文稿")
        XCTAssertTrue(sessions.dismiss(first, forInsertion: true))
        let second = sessions.begin("另一个文稿")
        XCTAssertTrue(sessions.dismiss(second, forInsertion: true))
        sessions.finish(first)
        XCTAssertTrue(sessions.returning === second)
        XCTAssertEqual(sessions.returning?.destination, "另一个文稿")
        let third = sessions.begin(nil)
        sessions.finish(second)
        XCTAssertTrue(sessions.current === third)
        XCTAssertNil(sessions.current?.destination, "本次没有捕获到来源，不应猜测上个窗口")
        XCTAssertNil(sessions.returning)
    }

    /// 覆盖两种时序：已看到甲、剪贴板仍在借用中就打开第二轮，以及还原结束后立即打开。
    /// 使用第一次粘贴的实际响应作为分界点，不猜测调度延迟。取消第一次的剩余任务时，
    /// 仍须等它归还原板，再由第二轮独占使用。最终必须是甲乙各一次，光标停在右字前面。
    @MainActor
    func testTwoInsertionsDuringAndAfterClipboardRestoration() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        editor.isRichText = false
        for overlap in [true, false] {
            editor.string = "左A右"
            editor.setSelectedRange(NSRange(location: 2, length: 0))
            board.clearContents()
            XCTAssertTrue(board.setString("保留", forType: .string))
            var sessions = PanelSessions<NSTextView>()
            let first = sessions.begin(editor)
            XCTAssertTrue(sessions.dismiss(first, forInsertion: true))
            var secondTask: Task<Void, Error>?
            func openAgain() {
                let second = sessions.begin(editor)
                XCTAssertFalse(
                    sessions.shouldDismissAfterResign(
                        first, visible: true, key: false, sheet: false, appActive: false, anotherWindow: false))
                XCTAssertTrue(sessions.dismiss(second, forInsertion: true))
                secondTask = Task { @MainActor in
                    defer { sessions.finish(second) }
                    try await TemporaryPasteboard.paste(
                        "乙", on: board, restoreDelay: .zero,
                        settleDelay: .zero, stillFocused: { sessions.returning === second },
                        sendPaste: {
                            let target = try XCTUnwrap(sessions.returning?.destination)
                            return target.readSelection(from: board, type: .string)
                        }, didWrite: { _ in })
                }
            }

            let firstTask = Task { @MainActor in
                defer { sessions.finish(first) }
                try await TemporaryPasteboard.paste(
                    "甲", on: board, restoreDelay: .milliseconds(30),
                    settleDelay: .zero, stillFocused: { sessions.returning === first },
                    sendPaste: {
                        let target = try XCTUnwrap(sessions.returning?.destination)
                        XCTAssertTrue(target.readSelection(from: board, type: .string))
                        XCTAssertEqual(target.string, "左A甲右")
                        if overlap {
                            withUnsafeCurrentTask { $0?.cancel() }
                            openAgain()
                        }
                        return true
                    }, didWrite: { _ in })
            }
            do { try await firstTask.value } catch is CancellationError { XCTAssertTrue(overlap) }
            if !overlap { openAgain() }
            let task = try XCTUnwrap(secondTask)
            try await task.value
            XCTAssertEqual(editor.string, "左A甲乙右")
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 4, length: 0))
            XCTAssertEqual(board.string(forType: .string), "保留")
            XCTAssertNil(sessions.current)
            XCTAssertNil(sessions.returning)
        }
    }
}
