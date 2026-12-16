import AppKit
import Clip3Core
import XCTest

@testable import Clip3

final class ContentTests: XCTestCase {
    @MainActor
    func testTypeFilterCombinesWithQueryAndResetOnOpen() throws {
        let name = "\(Clip3Identity.bundleIdentifier).filter-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let board = NSPasteboard(name: .init(name))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
        }
        let state = AppState(defaults: defaults, pasteboard: board, storageDirectory: nil)
        state.setRecording(true)
        board.clearContents()
        board.setString("hello plain", forType: .string)
        state.poll()
        let rich = NSPasteboardItem()
        rich.setString("hello rich", forType: .string)
        rich.setString("<b>hello rich</b>", forType: .html)
        board.clearContents()
        board.writeObjects([rich])
        state.poll()
        state.query = "HELLO"
        state.typeFilter = .text
        XCTAssertEqual(state.filteredEntries.map(\.text), ["hello plain"])
        state.typeFilter = .richText
        XCTAssertEqual(state.filteredEntries.map(\.text), ["hello rich"])
        state.typeFilter = .image
        XCTAssertTrue(state.filteredEntries.isEmpty)
        state.preparePanel()
        XCTAssertEqual(state.typeFilter, .all)
        XCTAssertEqual(state.query, "")
        XCTAssertEqual(state.filteredEntries.count, 2)
    }

    /// 命名剪贴板不触碰用户正在使用的 generalPasteboard；每个测试结束主动释放。
    @MainActor
    private func withBoard(_ action: (NSPasteboard) throws -> Void) rethrows {
        let board = NSPasteboard(name: .init("\(Clip3Identity.bundleIdentifier).content-tests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        try action(board)
    }

    @MainActor
    func testRichTextPreservesOriginalHTMLAndPlainTextRepresentations() throws {
        try withBoard { board in
            let html = "<p><b>你好 Clip3</b></p>"
            let item = NSPasteboardItem()
            item.setString("你好 Clip3", forType: .string)
            item.setString(html, forType: .html)
            board.writeObjects([item])
            let content = try XCTUnwrap(ClipboardCodec.read(board))
            XCTAssertEqual(content.kind, .richText)
            XCTAssertEqual(content.text, "你好 Clip3")
            XCTAssertEqual(
                content.representations.first { $0.type == NSPasteboard.PasteboardType.html.rawValue }?.data,
                Data(html.utf8))
        }
    }

    @MainActor
    func testImageSnapshotAndThumbnail() throws {
        try withBoard { board in
            // 测试生成 2×2 像素的 PNG，不依赖网络或用户的图片文件。
            let bitmap = try XCTUnwrap(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32))
            bitmap.setColor(try XCTUnwrap(NSColor.systemBlue.usingColorSpace(.deviceRGB)), atX: 0, y: 0)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            board.writeObjects([item])
            let content = try XCTUnwrap(ClipboardCodec.read(board))
            XCTAssertEqual(content.kind, .image)
            XCTAssertEqual(content.representations.first?.data, png)
            XCTAssertNotNil(ClipboardCodec.thumbnail(content))
            let preview = try XCTUnwrap(ClipboardCodec.previewImage(content))
            XCTAssertEqual(preview.width, 2)
            XCTAssertEqual(preview.height, 2)
        }
    }

    func testHTMLFallbackExtractsTextWithoutRenderingExternalResources() {
        let html = "<p>Hello &amp; 你好</p><script>private()</script><img src='https://example.invalid/private.png'>"
        XCTAssertEqual(ClipboardCodec.searchableHTML(html), "Hello & 你好")
    }

    /// 用独立目录、设置域和命名剪贴板模拟真实保存队列。即使断言抛错，也先等写入结束再删目录。
    @MainActor
    private func withPersistentStore(_ body: @MainActor (AppState, NSPasteboard, URL) async throws -> Void) async throws
    {
        let name = "\(Clip3Identity.bundleIdentifier).pending-tests.\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = UserDefaults(suiteName: name)!
        let board = NSPasteboard(name: .init(name))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        let state = AppState(defaults: defaults, pasteboard: board, storageDirectory: folder)
        await state.waitForPersistence()
        XCTAssertNil(state.storageError)
        do { try await body(state, board, folder) } catch {
            await state.waitForPersistence()
            throw error
        }
        await state.waitForPersistence()
    }

    @MainActor
    func testPendingRichTextIsReadableBeforeLaterSavesAndRejectsDeletedEntry() async throws {
        try await withPersistentStore { state, board, _ in
            state.setRecording(true)
            @MainActor func capture() throws -> HistoryEntry {
                let item = NSPasteboardItem()
                item.setString("原件", forType: .string)
                item.setString("<b>原件</b>", forType: .html)
                board.clearContents()
                XCTAssertTrue(board.writeObjects([item]))
                state.poll()
                return try XCTUnwrap(state.history.entries.first)
            }
            let old = try capture()
            state.delete(old.id)
            let current = try capture()
            XCTAssertEqual(old.contentID, current.contentID)
            XCTAssertNotEqual(old.id, current.id)
            XCTAssertTrue(state.saveGeneratedText("无关的后续任务"))
            let result = try await state.content(for: current)
            // 同一主线程上入队后直接读取，保存任务尚未执行。用状态验证没有排空队列，避开计时误差。
            XCTAssertTrue(state.isSaving)
            XCTAssertEqual(result.kind, .richText)
            XCTAssertEqual(result.contentID, current.contentID)
            do {
                _ = try await state.content(for: old)
                XCTFail("删除后重新复制相同内容不能让旧请求恢复有效")
            } catch HistoryStorageError.missingContent {}

            await state.waitForPersistence()
            XCTAssertNil(state.storageError)
            let stored = try await state.content(for: current)
            XCTAssertEqual(stored, result)
        }
    }

    @MainActor
    func testFailedSaveKeepsOriginalUntilRetryAndHonorsCancellation() async throws {
        try await withPersistentStore { state, _, folder in
            // 临时移走原件目录制造可恢复的写入失败，不依赖权限设置或磁盘状态。
            let contents = folder.appendingPathComponent("Contents")
            let parked = folder.appendingPathComponent("parked")
            try FileManager.default.moveItem(at: contents, to: parked)
            XCTAssertTrue(state.saveGeneratedText("等待重试"))
            let entry = try XCTUnwrap(state.history.entries.first)
            await state.waitForPersistence()
            XCTAssertNotNil(state.storageError)
            let pending = try await state.content(for: entry)
            XCTAssertEqual(pending.text, "等待重试")
            let read = Task { @MainActor in try await state.content(for: entry) }
            read.cancel()
            do {
                _ = try await read.value
                XCTFail("内存命中也必须响应取消")
            } catch is CancellationError {}

            try FileManager.default.moveItem(at: parked, to: contents)
            state.retryStorage()
            await state.waitForPersistence()
            XCTAssertNil(state.storageError)
            // 提交成功后不应让内存引用长期遮蔽原件文件的缺失。
            try FileManager.default.moveItem(at: contents, to: parked)
            do {
                _ = try await state.content(for: entry)
                XCTFail("提交成功后应该释放内存中的原件")
            } catch HistoryStorageError.missingContent {}
        }
    }

    @MainActor
    func testAppStateRestoresPersistentHistoryCapacityAndPinnedStatus() async throws {
        let identifier = "\(Clip3Identity.bundleIdentifier).state-tests.\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(identifier)
        let defaults = UserDefaults(suiteName: identifier)!
        let board = NSPasteboard(name: .init(identifier))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: identifier)
            try? FileManager.default.removeItem(at: folder)
        }
        let first = AppState(defaults: defaults, pasteboard: board, storageDirectory: folder)
        await first.waitForPersistence()
        XCTAssertNil(first.storageError)
        first.setRecording(true)
        first.setCapacity(25)
        board.clearContents()
        board.setString("persisted", forType: .string)
        first.poll()
        let id = try XCTUnwrap(first.history.entries.first?.id)
        first.togglePin(id)
        await first.waitForPersistence()
        XCTAssertNil(first.storageError)

        let second = AppState(defaults: defaults, pasteboard: board, storageDirectory: folder)
        await second.waitForPersistence()
        XCTAssertNil(second.storageError)
        XCTAssertEqual(second.history.capacity, 25)
        XCTAssertEqual(second.history.entries.first?.id, id)
        XCTAssertEqual(second.history.pinnedCount, 1)
        let content = try await second.content(for: second.history.entries[0])
        XCTAssertEqual(content.text, "persisted")
    }
}
