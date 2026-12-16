import AppKit
import Clip3Core
import XCTest

@testable import Clip3

/// 复现同一面板同时存在文字、带样式的文字和截图。只操作独立命名的剪贴板，
/// 通过正式的采集和复制路径核对原始字节，避免只检查图标而漏掉实际复制的格式。
final class HistoryClickActionTests: XCTestCase {
    @MainActor
    func testPrimaryAlternateAndReturnUseOnePreferenceForAllFormats() async throws {
        let domain = "Clip3.click-tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }
        let state = AppState(defaults: defaults, pasteboard: board, storageDirectory: nil)
        state.setRecording(true)
        let plain = NSPasteboardItem()
        plain.setString("REVIEW", forType: .string)
        let styled = NSPasteboardItem()
        styled.setString("Clip3", forType: .string)
        styled.setString("<strong>Clip3</strong>", forType: .html)
        let picture = NSPasteboardItem()
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        picture.setData(png, forType: .png)
        for item in [plain, styled, picture] {
            board.clearContents()
            XCTAssertTrue(board.writeObjects([item]))
            state.poll()
        }
        state.setRecording(false)
        XCTAssertEqual(state.history.entries.map(\.kind), [.image, .richText, .text])
        let imageID = try XCTUnwrap(state.history.entries.first?.id)
        state.ai.saveOCR(imageID, OCRRecord(status: .success, text: "不可代替原图", cacheKey: "test", engine: .local))
        for entry in state.history.entries {
            if entry.kind == .image { XCTAssertEqual(entry.ocr?.text, "不可代替原图") }
            state.selectedID = entry.id
            for preference in HistoryClickAction.allCases {
                state.setHistoryClickAction(preference)
                XCTAssertEqual(state.historyClickAction.alternate.symbol, preference == .preview ? "doc.on.doc" : "eye")
                enum Gesture { case click, hoverButton, enter, commandEnter }
                for gesture in [Gesture.click, .hoverButton, .enter, .commandEnter] {
                    board.clearContents()
                    board.setString("keep", forType: .string)
                    let count = board.changeCount
                    var actions: [HistoryAction] = []
                    var previews: [UUID] = []
                    let select: (UUID, HistoryAction) -> Void = { id, action in
                        XCTAssertEqual(id, entry.id)
                        actions.append(action)
                    }
                    let preview: (HistoryEntry) -> Void = { previews.append($0.id) }
                    switch gesture {
                    case .click:
                        state.historyClickAction.perform(entry, select: select, preview: preview)
                    case .hoverButton:
                        state.historyClickAction.alternate.perform(entry, select: select, preview: preview)
                    case .enter, .commandEnter:
                        PanelController.performReturn(
                            in: state, insertText: gesture == .commandEnter,
                            select: select, preview: preview)
                    }
                    if gesture == .commandEnter {
                        XCTAssertEqual(actions, entry.kind == .image ? [] : [.insertText])
                        XCTAssertTrue(previews.isEmpty)
                    } else if preference == .insert && gesture != .hoverButton {
                        XCTAssertEqual(actions, [.insertOriginal])
                        XCTAssertTrue(previews.isEmpty)
                        let action = try XCTUnwrap(actions.first)
                        XCTAssertTrue(action.isInsertion, "插入不能显示已复制")
                        var received: [ClipboardContent] = []
                        try await action.perform(id: entry.id, in: state) { received.append($0) }
                        XCTAssertEqual(received.count, 1)
                        let content = try XCTUnwrap(received.first)
                        XCTAssertEqual(content.kind, entry.kind)
                        XCTAssertEqual(content.contentID, entry.contentID)
                        XCTAssertEqual(board.changeCount, count, "分派插入时不能先永久覆盖剪贴板")
                    } else if gesture == .hoverButton ? preference == .preview : preference == .copy {
                        XCTAssertEqual(actions, [.copyOriginal])
                        XCTAssertTrue(previews.isEmpty)
                        let action = try XCTUnwrap(actions.first)
                        XCTAssertFalse(action.isInsertion)
                        try await action.perform(id: entry.id, in: state) { _ in XCTFail("不应触发插入") }
                        switch entry.kind {
                        case .image:
                            XCTAssertEqual(board.data(forType: .png), png)
                            XCTAssertNil(board.string(forType: .string))
                        case .richText:
                            XCTAssertEqual(board.string(forType: .html), "<strong>Clip3</strong>")
                            XCTAssertEqual(board.string(forType: .string), "Clip3")
                        case .text:
                            XCTAssertEqual(board.string(forType: .string), "REVIEW")
                        }
                    } else {
                        XCTAssertEqual(previews, [entry.id])
                        XCTAssertTrue(actions.isEmpty)
                        XCTAssertEqual(board.changeCount, count)
                    }
                }
            }
        }
    }
}
