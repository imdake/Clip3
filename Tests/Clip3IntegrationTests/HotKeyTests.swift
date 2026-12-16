import Clip3Core
import XCTest

@testable import Clip3

final class HotKeyTests: XCTestCase {
    /// 使用不常见的四修饰键组合，验证真实 Carbon 注册冲突和释放行为。
    /// 不发送键盘事件、不读写剪贴板；测试结束立即释放占用的组合。
    @MainActor
    func testExclusiveConflictPreservesPreviousShortcutAndShutdownReleasesIt() {
        let first = HotKeyManager()
        let second = HotKeyManager()
        defer {
            first.shutdown()
            second.shutdown()
        }
        let a = GlobalShortcut(keyCode: 80, modifiers: [.command, .control, .option, .shift], keyLabel: "F19")
        let b = GlobalShortcut(keyCode: 79, modifiers: [.command, .control, .option, .shift], keyLabel: "F18")
        XCTAssertNil(first.register(a))
        XCTAssertNil(second.register(b))
        XCTAssertNotNil(second.register(a), "重复独占注册必须明确失败")
        XCTAssertNil(second.register(b), "候选冲突时应保留此前已注册的组合")
        first.shutdown()
        XCTAssertNil(second.register(a), "原持有者退出后，组合应可重新注册")
        second.shutdown()
        XCTAssertNil(first.register(a), "shutdown 后应可重新安装 handler 并注册")
    }
}
