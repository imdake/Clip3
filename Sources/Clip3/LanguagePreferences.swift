import SwiftUI

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 只保存应用语言偏好，不改全局系统语言。切换时重建窗口根视图，
/// 让静态菜单标题和视图中的即时文案同时刷新；历史、查询、任务都仍保存在 AppState。
@MainActor
final class LanguagePreferences: ObservableObject {
    static let shared = LanguagePreferences()
    @Published private(set) var preference: AppLanguage
    private init() {
        preference = UserDefaults.standard.string(forKey: "appLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .system
    }
    func set(_ value: AppLanguage) {
        guard preference != value else { return }
        UserDefaults.standard.set(value.rawValue, forKey: "appLanguage")
        preference = value
        NotificationCenter.default.post(name: .clip3LanguageChanged, object: nil)
    }
}

extension Notification.Name {
    static let clip3LanguageChanged = Notification.Name(Clip3Identity.bundleIdentifier + ".languageChanged")
}

struct LocalizedRoot<Content: View>: View {
    @ObservedObject private var language = LanguagePreferences.shared
    let content: () -> Content
    init(@ViewBuilder content: @escaping () -> Content) { self.content = content }
    var body: some View {
        content()
            .environment(\.locale, Locale(identifier: AppLanguage.current.rawValue))
            .id(language.preference)
    }
}
