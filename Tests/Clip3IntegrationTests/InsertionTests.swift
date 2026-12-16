import AppKit
import Clip3Core
import XCTest

@testable import Clip3

final class InsertionTests: XCTestCase {
    @MainActor
    func testLongTextChoosesOneDeliveryBeforeTypingAnyCharacters() async throws {
        var typed = [String]()
        var pasted = [String]()
        var target = TextInsertion(
            stillFocused: { true }, replaceSelection: nil,
            typeCharacters: {
                typed.append(String(decoding: $0, as: UTF16.self))
                return true
            })
        target.paste = { pasted.append($0.text) }
        target.canBatchPaste = { true }
        let short = String(repeating: "短", count: 160)
        try await target.insert(short)
        XCTAssertEqual(typed.joined(), short)
        XCTAssertTrue(pasted.isEmpty)
        typed.removeAll()
        let long = String(repeating: "长", count: 4096)
        try await target.insert(long)
        XCTAssertEqual(pasted, [long])
        XCTAssertTrue(typed.isEmpty)
        target.paste = { _ in throw TextInsertion.Failure.uncertain }
        do {
            try await target.insert(long)
            XCTFail("不能重发")
        } catch TextInsertion.Failure.uncertain {}
        XCTAssertTrue(typed.isEmpty)
        target.canBatchPaste = { false }
        try await target.insert(short + "新")
        XCTAssertEqual(typed.joined(), short + "新")

        var replaced = ""
        var direct = TextInsertion(
            stillFocused: { true },
            replaceSelection: {
                replaced = $0
                return true
            },
            typeCharacters: nil)
        direct.canBatchPaste = {
            XCTFail("支持直接写入时不必检查剪贴板")
            return false
        }
        direct.paste = { _ in XCTFail("应优先替换选区") }
        try await direct.insert(long)
        XCTAssertEqual(replaced, long)
    }

    @MainActor
    func testBatchPasteSkipsProtectedRichOrBusyClipboard() async throws {
        let board = NSPasteboard(name: .init("test-batch-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        let plain = NSPasteboardItem()
        plain.setString("原文", forType: .string)
        XCTAssertTrue(board.writeObjects([plain]))
        XCTAssertTrue(TemporaryPasteboard.canBatchPaste(on: board))
        try await TemporaryPasteboard.paste(
            "新文", on: board, restoreDelay: .zero, settleDelay: .zero,
            stillFocused: { true },
            sendPaste: {
                XCTAssertFalse(TemporaryPasteboard.canBatchPaste(on: board))
                return true
            }, didWrite: { _ in })
        XCTAssertEqual(board.string(forType: .string), "原文")
        for type in [NSPasteboard.PasteboardType.html, .init("org.nspasteboard.ConcealedType")] {
            let other = NSPasteboardItem()
            other.setString("文本", forType: .string)
            other.setString("数据", forType: type)
            board.clearContents()
            XCTAssertTrue(board.writeObjects([other]))
            XCTAssertFalse(TemporaryPasteboard.canBatchPaste(on: board))
        }
    }

    /// 目标是独立的原生编辑器，剪贴板使用命名空间隔离。先记录要插入的历史，
    /// 再放入另一份多格式内容，验证过程中连“写入后恢复”的短暂改动都不存在。
    @MainActor
    func testInsertAtCursorOrSelectionDoesNotTouchClipboard() async throws {
        let name = "\(Clip3Identity.bundleIdentifier).insertion.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let board = NSPasteboard(name: .init(name))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
        }
        let state = AppState(defaults: defaults, pasteboard: board, storageDirectory: nil)
        state.setRecording(true)
        let rich = NSPasteboardItem()
        let text = "中文 👋🏽\n第二行"
        let html = "<strong>中文 👋🏽</strong><br>第二行"
        rich.setString(text, forType: .string)
        rich.setString(html, forType: .html)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([rich]))
        state.poll()
        let entry = try XCTUnwrap(state.history.entries.first)
        XCTAssertTrue(entry.canInsertText)
        state.setRecording(false)

        let previous = NSPasteboardItem()
        previous.setString("keep", forType: .string)
        previous.setString("<b>keep</b>", forType: .html)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([previous]))
        let count = board.changeCount
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 200))
        editor.isEditable = true
        editor.isRichText = false
        let target = TextInsertion(
            stillFocused: { true },
            replaceSelection: { value in
                editor.setAccessibilitySelectedText(value)
                return true
            }, typeCharacters: nil)

        for selectedLength in [0, 1] {
            editor.string = "左右"
            editor.setSelectedRange(NSRange(location: 1, length: selectedLength))
            try await HistoryAction.insertText.perform(id: entry.id, in: state, insert: target.insert)
            XCTAssertEqual(editor.string, "左" + text + (selectedLength == 0 ? "右" : ""))
            XCTAssertEqual(board.changeCount, count)
            XCTAssertEqual(board.string(forType: .string), "keep")
            XCTAssertEqual(board.string(forType: .html), "<b>keep</b>")
            XCTAssertTrue(state.notice.isEmpty)
        }

        // 失焦、权限错误和无法确定写入结果时都不应退回复制或重复输入。
        for failure in [TextInsertion.Failure.focus, .permission, .unsupported, .uncertain] {
            do {
                try await HistoryAction.insertText.perform(id: entry.id, in: state) { _ in throw failure }
                XCTFail("应保留失败原因")
            } catch let error as TextInsertion.Failure { XCTAssertEqual(error, failure) }
            XCTAssertEqual(board.changeCount, count)
        }
        try await HistoryAction.copyOriginal.perform(id: entry.id, in: state) { _ in XCTFail("复制不能触发插入") }
        XCTAssertNotEqual(board.changeCount, count)
        XCTAssertEqual(board.string(forType: .html), html)
    }

    @MainActor
    func testInsertionNeverRetriesAnUncertainReplacement() async throws {
        var attempts = 0
        let target = TextInsertion(
            stillFocused: { true },
            replaceSelection: { _ in
                attempts += 1
                return false
            },
            typeCharacters: { _ in
                XCTFail("超时可能已经写入，不应再发送字符")
                return true
            })
        do {
            try await target.insert("once")
            XCTFail("应反馈结果不确定")
        } catch TextInsertion.Failure.uncertain {}
        XCTAssertEqual(attempts, 1)
    }

    @MainActor
    func testUnicodeInputStopsAtFocusChangeAndDoesNotSplitCharacters() async throws {
        let text = String(repeating: "a", count: 19) + "👩🏽‍💻" + String(repeating: "汉", count: 28)
        let chunks = try XCTUnwrap(TextInsertion.unicodeChunks(text))
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 20 })
        XCTAssertEqual(chunks.map { String(decoding: $0, as: UTF16.self) }.joined(), text)
        for unsafe in ["\n", "first\tsecond", "a\rb", String(repeating: "字", count: 4097)] {
            XCTAssertNil(TextInsertion.unicodeChunks(unsafe))
        }
        var sent: [[UniChar]] = []
        let target = TextInsertion(
            stillFocused: { sent.isEmpty }, replaceSelection: nil,
            typeCharacters: {
                sent.append($0)
                return true
            })
        do {
            try await target.insert(text)
            XCTFail("失焦必须停止输入")
        } catch TextInsertion.Failure.uncertain {}
        XCTAssertEqual(sent, [chunks[0]])
    }

    @MainActor
    func testImageRequiresExplicitOCRActionAndPreservesClipboard() async throws {
        let name = "\(Clip3Identity.bundleIdentifier).ocr-insert.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let board = NSPasteboard(name: .init(name))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
        }
        let state = AppState(defaults: defaults, pasteboard: board, storageDirectory: nil)
        state.setRecording(true)
        let item = NSPasteboardItem()
        item.setData(Data([1, 2, 3]), forType: .png)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
        state.poll()
        let id = try XCTUnwrap(state.history.entries.first?.id)
        let count = board.changeCount
        state.ai.saveOCR(id, OCRRecord(status: .success, text: "识别结果", cacheKey: "test", engine: .local))
        XCTAssertFalse(try XCTUnwrap(state.history.entries.first).canInsertText)
        var inserted = ""
        try await HistoryAction.insertText.perform(id: id, in: state) { inserted = $0.text }
        XCTAssertEqual(inserted, "识别结果")
        XCTAssertEqual(board.changeCount, count)
    }
}
