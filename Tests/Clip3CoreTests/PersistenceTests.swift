import CSQLite
import Foundation
import XCTest

@testable import Clip3Core

/// 所有持久化测试使用临时目录。真实数据目录和用户剪贴板从不参与测试。
final class PersistenceTests: XCTestCase {
    func testOCRIsPersistedAndSearchableAfterReopen() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let content = ClipboardContent(
            kind: .image, text: "", representations: [.init(type: "public.png", data: Data([1, 2]))])
        var buffer = HistoryBuffer()
        buffer.record(content)
        buffer.updateOCR(
            buffer.entries[0].id, result: OCRRecord(status: .success, text: "图片里的 Hello 文字", cacheKey: "fixture"))
        try await HistoryRepository(directory: folder).save(buffer.entries, adding: [content.contentID: content])
        let loaded = try await HistoryRepository(directory: folder).load()
        XCTAssertEqual(loaded[0].ocr?.text, "图片里的 Hello 文字")
        XCTAssertEqual(HistoryBuffer(entries: loaded).search("HELLO 文字").count, 1)
    }

    func testM2MetadataWithoutOCRFieldStillDecodes() throws {
        let entry = HistoryEntry(text: "old entry")
        let data = try JSONEncoder().encode(entry)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "ocr")
        let restored = try JSONDecoder().decode(HistoryEntry.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(restored.ocr)
        XCTAssertEqual(restored.id, entry.id)
    }

    func testEqualTimestampsAndDuplicateMoveKeepOrderingAfterReopen() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = HistoryRepository(directory: folder)
        let one = ClipboardContent.plainText("one")
        let two = ClipboardContent.plainText("two")
        var buffer = HistoryBuffer()
        let date = Date(timeIntervalSince1970: 0)
        buffer.record(one, at: date)
        buffer.record(two, at: date)
        try await repository.save(buffer.entries, adding: [one.contentID: one, two.contentID: two])
        buffer.record(one, at: date)
        try await repository.save(buffer.entries)
        let loaded = try await HistoryRepository(directory: folder).load()
        XCTAssertEqual(loaded.map(\.text), ["one", "two"])
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Clip3Tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testReopeningPreservesIdentityPinAndOriginalFormats() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let content = ClipboardContent(
            kind: .richText, text: "你好 Clip3",
            representations: [
                .init(type: "public.utf8-plain-text", data: Data("你好 Clip3".utf8)),
                .init(type: "public.html", data: Data("<b>你好 Clip3</b>".utf8)),
            ])
        var buffer = HistoryBuffer()
        buffer.record(content)
        let id = buffer.entries[0].id
        buffer.togglePin(id)
        let first = HistoryRepository(directory: folder)
        _ = try await first.load()
        try await first.save(buffer.entries, adding: [content.contentID: content])

        let reopened = HistoryRepository(directory: folder)
        let loaded = try await reopened.load()
        XCTAssertEqual(loaded, buffer.entries)
        XCTAssertEqual(loaded[0].id, id)
        XCTAssertTrue(loaded[0].isPinned)
        let restored = try await reopened.content(for: loaded[0])
        XCTAssertEqual(restored, content)
    }

    func testDeletingRemovesOnlyUnreferencedContentFile() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = HistoryRepository(directory: folder)
        _ = try await repository.load()
        let first = ClipboardContent.plainText("remove")
        let pinned = ClipboardContent.plainText("keep")
        var buffer = HistoryBuffer()
        buffer.record(first)
        buffer.record(pinned)
        buffer.togglePin(buffer.entries[0].id)
        try await repository.save(buffer.entries, adding: [first.contentID: first, pinned.contentID: pinned])
        buffer.clearUnpinned()
        try await repository.save(buffer.entries)
        let loaded = try await repository.load()
        XCTAssertEqual(loaded.map(\.text), ["keep"])
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: folder.appendingPathComponent("Contents/\(first.contentID).clip").path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: folder.appendingPathComponent("Contents/\(pinned.contentID).clip").path))
    }

    func testDatabaseLockKeepsPreviousHistoryAndAllowsRetryWithoutLosingPayload() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = HistoryRepository(directory: folder)
        _ = try await repository.load()
        let original = ClipboardContent.plainText("original")
        let next = ClipboardContent.plainText("pending")
        var buffer = HistoryBuffer()
        buffer.record(original)
        try await repository.save(buffer.entries, adding: [original.contentID: original])
        buffer.record(next)

        var lock: OpaquePointer?
        XCTAssertEqual(sqlite3_open(folder.appendingPathComponent("History.sqlite").path, &lock), SQLITE_OK)
        defer { sqlite3_close(lock) }
        XCTAssertEqual(sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        do {
            try await repository.save(buffer.entries, adding: [next.contentID: next])
            XCTFail("写入锁存在时不应报告保存成功")
        } catch {
            // 写入应失败。下方的重试验证仓库是否仍保留待写原件。
        }
        XCTAssertEqual(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil), SQLITE_OK)
        // 不重新提供 payload，验证失败重试能利用已写文件/待写缓存恢复。
        try await repository.save(buffer.entries)
        let loaded = try await repository.load()
        XCTAssertEqual(loaded.map(\.text), ["pending", "original"])
        let restored = try await repository.content(for: loaded[0])
        XCTAssertEqual(restored, next)
    }

    func testMissingPayloadDoesNotReplacePreviouslyCommittedHistory() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = HistoryRepository(directory: folder)
        let original = ClipboardContent.plainText("original")
        let originalEntry = HistoryEntry(content: original)
        try await repository.save([originalEntry], adding: [original.contentID: original])
        do {
            try await repository.save([HistoryEntry(text: "missing")])
            XCTFail("没有原始内容时应拒绝提交元数据")
        } catch {}
        let reopened = HistoryRepository(directory: folder)
        let loaded = try await reopened.load()
        XCTAssertEqual(loaded, [originalEntry])
    }

    func testCorruptDatabaseIsNotSilentlyReplaced() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let originalBytes = Data("not a sqlite database".utf8)
        let url = folder.appendingPathComponent("History.sqlite")
        try originalBytes.write(to: url)
        do {
            _ = try await HistoryRepository(directory: folder).load()
            XCTFail("损坏文件不应被当作空历史")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url), originalBytes)
    }

    /// 模拟仅还原了 Contents，或同步工具留下一个零字节索引的情况。
    /// 首次打开和失败后的重试都必须保留原件，不能先创建空库再把它们当作孤立文件删除。
    func testMissingOrEmptyIndexPreservesRecoverableContent() async throws {
        for emptyIndex in [false, true] {
            let folder = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: folder) }
            let contents = folder.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let original = ClipboardContent.plainText("recoverable")
            let data = try JSONEncoder().encode(original)
            let file = contents.appendingPathComponent(original.contentID + ".clip")
            try data.write(to: file)
            let index = folder.appendingPathComponent("History.sqlite")
            if emptyIndex { try Data().write(to: index) }

            let repository = HistoryRepository(directory: folder)
            for _ in 0..<2 {
                do {
                    _ = try await repository.load()
                    XCTFail("缺失或空白索引不能作为新安装处理")
                } catch HistoryStorageError.invalidData {}
                XCTAssertEqual(try Data(contentsOf: file), data)
                if emptyIndex {
                    XCTAssertEqual(try Data(contentsOf: index), Data())
                } else {
                    XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
                }
            }
        }
    }

    /// 有效历史库仍需清理未提交的文件，但不能递归删除恰好使用相同名称格式的目录。
    func testOrphanCleanupOnlyRemovesRegularContentFiles() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await HistoryRepository(directory: folder).load()
        let contents = folder.appendingPathComponent("Contents")
        let orphan = contents.appendingPathComponent(ClipboardContent.plainText("orphan").contentID + ".clip")
        try Data("orphan".utf8).write(to: orphan)
        let other = contents.appendingPathComponent(ClipboardContent.plainText("directory").contentID + ".clip")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let child = other.appendingPathComponent("keep")
        try Data("keep".utf8).write(to: child)

        _ = try await HistoryRepository(directory: folder).load()
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertEqual(try Data(contentsOf: child), Data("keep".utf8))
    }

    func testLinkedContentsDirectoryCannotTriggerCleanupOutsideRepository() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        // 这里的“外部”仍位于本测试专属的临时目录，无需访问真实用户文件。
        let folder = root.appendingPathComponent("History")
        let external = root.appendingPathComponent("External")
        // 先建立合法的 v1 索引，排除“缺少索引”保护提前拦截导致的假通过。
        _ = try await HistoryRepository(directory: folder).load()
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Contents"))
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: false)
        let file = external.appendingPathComponent(ClipboardContent.plainText("keep").contentID + ".clip")
        try Data("keep".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("Contents"), withDestinationURL: external)
        do {
            _ = try await HistoryRepository(directory: folder).load()
            XCTFail("不能扫描或清理链接指向的外部目录")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: file), Data("keep".utf8))
    }
}
