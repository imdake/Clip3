import AppKit
import Clip3Core
import XCTest

@testable import Clip3

/// 使用独立命名剪贴板和独立 UserDefaults 域，测试不会读取或覆盖用户的系统剪贴板，
/// 也不会修改真正的 Clip3 开关和快捷键。这些场景验证 Core 与 AppKit 的接缝。
final class PasteboardTests: XCTestCase {
    /// 预期值刻意不从生产常量生成，避免产品标识和测试同时退回旧值却仍然通过。
    /// 仅检查默认目录路径与钥匙串查询所用服务名，不打开用户历史库、不查钥匙串。
    @MainActor
    func testClip3UsesItsOwnStorageAndPasteboardIdentifiers() {
        XCTAssertEqual(Clip3Identity.bundleIdentifier, "cn.likexin.clip3")
        XCTAssertEqual(HistoryRepository.defaultDirectory.lastPathComponent, "cn.likexin.clip3")
        XCTAssertEqual(KeychainCredentialStore.service, "cn.likexin.clip3.ai")
        XCTAssertEqual(Notification.Name.clip3LanguageChanged.rawValue, "cn.likexin.clip3.languageChanged")

        withState { state, board, _ in
            XCTAssertTrue(state.showOnboarding)
            XCTAssertFalse(state.recordingEnabled)
            XCTAssertTrue(state.history.entries.isEmpty)
            XCTAssertTrue(state.ai.settings.services.isEmpty)
            XCTAssertFalse(state.ai.settings.automaticOCR)
            XCTAssertNotNil(state.write("Clip3"))
            XCTAssertNotNil(board.string(forType: .init("cn.likexin.clip3.internal")))
        }
    }

    @MainActor
    func testHistoryClickPreferenceSurvivesUpgradeAndRelaunch() {
        withState { state, board, defaults in
            XCTAssertEqual(state.historyClickAction, .insert)
            let count = board.changeCount
            defaults.set(true, forKey: "copyOnClick")
            XCTAssertEqual(HistoryClickAction.load(from: defaults), .copy)
            defaults.set(false, forKey: "copyOnClick")
            XCTAssertEqual(HistoryClickAction.load(from: defaults), .preview)
            defaults.set(true, forKey: "insertOnClick")
            XCTAssertEqual(HistoryClickAction.load(from: defaults), .insert)
            defaults.set(false, forKey: "insertOnClick")
            XCTAssertEqual(HistoryClickAction.load(from: defaults), .preview)
            // 用户重新选择后，新枚举值必须始终优先于历史布尔开关。
            for choice in HistoryClickAction.allCases {
                state.setHistoryClickAction(choice)
                let reopened = AppState(defaults: defaults, pasteboard: board, storageDirectory: nil)
                XCTAssertEqual(reopened.historyClickAction, choice)
            }
            XCTAssertEqual(board.changeCount, count, "更改偏好不能写入剪贴板")
        }
    }

    @MainActor
    private func withState(_ test: (AppState, NSPasteboard, UserDefaults) -> Void) {
        let name = "\(Clip3Identity.bundleIdentifier).tests.\(UUID().uuidString)"
        let board = NSPasteboard(name: NSPasteboard.Name(name))
        let defaults = UserDefaults(suiteName: name)!
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
        }
        let state = AppState(defaults: defaults, pasteboard: board, storageDirectory: nil)
        test(state, board, defaults)
    }

    @MainActor
    private func externalCopy(_ text: String, into board: NSPasteboard) {
        board.clearContents()
        board.setString(text, forType: .string)
    }

    @MainActor
    func testDoesNotCaptureUntilEnabledOrBackfillPausedCopies() {
        withState { state, board, _ in
            externalCopy("before consent", into: board)
            state.poll()
            XCTAssertTrue(state.history.entries.isEmpty)
            state.setRecording(true)
            state.poll()
            XCTAssertTrue(state.history.entries.isEmpty)
            externalCopy("new copy", into: board)
            state.poll()
            XCTAssertEqual(state.history.entries.map(\.text), ["new copy"])
            state.setRecording(false)
            externalCopy("while paused", into: board)
            state.setRecording(true)
            state.poll()
            XCTAssertEqual(state.history.entries.map(\.text), ["new copy"])
        }
    }

    @MainActor
    func testInternalWriteDoesNotDuplicateButExternalRepeatStillCounts() {
        withState { state, board, _ in
            state.setRecording(true)
            externalCopy("first", into: board)
            state.poll()
            let originalID = state.history.entries[0].id
            externalCopy("second", into: board)
            state.poll()
            XCTAssertNotNil(state.write("first"))
            state.poll()
            XCTAssertEqual(state.history.entries.map(\.text), ["second", "first"])
            externalCopy("first", into: board)
            state.poll()
            XCTAssertEqual(state.history.entries.map(\.text), ["first", "second"])
            XCTAssertEqual(state.history.entries[0].id, originalID)
        }
    }

    @MainActor
    func testSensitiveMarkerPreventsHistoryCapture() {
        withState { state, board, _ in
            state.setRecording(true)
            let item = NSPasteboardItem()
            item.setString("private", forType: .string)
            item.setString("", forType: .init("org.nspasteboard.ConcealedType"))
            board.clearContents()
            board.writeObjects([item])
            state.poll()
            XCTAssertTrue(state.history.entries.isEmpty)
        }
    }

    @MainActor
    func testDeletingHistoryDoesNotChangeClipboardOrSelectAnotherRow() {
        withState { state, board, _ in
            state.setRecording(true)
            externalCopy("retained clipboard", into: board)
            state.poll()
            let id = state.history.entries[0].id
            state.selectedID = id
            state.delete(id)
            XCTAssertNil(state.selectedID)
            XCTAssertEqual(board.string(forType: .string), "retained clipboard")
        }
    }
}
