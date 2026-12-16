import Foundation

/// 应用内需要持久化或跨进程识别的名称统一从同一标识派生。
/// 显示名称可以本地化，不能用它来查找历史目录或钥匙串，否则切换语言会切换数据。
public enum Clip3Identity {
    private static let defaultIdentifier = "cn.likexin.clip3"

    #if SWIFT_PACKAGE
    /// SwiftPM 测试中 Bundle.main 指向测试宿主。使用与 Xcode 一致的产品标识，
    /// 测试实际读写时另行注入临时目录和独立的偏好域。
    public static let bundleIdentifier = defaultIdentifier
    #else
    /// 使用应用包中实际的标识，使关于页、存储目录和日志子系统保持一致。
    public static let bundleIdentifier = Bundle.main.bundleIdentifier ?? defaultIdentifier
    #endif
}
