import Foundation

/// macOS 的辅助功能信任与发送事件许可分开检测，不能用一个泛化提示掩盖差异。
/// 不读取或修改 TCC 数据库；这里只描述系统公开 API 返回的两个布尔值。
public struct PasteAccessStatus: Equatable, Sendable {
    public let accessibility: Bool
    public let postEvent: Bool
    public init(accessibility: Bool, postEvent: Bool) {
        self.accessibility = accessibility
        self.postEvent = postEvent
    }

    /// 是否具备通过辅助功能替换选区的权限。目标控件仍需可写且保持焦点。
    public var canInsert: Bool { accessibility }
    /// 模拟字符输入或发送 ⌘V 还需按键许可，剪贴板读取权限由应用另行检查。
    public var canTypeCharacters: Bool { accessibility && postEvent }
    public var explanation: String {
        switch (accessibility, postEvent) {
        case (true, true): return L("已允许")
        case (true, false): return L("可直接插入文字。部分输入框还需要发送按键许可。")
        case (false, true): return L("发送按键已允许，但辅助功能信任未生效。请重新添加当前应用并重启。")
        case (false, false): return L("当前版本未获得系统插入权限。若系统开关已开启，请移除旧条目并重新添加当前应用。")
        }
    }
}
