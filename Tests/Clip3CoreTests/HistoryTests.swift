import XCTest

@testable import Clip3Core

final class HistoryTests: XCTestCase {
    func testPinnedEntriesDoNotCountTowardLimitAndSurviveOrdinaryClear() {
        var history = HistoryBuffer(capacity: 2)
        history.record("pinned")
        let pinnedID = history.entries[0].id
        history.togglePin(pinnedID)
        history.record("a")
        history.record("b")
        history.record("c")
        XCTAssertEqual(history.entries.map(\.text), ["c", "b", "pinned"])
        XCTAssertEqual(history.ordinaryCount, 2)
        history.clearUnpinned()
        XCTAssertEqual(history.entries.map(\.id), [pinnedID])
    }

    func testUnpinAndLowerCapacityEvictOnlyOldestOrdinaryEntries() {
        var history = HistoryBuffer(capacity: 2)
        history.record("old")
        let old = history.entries[0].id
        history.togglePin(old)
        history.record("a")
        history.record("b")
        history.togglePin(old)
        XCTAssertEqual(history.entries.map(\.text), ["b", "a"])
        history.setCapacity(1)
        XCTAssertEqual(history.entries.map(\.text), ["b"])
    }

    func testQuotaRejectsUnstorableNewItemWithoutDeletingExistingHistory() {
        var history = HistoryBuffer(capacity: 5, byteLimit: 10)
        history.record("12345678")
        history.togglePin(history.entries[0].id)
        history.record("ab")
        history.record("cannot fit")
        XCTAssertEqual(history.entries.map(\.text), ["ab", "12345678"])
    }

    func testRichTextStylesAreNotDeduplicatedByPlainText() {
        let one = ClipboardContent(
            kind: .richText, text: "same", representations: [.init(type: "public.html", data: Data("<b>same</b>".utf8))]
        )
        let two = ClipboardContent(
            kind: .richText, text: "same", representations: [.init(type: "public.html", data: Data("<i>same</i>".utf8))]
        )
        var history = HistoryBuffer()
        history.record(one)
        history.record(two)
        XCTAssertEqual(history.entries.count, 2)
    }

    func testFingerprintDoesNotDependOnFormatEnumerationOrder() {
        let formats: [PayloadRepresentation] = [
            .init(type: "a", data: Data([1, 2])), .init(type: "b", data: Data([3])),
        ]
        let one = ClipboardContent(kind: .text, text: "", representations: formats)
        let two = ClipboardContent(kind: .text, text: "", representations: Array(formats.reversed()))
        XCTAssertEqual(one.contentID, two.contentID)
    }

    func testDuplicateKeepsIdentityAndMovesToFront() {
        var history = HistoryBuffer(capacity: 3)
        history.record("first", at: Date(timeIntervalSince1970: 1))
        let originalID = history.entries[0].id
        history.record("second")
        history.record("first", at: Date(timeIntervalSince1970: 3))
        XCTAssertEqual(history.entries.count, 2)
        XCTAssertEqual(history.entries[0].id, originalID)
        XCTAssertEqual(history.entries[0].copiedAt, Date(timeIntervalSince1970: 3))
    }

    func testCapacityEvictsOldestAndPreservesWhitespace() {
        var history = HistoryBuffer(capacity: 2)
        history.record("oldest")
        history.record("line\n")
        history.record("  text  ")
        XCTAssertEqual(history.entries.map(\.text), ["  text  ", "line\n"])
        history.record("")
        XCTAssertEqual(history.entries.count, 2)
    }

    func testSearchRequiresAllTermsAndHandlesChinese() {
        var history = HistoryBuffer()
        history.record("Clip3 剪贴板\nHello World")
        history.record("Hello only")
        XCTAssertEqual(history.search("HELLO 剪贴").count, 1)
        XCTAssertEqual(history.search("Hello missing").count, 0)
        XCTAssertEqual(history.search(" \n ").count, 2)
    }

    func testDeleteByIDDoesNotRemoveOtherEntry() {
        var history = HistoryBuffer()
        history.record("a")
        history.record("b")
        history.remove(history.entries[1].id)
        XCTAssertEqual(history.entries.map(\.text), ["b"])
        history.clear()
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testInternalWriteIsIgnoredButNextExternalCopyIsNot() {
        var cursor = PasteboardCursor(changeCount: 10)
        cursor.markOwnWrite(11)
        XCTAssertFalse(cursor.consume(11))
        XCTAssertFalse(cursor.consume(11))
        XCTAssertTrue(cursor.consume(12))
    }

    func testExternalCopyRacingPastInternalWriteIsCaptured() {
        var cursor = PasteboardCursor(changeCount: 10)
        cursor.markOwnWrite(11)
        XCTAssertTrue(cursor.consume(12))
        XCTAssertFalse(cursor.consume(12))
    }
}
