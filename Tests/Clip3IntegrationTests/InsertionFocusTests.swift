import XCTest

@testable import Clip3

/// 模拟面板归还焦点后，目标应用分几轮才暴露真正输入控件的过程。
/// 探测结果由闭包提供，写入也只记录在内存中。测试无需辅助功能授权，
/// 不激活其他应用，不触碰系统剪贴板，也不会向正在编辑的文稿发送按键。
final class InsertionFocusTests: XCTestCase {
    /// 模拟连续从同一 Sublime 窗口唤起面板。前台通知比热键早或晚一个主循环，
    /// 都能使用当次的有效来源。切到另一个进程、从 Clip3 自身唤起时不回填旧目标。
    @MainActor
    func testRepeatedPresentationsKeepOnlyTheirOwnSource() {
        let own: pid_t = 10
        let editor: pid_t = 20
        let other: pid_t = 30
        for _ in 0..<10 {
            XCTAssertEqual(PanelController.sourcePID(event: editor, current: editor, own: own), editor)
            XCTAssertEqual(PanelController.sourcePID(event: editor, current: nil, own: own), editor)
            XCTAssertEqual(PanelController.sourcePID(event: nil, current: editor, own: own), editor)
            XCTAssertEqual(PanelController.sourcePID(event: editor, current: own, own: own), editor)
            XCTAssertNil(PanelController.sourcePID(event: editor, current: other, own: own))
            XCTAssertNil(PanelController.sourcePID(event: own, current: own, own: own))
            XCTAssertNil(PanelController.sourcePID(event: nil, current: nil, own: own))
        }
    }

    @MainActor
    func testTemporaryWebContainerEventuallyExposesEditorAndWritesOnce() async throws {
        var probes = 0
        var replacements: [String] = []
        let input = try await TextInsertion.waitForReadyInput(retryInterval: .milliseconds(1)) {
            probes += 1
            // 网页刚恢复时可能先报告页面或外层容器。容器连续出现两次，
            // 可以区分真正的短时等待与只额外探测一次的实现。
            guard probes >= 3 else { throw TextInsertion.Failure.unsupported }
            return TextInsertion(
                stillFocused: { true },
                replaceSelection: {
                    replacements.append($0)
                    return true
                },
                typeCharacters: { _ in
                    XCTFail("可直接写入选区时不能再模拟按键")
                    return false
                })
        }

        XCTAssertEqual(probes, 3)
        XCTAssertTrue(replacements.isEmpty, "等待目标就绪的整个过程只能读取状态")
        // 多行原文必须作为一次选区替换提交，不能把换行或缩进改成键盘操作。
        let text = "第一行\n\t第二行 👩🏽‍💻"
        try await input.insert(text)
        XCTAssertEqual(replacements, [text])
    }

    @MainActor
    func testMissingFocusThenTemporaryContainerRecoversBeforeTyping() async throws {
        var probes = 0
        var typed: [String] = []
        let input = try await TextInsertion.waitForReadyInput(retryInterval: .milliseconds(1)) {
            probes += 1
            // 前台进程已恢复，焦点对象尚未出现。下一轮有了对象但仍是容器，
            // 最后才找到支持普通字符输入的编辑器。两种过渡状态都应允许恢复。
            if probes == 1 { throw TextInsertion.Failure.focus }
            if probes == 2 { throw TextInsertion.Failure.unsupported }
            return TextInsertion(
                stillFocused: { true }, replaceSelection: nil,
                typeCharacters: {
                    typed.append(String(decoding: $0, as: UTF16.self))
                    return true
                })
        }

        XCTAssertEqual(probes, 3)
        XCTAssertTrue(typed.isEmpty)
        try await input.insert("Clip3")
        XCTAssertEqual(typed, ["Clip3"])
    }

    @MainActor
    func testTimeoutPreservesLastProbeFailure() async throws {
        // 两种顺序分别覆盖“最后只剩容器”和“最后完全失焦”。
        // 等待次数随调度而变化，只对比最后实际观察到的原因，不要求固定的轮询次数。
        for first in [TextInsertion.Failure.focus, .unsupported] {
            var probes = 0
            var last = first
            do {
                _ = try await TextInsertion.waitForReadyInput(
                    timeout: .milliseconds(50), retryInterval: .milliseconds(1)
                ) {
                    probes += 1
                    if probes > 1 { last = first == .focus ? .unsupported : .focus }
                    throw last
                }
                XCTFail("未找到输入控件时不能返回可写目标")
            } catch let error as TextInsertion.Failure {
                XCTAssertGreaterThan(probes, 1)
                XCTAssertEqual(error, last)
            }
        }
    }

    @MainActor
    func testPermissionAndUncertainFailuresAreNeverRetried() async throws {
        // 权限不足不会因等待焦点而恢复。写入结果不确定时，目标可能已收到文字，
        // 继续探测并重新插入有重复写入的风险。这两类错误都必须原样立即返回。
        for reason in [TextInsertion.Failure.permission, .uncertain] {
            var probes = 0
            do {
                _ = try await TextInsertion.waitForReadyInput(retryInterval: .milliseconds(1)) {
                    probes += 1
                    throw reason
                }
                XCTFail("不可重试的错误必须交给调用方")
            } catch let error as TextInsertion.Failure {
                XCTAssertEqual(error, reason)
                XCTAssertEqual(probes, 1)
            }
        }
    }

    @MainActor
    func testCancellationDuringProbeStopsBeforeAnotherAttempt() async throws {
        var probes = 0
        // 在第一次探测内部取消独立任务，精确模拟用户切走或重新唤起面板。
        // 无需靠 sleep 猜测任务执行顺序，也不会取消运行当前 XCTest 的父任务。
        let operation = Task { @MainActor in
            _ = try await TextInsertion.waitForReadyInput(retryInterval: .milliseconds(1)) {
                probes += 1
                withUnsafeCurrentTask { $0?.cancel() }
                throw TextInsertion.Failure.unsupported
            }
        }
        do {
            try await operation.value
            XCTFail("已取消的插入不能继续寻找输入框")
        } catch is CancellationError {
            XCTAssertEqual(probes, 1)
        }
    }
}
