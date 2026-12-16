import AppKit
import Clip3Core
import XCTest

@testable import Clip3

/// 在独立的 AppKit 编辑器和命名剪贴板上跑完整插入操作。只替换跨进程的按键发送端，
/// 让 NSTextView 通过自己的粘贴接口读取文字，不把测试材料放到用户的系统剪贴板。
final class CompatibleInsertionTests: XCTestCase {
    @MainActor
    func testOriginalFieldMayBeSampledImmediatelyButMustStabilize() {
        typealias Timing = InsertionTarget.FocusTiming
        for id in [
            "com.google.Chrome", "com.apple.Safari", "com.microsoft.edgemac", "com.microsoft.VSCode",
            "com.openai.codex", "com.electron.lark", "com.electron.feishu",
        ] {
            for kind in [ContentKind.text, .image, .richText] {
                let source = Timing.forSource(
                    bundleID: id, kind: kind, container: false,
                    hasWindow: true, identifiedEditor: true)
                let checked = source.verified(.field, sameField: true)
                XCTAssertEqual(checked, .originalField, id)
                XCTAssertEqual(checked.firstProbeDelay(custom: true), .zero)
                XCTAssertEqual(checked.pasteboardDelay, .milliseconds(45))
                for ms in [0, 20, 39, 40] {
                    XCTAssertEqual(
                        InsertionTarget.settled(
                            .field, custom: true, activeFor: .milliseconds(ms),
                            unchangedFor: .milliseconds(ms), timing: checked), ms >= 40)
                }
                XCTAssertEqual(source.verified(.field, sameField: false), .standard)
                for resolution in [InsertionTarget.Resolution.canvas, .wait, .refocus] {
                    XCTAssertEqual(source.verified(resolution, sameField: true), .standard)
                }
            }
            XCTAssertEqual(
                Timing.forSource(
                    bundleID: id, kind: .text, container: false,
                    hasWindow: false, identifiedEditor: true), .standard)
            XCTAssertEqual(Timing.forSource(bundleID: id, kind: .text, container: true, hasWindow: true), .standard)
        }
        XCTAssertEqual(
            Timing.forSource(
                bundleID: "unknown", kind: .text, container: false,
                hasWindow: true, identifiedEditor: true), .standard)
    }

    @MainActor
    func testUnverifiedObservationsAndIdentityChangesRestartFocusTiming() {
        let start = ContinuousClock.now
        for pause in [InsertionTarget.Resolution.wait, .refocus] {
            var clock = InsertionTarget.FocusStability()
            XCTAssertEqual(clock.observe(.field, sameAsLast: false, at: start), .zero)
            XCTAssertEqual(clock.observe(pause, sameAsLast: true, at: start + .milliseconds(30)), .zero)
            XCTAssertEqual(clock.observe(.field, sameAsLast: true, at: start + .milliseconds(90)), .zero)
            XCTAssertEqual(clock.observe(.field, sameAsLast: true, at: start + .milliseconds(130)), .milliseconds(40))
            XCTAssertEqual(clock.observe(.field, sameAsLast: false, at: start + .milliseconds(160)), .zero)
        }
    }

    /// 使用录屏中相同的场景，连续选择同一份纯文本，Sublime 只暴露原画布。
    /// 第一次采样不能直接写入。确认前台和连续稳定时间后，无需再等网页子节点。
    @MainActor
    func testSublimeWaitsForStableOriginalCanvasWithoutWaitingForWebContent() {
        typealias Timing = InsertionTarget.FocusTiming
        let source = Timing.forSource(bundleID: "com.sublimetext.4", kind: .text, container: true, hasWindow: true)
        XCTAssertEqual(source, .sublimeText)
        XCTAssertEqual(
            Timing.forSource(bundleID: "com.sublimetext.3", kind: .text, container: true, hasWindow: true), source)
        func ready(active: Int, stable: Int, same: Bool = true, window: Bool = true, blocked: Bool = false) -> Bool {
            let result = InsertionTarget.resolve(
                sameWindow: window, sameField: same, originalEditor: false,
                originalContainer: true, currentEditor: false, currentContainer: true, blocked: blocked,
                custom: true, withinOriginalPage: !same)
            return InsertionTarget.settled(
                result, custom: true, activeFor: .milliseconds(active),
                unchangedFor: .milliseconds(stable), timing: source.verified(result, sameField: same))
        }
        XCTAssertEqual(source.firstProbeDelay(custom: true), .zero)
        XCTAssertFalse(ready(active: 0, stable: 0), "前台通知只触发采样，不能直接粘贴")
        XCTAssertFalse(ready(active: 19, stable: 19))
        XCTAssertTrue(ready(active: 20, stable: 20), "同一个画布完成两次核对，无需额外等待")
        XCTAssertFalse(ready(active: 20, stable: 0))
        XCTAssertFalse(ready(active: 40, stable: 19), "短暂丢失目标后必须重新累计稳定时间")
        XCTAssertTrue(ready(active: 40, stable: 20))
        XCTAssertFalse(ready(active: 60, stable: 0))
        XCTAssertTrue(ready(active: 60, stable: 40))
        XCTAssertFalse(ready(active: 60, stable: 40, same: false))
        XCTAssertFalse(ready(active: 500, stable: 400, window: false))
        XCTAssertFalse(ready(active: 500, stable: 400, blocked: true))
        XCTAssertEqual(source.verified(.canvas, sameField: true).pasteboardDelay, .milliseconds(10))
        XCTAssertEqual(source.verified(.canvas, sameField: false), .standard)
        for result in [InsertionTarget.Resolution.field, .refocus, .wait] {
            XCTAssertEqual(source.verified(result, sameField: true), .standard)
        }
    }

    @MainActor
    func testFastCanvasTimingIsLimitedToIdentifiableSublimeTextDocuments() {
        typealias Timing = InsertionTarget.FocusTiming
        func timing(
            _ id: String? = "com.sublimetext.4", kind: ContentKind = .text,
            container: Bool = true, window: Bool = true
        ) -> Timing {
            Timing.forSource(bundleID: id, kind: kind, container: container, hasWindow: window)
        }
        XCTAssertEqual(timing(nil), .standard)
        for id in [
            "com.sublimetext.4.other", "com.microsoft.VSCode", "com.google.Chrome",
            "com.openai.codex", "com.electron.lark", "com.apple.Safari",
        ] {
            XCTAssertEqual(timing(id), .standard, id)
        }
        XCTAssertEqual(timing(kind: .image), .standard)
        XCTAssertEqual(timing(kind: .richText), .standard)
        XCTAssertEqual(timing(window: false), .standard)
        XCTAssertEqual(timing(container: false), .standard)
        XCTAssertEqual(Timing.standard.firstProbeDelay(custom: true), .milliseconds(70))
        XCTAssertEqual(Timing.standard.firstProbeDelay(custom: false), .milliseconds(20))
        XCTAssertEqual(Timing.standard.pasteboardDelay, .milliseconds(45))
    }

    @MainActor
    func testEditorRoutingAndFocusProtection() {
        for id in [
            "com.openai.codex", "com.electron.lark", "com.sublimetext.4", "com.google.Chrome",
            "com.google.antigravity", "com.t3tools.t3code", "com.anthropic.claudefordesktop",
            "com.apple.Safari", "com.microsoft.edgemac", "org.mozilla.firefox",
        ] {
            XCTAssertTrue(InsertionTarget.usesSystemPaste(id), id)
        }
        XCTAssertFalse(InsertionTarget.usesSystemPaste("com.apple.TextEdit"))
        XCTAssertFalse(InsertionTarget.usesSystemPaste("com.openai.codex.other"))
        XCTAssertFalse(InsertionTarget.usesSystemPaste(nil))

        // 先是原网页输入框，切回时焦点落在网页本身。只能尝试找回旧输入框，
        // 当前台窗口改变、原控件变成另一个输入框、或当前处于安全输入时，绝不能写入。
        func resolve(
            window: Bool = true, same: Bool = true, wasEditor: Bool = true,
            editor: Bool = true, blocked: Bool = false, custom: Bool = true, page: Bool = false
        ) -> InsertionTarget.Resolution {
            InsertionTarget.resolve(
                sameWindow: window, sameField: same, originalEditor: wasEditor,
                originalContainer: !wasEditor, currentEditor: editor,
                currentContainer: !editor, blocked: blocked, custom: custom, withinOriginalPage: page)
        }
        XCTAssertEqual(resolve(same: false, editor: false), .refocus)
        XCTAssertEqual(resolve(), .field)
        XCTAssertEqual(resolve(same: false), .wait)
        XCTAssertEqual(resolve(window: false), .wait)
        XCTAssertEqual(resolve(blocked: true), .wait)
        XCTAssertEqual(resolve(same: false, wasEditor: false), .wait)
        XCTAssertEqual(resolve(same: false, wasEditor: false, page: true), .field)
        XCTAssertEqual(resolve(same: false, wasEditor: false, custom: false, page: true), .wait)
        XCTAssertEqual(resolve(wasEditor: false, editor: false), .canvas)
        XCTAssertEqual(resolve(same: false, wasEditor: false, editor: false), .wait)
        XCTAssertEqual(resolve(same: false, wasEditor: false, editor: false, page: true), .canvas)
        XCTAssertEqual(resolve(window: false, same: false, wasEditor: false, editor: false, page: true), .wait)
        XCTAssertEqual(resolve(same: false, wasEditor: false, editor: false, blocked: true, page: true), .wait)
        XCTAssertEqual(resolve(wasEditor: false, editor: false, custom: false), .wait)
        XCTAssertEqual(resolve(wasEditor: false, editor: false, blocked: true), .wait)
        XCTAssertEqual(resolve(window: false, wasEditor: false, editor: false), .wait)
    }

    /// 复现 Antigravity 切回后先报告网页或其分组，稍后才报告 Message input 的顺序。
    /// 用虚拟时间核对“何时允许发送”，避免依赖机器负载和真实聊天窗口。
    @MainActor
    func testAntigravityWaitsForTheActualEditorBeforeBorrowingClipboard() {
        let custom = InsertionTarget.usesSystemPaste("com.google.antigravity")
        func mayDeliver(
            at time: Int, stableFor: Int, isEditor: Bool, same: Bool,
            related: Bool, sameWindow: Bool = true, blocked: Bool = false
        ) -> Bool {
            let result = InsertionTarget.resolve(
                sameWindow: sameWindow, sameField: same, originalEditor: false,
                originalContainer: true, currentEditor: isEditor, currentContainer: !isEditor,
                blocked: blocked, custom: custom, withinOriginalPage: related)
            return InsertionTarget.settled(
                result, custom: custom,
                activeFor: .milliseconds(time), unchangedFor: .milliseconds(stableFor))
        }
        XCTAssertFalse(mayDeliver(at: 140, stableFor: 70, isEditor: false, same: true, related: false))
        XCTAssertFalse(mayDeliver(at: 290, stableFor: 10, isEditor: false, same: false, related: true))
        XCTAssertFalse(mayDeliver(at: 310, stableFor: 0, isEditor: true, same: false, related: true))
        XCTAssertTrue(mayDeliver(at: 350, stableFor: 40, isEditor: true, same: false, related: true))
        // 一直只暴露原容器的情况仍能执行粘贴。不同窗口、无关联网页、受保护控件始终拒绝。
        XCTAssertTrue(mayDeliver(at: 350, stableFor: 280, isEditor: false, same: true, related: false))
        XCTAssertFalse(mayDeliver(at: 600, stableFor: 400, isEditor: false, same: false, related: false))
        XCTAssertFalse(
            mayDeliver(at: 600, stableFor: 400, isEditor: true, same: false, related: true, sameWindow: false))
        XCTAssertFalse(mayDeliver(at: 600, stableFor: 400, isEditor: true, same: true, related: true, blocked: true))
    }

    @MainActor
    func testHistoryThroughAppKitPasteAndRestoreWithoutRecapture() async throws {
        let board = NSPasteboard.withUniqueName()
        let name = "Clip3.paste-tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
        }
        let state = AppState(defaults: defaults, pasteboard: board, storageDirectory: nil)
        state.setRecording(true)
        let text = "第一行\n\t第二行 👩🏽‍💻\n"
        board.clearContents()
        board.setString(text, forType: .string)
        state.poll()
        let targetID = try XCTUnwrap(state.history.entries.first?.id)
        board.clearContents()
        board.setString("原剪贴板", forType: .string)
        state.poll()
        let expectedIDs = state.history.entries.map(\.id)

        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        editor.isEditable = true
        editor.isRichText = false
        editor.string = "左A右"
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        var sent = 0
        let input = TextInsertion(
            stillFocused: { true },
            replaceSelection: { _ in
                XCTFail("网页应直接走系统粘贴，不先执行一次选区替换")
                return false
            },
            typeCharacters: { _ in
                XCTFail("多行内容不能逐字符键入")
                return false
            },
            paste: { value in
                try await state.pasteTemporarily(value, stillFocused: { true }) {
                    sent += 1
                    state.poll()  // 模拟后台轮询正好撞上临时写入。
                    return editor.readSelection(from: board, type: .string)
                }
            }, prefersPaste: true)
        try await HistoryAction.insertText.perform(id: targetID, in: state, insert: input.insert)
        await state.waitForClipboardRestoration()
        state.poll()
        XCTAssertEqual(editor.string, "左" + text + "右")
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(board.string(forType: .string), "原剪贴板")
        XCTAssertEqual(state.history.entries.map(\.id), expectedIDs)
        XCTAssertTrue(state.notice.isEmpty)
    }

    @MainActor
    func testNativeEditorChoosesOnlyOneOperationPerRecord() async throws {
        var actions: [String] = []
        let input = TextInsertion(
            stillFocused: { true }, replaceSelection: nil,
            typeCharacters: { _ in
                actions.append("type")
                return true
            },
            paste: { _ in actions.append("paste") })
        try await input.insert("中文")
        try await input.insert("一行\n")
        try await input.insert("a\tb")
        try await input.insert(String(repeating: "字", count: 4097))
        XCTAssertEqual(actions, ["type", "paste", "paste", "paste"])
        let native = TextInsertion(
            stillFocused: { true },
            replaceSelection: { _ in
                actions.append("direct")
                return true
            }, typeCharacters: nil, paste: { _ in XCTFail("原生选区直接写入时不能暂存剪贴板") })
        try await native.insert("a\nb")
        XCTAssertEqual(actions.last, "direct")
    }

    @MainActor
    func testNoRetryWhenDestinationMayHaveReceivedPaste() async throws {
        var commands = 0
        let input = TextInsertion(
            stillFocused: { true },
            replaceSelection: { _ in
                XCTFail("不确定的粘贴不能再尝试选区写入")
                return false
            }, typeCharacters: nil,
            paste: { _ in
                commands += 1
                throw TextInsertion.Failure.uncertain
            }, prefersPaste: true)
        do {
            try await input.insert("once")
            XCTFail("应上报未确认")
        } catch TextInsertion.Failure.uncertain {}
        XCTAssertEqual(commands, 1)
    }
}
