import AppKit
import Clip3Core
import XCTest

@testable import Clip3

/// 每例都创建系统分配的唯一命名板，结束立即释放。sendPaste 只在进程内检查板的内容，
/// 不发送任何按键，也不依赖辅助功能授权，便于稳定地重现真实用户操作之间的时序。
final class TemporaryPasteboardTests: XCTestCase {
    /// 这里检查的是各类型的原始字节，使用不同的内存字节串可以及时发现重新编码、
    /// 格式交换或被历史摘要替代，不需要访问真实照片、模型或系统通用剪贴板。
    @MainActor
    func testImagePublishesOnlyOriginalFormatsAndRestoresPreviousContent() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("原文", forType: .string)
        let png = Data([137, 80, 78, 71])
        let tiff = Data([73, 73, 42, 0])
        let image = ClipboardContent(
            kind: .image, text: "不能插入图片摘要",
            representations: [
                .init(type: NSPasteboard.PasteboardType.png.rawValue, data: png),
                .init(type: NSPasteboard.PasteboardType.tiff.rawValue, data: tiff),
            ])
        var changes: [Int] = []
        var sends = 0
        try await TemporaryPasteboard.paste(
            image, on: board, restoreDelay: .zero, settleDelay: .zero,
            stillFocused: { true },
            sendPaste: {
                sends += 1
                XCTAssertEqual(board.pasteboardItems?.count, 1)
                XCTAssertEqual(board.data(forType: .png), png)
                XCTAssertEqual(board.data(forType: .tiff), tiff)
                XCTAssertFalse(board.pasteboardItems?.first?.types.contains(.string) == true)
                XCTAssertNotNil(board.data(forType: .init("org.nspasteboard.TransientType")))
                return true
            }, didWrite: { changes.append($0) })
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(changes.count, 2)
        XCTAssertEqual(changes.last, board.changeCount)
        XCTAssertEqual(board.string(forType: .string), "原文")
    }

    @MainActor
    func testRichTextKeepsOriginalStylesAndOnlyAddsMissingPlainText() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let html = Data("<b>Web</b>".utf8)
        let rtf = Data("{\\rtf1 Rich}".utf8)
        for includesString in [true, false] {
            board.clearContents()
            board.setString("原文", forType: .string)
            var representations: [PayloadRepresentation] = [
                .init(type: NSPasteboard.PasteboardType.html.rawValue, data: html),
                .init(type: NSPasteboard.PasteboardType.rtf.rawValue, data: rtf),
            ]
            if includesString {
                // 故意让纯文本排在第一位、内容与摘要不同，确认先提供样式并保留原始文字。
                representations.insert(
                    .init(
                        type: NSPasteboard.PasteboardType.string.rawValue,
                        data: Data("已有正文".utf8)), at: 0)
            }
            let rich = ClipboardContent(kind: .richText, text: "解析正文", representations: representations)
            var sends = 0
            try await TemporaryPasteboard.paste(
                rich, on: board, restoreDelay: .zero, settleDelay: .zero,
                stillFocused: { true },
                sendPaste: {
                    sends += 1
                    let item = try XCTUnwrap(board.pasteboardItems?.first)
                    XCTAssertTrue(item.types.first == .rtf || item.types.first == .html)
                    XCTAssertEqual(item.data(forType: .html), html)
                    XCTAssertEqual(item.data(forType: .rtf), rtf)
                    XCTAssertEqual(item.string(forType: .string), includesString ? "已有正文" : "解析正文")
                    return true
                }, didWrite: { _ in })
            XCTAssertEqual(sends, 1)
            XCTAssertEqual(board.string(forType: .string), "原文")
        }
    }

    @MainActor
    func testUnsafeAndIncompleteOriginalsNeverReachPasteboard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("保留", forType: .string)
        let initial = board.changeCount
        let png = PayloadRepresentation(type: NSPasteboard.PasteboardType.png.rawValue, data: Data([1]))
        let types: [NSPasteboard.PasteboardType] = [
            .fileURL, .init("org.nspasteboard.ConcealedType"), .init("com.apple.pasteboard.promised-file-url"),
            .init("org.nspasteboard.TransientType"), .init("test.unsupported"),
        ]
        var invalid = types.map { type in
            ClipboardContent(
                kind: .image, text: "", representations: [png, .init(type: type.rawValue, data: Data([2]))])
        }
        invalid.append(
            .init(
                kind: .image, text: "不可代替图片", representations: [.init(type: "public.utf8-plain-text", data: Data([1]))])
        )
        invalid.append(.init(kind: .image, text: "", representations: [png, png]))
        invalid.append(.init(kind: .richText, text: "无样式", representations: []))
        for content in invalid {
            do {
                try await TemporaryPasteboard.paste(
                    content, on: board, stillFocused: { true },
                    sendPaste: {
                        XCTFail("不应投递任何格式不安全或数据残缺的历史原件")
                        return false
                    }, didWrite: { _ in XCTFail("必须在清空原板前完成检查") })
                XCTFail("不完整的原件不能作为成功的粘贴")
            } catch TextInsertion.Failure.clipboard {}
            XCTAssertEqual(board.changeCount, initial)
            XCTAssertEqual(board.string(forType: .string), "保留")
        }
    }

    @MainActor
    func testNewCopyWinsDuringImagePaste() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("原文", forType: .string)
        let image = ClipboardContent(
            kind: .image, text: "",
            representations: [
                .init(type: NSPasteboard.PasteboardType.png.rawValue, data: Data([1, 2, 3]))
            ])
        var ownChanges: [Int] = []
        var externalCount: Int?
        try await TemporaryPasteboard.paste(
            image, on: board, restoreDelay: .zero, settleDelay: .zero,
            stillFocused: { true },
            sendPaste: {
                board.clearContents()
                board.setString("新复制", forType: .string)
                externalCount = board.changeCount
                return true
            }, didWrite: { ownChanges.append($0) })
        XCTAssertEqual(externalCount, board.changeCount)
        XCTAssertEqual(ownChanges.count, 1)
        XCTAssertFalse(ownChanges.contains(board.changeCount))
        XCTAssertEqual(board.string(forType: .string), "新复制")
    }

    @MainActor
    func testRestoresAllItemsAndTypesAfterExactlyOnePaste() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem()
        first.setString("原文", forType: .string)
        first.setString("<b>原文</b>", forType: .html)
        first.setData(Data("{\\rtf1 test}".utf8), forType: .rtf)
        first.setData(Data([0, 255, 0]), forType: .init("test.clip3.custom"))
        let second = NSPasteboardItem()
        second.setString("file:///tmp/example.png", forType: .fileURL)
        second.setData(Data([1, 2, 3]), forType: .png)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([first, second]))
        // 原 NSPasteboardItem 与原板的所有权绑定，清空后再访问其 types 会得到空数组。
        // 比较前先保存每一项的类型列表和原始字节，避免测试本身依赖失效的对象。
        let expected = try XCTUnwrap(board.pasteboardItems).map { item in
            item.types.map { ($0, item.data(forType: $0)) }
        }
        var changes: [Int] = []
        var sends = 0
        let text = "多行\n\t👋"
        try await TemporaryPasteboard.paste(
            text, on: board, restoreDelay: .zero, stillFocused: { true },
            sendPaste: {
                sends += 1
                XCTAssertEqual(board.string(forType: .string), text)
                XCTAssertNotNil(board.data(forType: .init("org.nspasteboard.TransientType")))
                XCTAssertEqual(changes, [board.changeCount])
                return true
            }, didWrite: { changes.append($0) })
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(changes.count, 2)
        XCTAssertEqual(changes.last, board.changeCount)
        let restored = try XCTUnwrap(board.pasteboardItems)
        XCTAssertEqual(restored.count, 2)
        for (original, actual) in zip(expected, restored) {
            XCTAssertEqual(actual.types, original.map { $0.0 })
            for (type, bytes) in original { XCTAssertEqual(actual.data(forType: type), bytes) }
        }
    }

    @MainActor
    func testNewExternalCopyWinsEvenWhenTextIsIdentical() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("旧内容", forType: .string)
        var changes: [Int] = []
        var externalCount = 0
        try await TemporaryPasteboard.paste(
            "相同", on: board, restoreDelay: .zero, stillFocused: { true },
            sendPaste: {
                // 目标刚收到快捷键，另一个应用也执行了一次复制，文本相同但 HTML 不同。
                board.clearContents()
                board.setString("相同", forType: .string)
                board.setString("<i>相同</i>", forType: .html)
                externalCount = board.changeCount
                return true
            }, didWrite: { changes.append($0) })
        XCTAssertEqual(board.changeCount, externalCount)
        XCTAssertEqual(board.string(forType: .html), "<i>相同</i>")
        XCTAssertEqual(changes.count, 1)
        XCTAssertFalse(changes.contains(externalCount))
    }

    @MainActor
    func testProtectedSecondItemPreventsAnyWrite() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem()
        first.setString("普通", forType: .string)
        let second = NSPasteboardItem()
        second.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([first, second]))
        let initial = board.changeCount
        do {
            try await TemporaryPasteboard.paste(
                "测试", on: board, stillFocused: { true },
                sendPaste: {
                    XCTFail("含隐藏标记时不可粘贴")
                    return false
                }, didWrite: { _ in XCTFail("不应清空原件") })
            XCTFail("应拒绝快照")
        } catch TextInsertion.Failure.clipboard {}
        XCTAssertEqual(board.changeCount, initial)
    }

    @MainActor
    func testFocusLossOrEventFailureRollsBackImmediately() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for losesFocus in [true, false] {
            board.clearContents()
            board.setString("保留", forType: .string)
            var writes = 0
            var sends = 0
            do {
                try await TemporaryPasteboard.paste(
                    "测试", on: board,
                    stillFocused: {
                        // 模拟临时内容已写入，但在按键发出前用户切换了窗口。
                        !losesFocus || writes == 0
                    },
                    sendPaste: {
                        sends += 1
                        return false
                    }, didWrite: { _ in writes += 1 })
                XCTFail("应抛出明确的失败原因")
            } catch let failure as TextInsertion.Failure {
                XCTAssertEqual(failure, losesFocus ? .focus : .permission)
            }
            XCTAssertEqual(sends, losesFocus ? 0 : 1)
            XCTAssertEqual(writes, 2)
            XCTAssertEqual(board.string(forType: .string), "保留")
        }
    }

    @MainActor
    func testCopyDuringSettlingPreventsSendingAndPreservesNewOwner() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("原文", forType: .string)
        var changes: [Int] = []
        var externalCount: Int?
        do {
            try await TemporaryPasteboard.paste(
                "临时", on: board, stillFocused: { true },
                sendPaste: {
                    XCTFail("等待期间用户已复制新的内容，不能发送粘贴")
                    return true
                },
                didWrite: { change in
                    changes.append(change)
                    guard changes.count == 1 else { return }
                    // 在主线程下一次可运行时模拟用户复制。若实现同步阻塞或写入后立即投递，
                    // 这里将来不及先执行，sendPaste 中的断言会失败。
                    Task { @MainActor in
                        board.clearContents()
                        board.setString("新的复制", forType: .string)
                        externalCount = board.changeCount
                    }
                })
            XCTFail("应报告已失去剪贴板所有权")
        } catch TextInsertion.Failure.clipboard {}
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(externalCount, board.changeCount)
        XCTAssertEqual(board.string(forType: .string), "新的复制")
    }

    @MainActor
    func testCancellationDuringSettlingRestoresOriginalWithoutSending() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("保留", forType: .string)
        var writes = 0
        let pending = Task { @MainActor in
            try await TemporaryPasteboard.paste(
                "临时", on: board, settleDelay: .seconds(1),
                stillFocused: { true },
                sendPaste: {
                    XCTFail("取消后不能再发送")
                    return true
                }, didWrite: { _ in writes += 1 })
        }
        // 先等临时内容确实发布，再取消正在等待的任务。快照及恢复各占一次写入。
        for _ in 0..<200 where writes == 0 { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertEqual(writes, 1)
        pending.cancel()
        do {
            try await pending.value
            XCTFail("应在恢复后报告取消")
        } catch is CancellationError {}
        XCTAssertEqual(writes, 2)
        XCTAssertEqual(board.string(forType: .string), "保留")
    }

    @MainActor
    func testUncertainDeliveryLeavesTimeToReadAndRethrowsAfterRestoration() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("原文", forType: .string)
        let delay = Duration.milliseconds(40)
        var attempts = 0
        var sentAt: ContinuousClock.Instant?
        var restoredAt: ContinuousClock.Instant?
        do {
            try await TemporaryPasteboard.paste(
                "请求", on: board, restoreDelay: delay, settleDelay: .zero,
                stillFocused: { true },
                sendPaste: {
                    attempts += 1
                    sentAt = .now
                    throw TextInsertion.Failure.uncertain
                },
                didWrite: { _ in
                    if sentAt != nil { restoredAt = .now }
                })
            XCTFail("投递结果不确定时不能报告成功")
        } catch TextInsertion.Failure.uncertain {}
        XCTAssertEqual(attempts, 1)
        let elapsed = try XCTUnwrap(sentAt).duration(to: XCTUnwrap(restoredAt))
        XCTAssertGreaterThanOrEqual(elapsed, delay)
        XCTAssertEqual(board.string(forType: .string), "原文")
    }

    @MainActor
    func testThrownFailureBeforeDeliveryRestoresWithoutWaitingForReader() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("原文", forType: .string)
        var events: [String] = []
        do {
            try await TemporaryPasteboard.paste(
                "请求", on: board, restoreDelay: .milliseconds(80),
                settleDelay: .zero, stillFocused: { true },
                sendPaste: {
                    // 明确未送达时，恢复应先于主线程的下一个任务，不依赖绝对耗时断言。
                    Task { @MainActor in events.append("下一轮") }
                    throw TextInsertion.Failure.focus
                },
                didWrite: { _ in
                    if board.string(forType: .string) == "原文" { events.append("恢复") }
                })
            XCTFail("应保留原始错误")
        } catch TextInsertion.Failure.focus {}
        XCTAssertEqual(events.first, "恢复")
        XCTAssertEqual(board.string(forType: .string), "原文")
    }

    @MainActor
    func testQueuedPasteCapturesInterveningExternalCopyOnceAndRestoresIt() async throws {
        let board = NSPasteboard.withUniqueName()
        let name = "Clip3.queued-paste-tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
        }
        board.clearContents()
        XCTAssertTrue(board.setString("最初内容", forType: .string))
        let state = AppState(defaults: defaults, pasteboard: board, storageDirectory: nil)
        state.setRecording(true)
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        editor.isRichText = false
        editor.string = "左A右"
        editor.setSelectedRange(NSRange(location: 2, length: 0))

        // 第一笔已发出粘贴、还在给编辑器留出读取时间。用发送回调通知测试，
        // 避免猜测第一笔何时写入。若提前失败，结束信号流让等待者能收到原始错误。
        let (sent, signal) = AsyncStream<Void>.makeStream()
        let first = Task { @MainActor in
            defer { signal.finish() }
            try await TemporaryPasteboard.paste(
                "第一条", on: board, restoreDelay: .milliseconds(100),
                settleDelay: .zero, stillFocused: { true },
                sendPaste: {
                    let received = editor.readSelection(from: board, type: .string)
                    XCTAssertEqual(editor.string, "左A第一条右")
                    signal.yield(())
                    return received
                }, didWrite: { _ in })
        }
        var iterator = sent.makeAsyncIterator()
        guard await iterator.next() != nil else {
            try await first.value
            return XCTFail("第一笔缺少发送回调")
        }

        // 这两个任务都在主线程。创建外部复制任务后直接进入第二笔，直到第二笔
        // 为等待第一笔归还而挂起，外部复制才有机会运行。此处刻意不调用 poll()，
        // 模拟两次定时轮询之间的复制，要求第二笔在实际借用前自行采集。
        let externalCopy = Task { @MainActor in
            XCTAssertEqual(board.string(forType: .string), "第一条")
            board.clearContents()
            XCTAssertTrue(board.setString("外部新复制", forType: .string))
        }
        var secondSends = 0
        try await state.pasteTemporarily(
            .plainText("第二条"), settleDelay: .zero,
            stillFocused: { true },
            sendPaste: {
                secondSends += 1
                XCTAssertEqual(board.string(forType: .string), "第二条")
                XCTAssertEqual(state.history.entries.map(\.text), ["外部新复制"])
                return editor.readSelection(from: board, type: .string)
            })
        await externalCopy.value
        try await first.value

        // 归还后再次轮询。相同内容会被历史去重，故也检查每次采集都会递增的 order。
        XCTAssertEqual(secondSends, 1)
        XCTAssertEqual(editor.string, "左A第一条第二条右")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 8, length: 0))
        XCTAssertEqual(board.string(forType: .string), "外部新复制")
        state.poll()
        XCTAssertEqual(state.history.entries.map(\.text), ["外部新复制"])
        XCTAssertEqual(state.history.entries.map(\.order), [1])
    }

    @MainActor
    func testCancelledPasteAndImmediateSecondPasteRestoreEmptyBoard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        var events: [String] = []
        let first = Task { @MainActor in
            try await TemporaryPasteboard.paste(
                "第一条", on: board, restoreDelay: .milliseconds(40), settleDelay: .zero,
                stillFocused: { true },
                sendPaste: {
                    events.append("首次发出")
                    return true
                },
                didWrite: { _ in
                    if board.pasteboardItems?.isEmpty == true { events.append("首次恢复") }
                })
        }
        for _ in 0..<100 where events.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        first.cancel()
        try await TemporaryPasteboard.paste(
            "第二条", on: board, restoreDelay: .zero, stillFocused: { true },
            sendPaste: {
                events.append("再次发出")
                return true
            }, didWrite: { _ in })
        do {
            try await first.value
            XCTFail("取消不能省略恢复")
        } catch is CancellationError {}
        XCTAssertEqual(events, ["首次发出", "首次恢复", "再次发出"])
        XCTAssertEqual(board.pasteboardItems?.count, 0)
    }
}
