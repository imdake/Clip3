import AppKit
import ServiceManagement
import SwiftUI

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 在固定双栏窗口中切换设置页。原生 List 与分组表单负责选中态、滚动和明暗主题。
/// 切换页面时取消快捷键录制，并将本地化后的页名同步到 AppKit 标题栏。
struct SettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject private var language = LanguagePreferences.shared
    let beginRecording: () -> Void
    let cancelRecording: () -> Void
    let restoreDefault: () -> Void
    let titleChanged: (String) -> Void
    @State private var page: Page? = .general
    @State private var capacityInput = "100"
    @State private var capacityError: String?
    @State private var confirmation: Confirmation?

    private enum Confirmation {
        case reduce(Int, Int)
        case clearUnpinned, clearAll
    }
    private enum Page: String, CaseIterable, Identifiable {
        case general = "通用"
        case history = "历史记录"
        case services = "AI 服务"
        case instructions = "AI 指令"
        case privacy = "隐私与权限"
        case about = "关于"
        var id: Self { self }
        var icon: String {
            switch self {
            case .general: return "gearshape"
            case .history: return "clock.arrow.circlepath"
            case .services: return "sparkles"
            case .instructions: return "text.bubble"
            case .privacy: return "hand.raised"
            case .about: return "info.circle"
            }
        }
        var color: Color {
            // 使用克制的固定色板，避免系统高亮色在深色侧栏中显得像荧光色。
            // 底板保持实色，白色符号仍清晰；不整体降低透明度，以免影响文字/符号对比度。
            switch self {
            case .general: return Color(red: 0.43, green: 0.45, blue: 0.48)
            case .history: return Color(red: 0.23, green: 0.47, blue: 0.65)
            case .services: return Color(red: 0.54, green: 0.36, blue: 0.62)
            case .instructions: return Color(red: 0.41, green: 0.40, blue: 0.62)
            case .privacy: return Color(red: 0.25, green: 0.49, blue: 0.57)
            case .about: return Color(red: 0.43, green: 0.45, blue: 0.48)
            }
        }
    }

    var body: some View {
        // 两列固定常显，不再使用带系统折叠行为的 NavigationSplitView。
        // 使用原生 List 和固定布局，彻底移除折叠按钮、菜单入口及中间宽度动画。
        HStack(spacing: 0) {
            List(Page.allCases, selection: $page) { page in
                // 原生 sidebar Label 会在选中项变化时采用不同的标签布局/强调样式。
                // 显式固定图标槽、间隔与文字字重，使每行的文字起点始终一致；
                // List 仍负责系统选中背景、键盘导航和辅助功能选中状态。
                HStack(spacing: 8) {
                    Image(systemName: page.icon)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 14, height: 14)
                        .frame(width: 22, height: 22)
                        .background(page.color, in: RoundedRectangle(cornerRadius: 5))
                    Text(L(page.rawValue))
                        .font(.system(size: 13, weight: .regular))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 24, alignment: .leading)
                .contentShape(Rectangle())
                .transaction { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
                .tag(page)
            }
            .listStyle(.sidebar)
            .environment(\.defaultMinListRowHeight, 32)
            .frame(width: 210)
            .background(.bar)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    switch page ?? .general {
                    case .general: generalForm
                    case .history: historyForm
                    case .services: AIServiceSettingsView(state: state, ai: state.ai)
                    case .instructions: AIInstructionSettingsView(ai: state.ai)
                    case .privacy: privacyForm
                    case .about: aboutForm
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 700, height: 560)
        .transaction { transaction in
            // 系统侧栏按钮可能附带隐式动画；在导航容器边界统一禁用，
            // 避免 Form 在动画的多个中间宽度下重复换行产生抖动。
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .onAppear {
            capacityInput = String(state.history.capacity)
            state.refreshLoginStatus()
            titleChanged(L((page ?? .general).rawValue))
        }
        .onChange(of: page) { _, _ in
            cancelRecording()
            titleChanged(L((page ?? .general).rawValue))
        }
        .onChange(of: state.history.capacity) { _, value in capacityInput = String(value) }
        .alert(
            confirmationTitle,
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })
        ) {
            Button(L("取消"), role: .cancel) {}
            switch confirmation {
            case .reduce(let value, _): Button(L("确认清理"), role: .destructive) { state.setCapacity(value) }
            case .clearUnpinned: Button(L("清空"), role: .destructive) { state.clearHistory() }
            case .clearAll: Button(L("删除全部"), role: .destructive) { state.clearHistory(includingPinned: true) }
            case nil: EmptyView()
            }
        } message: {
            Text(confirmationMessage)
        }
    }

    // MARK: - 各页设置

    private var generalForm: some View {
        Form {
            Section {
                Picker(L("语言"), selection: Binding(get: { language.preference }, set: { language.set($0) })) {
                    ForEach(AppLanguage.allCases) { option in Text(option.name).tag(option) }
                }
                Toggle(L("记录新复制的内容"), isOn: Binding(get: { state.recordingEnabled }, set: { state.setRecording($0) }))
                Picker(
                    L("单击历史项"), selection: Binding(get: { state.historyClickAction }, set: state.setHistoryClickAction)
                ) {
                    ForEach(HistoryClickAction.allCases, id: \.self) { action in
                        Text(action.title).tag(action)
                    }
                }
                .help(L("插入到原应用、仅复制到剪贴板或打开预览。回车与单击相同，⌘↩ 插入纯文本。"))
                .accessibilityIdentifier("historyClickAction")
                Toggle(L("登录时启动"), isOn: Binding(get: { state.launchAtLogin }, set: { state.setLaunchAtLogin($0) }))
                if state.loginRequiresApproval {
                    Button(L("在系统设置中允许登录启动")) { SMAppService.openSystemSettingsLoginItems() }
                }
                if let error = state.loginError { Text(error).font(.caption).foregroundStyle(.orange) }
            }.modifier(SettingsSectionLayout())
            Section(L("快捷键")) {
                LabeledContent(L("打开剪贴板历史")) {
                    HStack {
                        Button(
                            state.isRecordingShortcut ? L("按下组合键…") : state.shortcut.display,
                            action: state.isRecordingShortcut ? cancelRecording : beginRecording
                        )
                        .accessibilityIdentifier("shortcutRecorder")
                        if state.isRecordingShortcut {
                            Button(L("取消"), action: cancelRecording)
                        } else {
                            Button(L("恢复默认"), action: restoreDefault).disabled(
                                state.shortcut == .default && state.shortcutError == nil)
                        }
                    }
                }
                if state.isRecordingShortcut {
                    Text(L("至少包含 ⌘、⌃ 或 ⌥。按 Esc 取消。录入期间暂停唤起。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = state.shortcutError { Text(error).font(.caption).foregroundStyle(.orange) }
                if state.secureInputEnabled {
                    Text(L("系统安全输入已开启，可能影响 %@。请先结束其他应用的密码输入；若持续不恢复，请退出占用应用。", state.shortcut.display))
                        .font(.caption).foregroundStyle(.orange)
                }
            }.modifier(SettingsSectionLayout())
        }.modifier(SettingsFormLayout())
    }

    private var historyForm: some View {
        Form {
            Section {
                LabeledContent(L("普通历史上限")) {
                    HStack {
                        TextField(L("条数"), text: $capacityInput).labelsHidden().textFieldStyle(.roundedBorder)
                            .frame(width: 85).multilineTextAlignment(.trailing).onSubmit(applyCapacity)
                        Text(L("条")).foregroundStyle(.secondary)
                        Button(L("保存"), action: applyCapacity).disabled(
                            Int(capacityInput) == state.history.capacity || state.isLoading)
                    }
                }
                if let capacityError { Text(capacityError).font(.caption).foregroundStyle(.orange) }
                LabeledContent(
                    L("当前记录"),
                    value: L(
                        "普通 %@ 条 · 固定 %@ 条", String(describing: state.history.ordinaryCount),
                        String(describing: state.history.pinnedCount)))
                LabeledContent(
                    L("原始内容总量"),
                    value: ByteCountFormatter.string(fromByteCount: state.history.totalBytes, countStyle: .file))
            } header: {
                Text(L("容量"))
            } footer: {
                Text(L("可设置 10～10,000 条，超出后删除最旧未固定项。固定项不占条数额度。原始内容预算 1 GiB，历史退出后仍保留。"))
            }.modifier(SettingsSectionLayout())
            Section {
                Button(L("清空未固定记录…")) { confirmation = .clearUnpinned }
                    .disabled(state.history.ordinaryCount == 0 || state.isLoading)
            }.modifier(SettingsSectionLayout())
        }.modifier(SettingsFormLayout())
    }

    private var privacyForm: some View {
        Form {
            Section {
                LabeledContent(L("剪贴板访问"), value: state.canReadClipboard ? L("已允许") : L("需要授权"))
                if !state.canReadClipboard { Button(L("请求剪贴板访问")) { state.requestClipboardAccess() } }
                LabeledContent(L("自动插入"), value: state.pasteAccess.canInsert ? L("已允许") : L("需要辅助功能权限"))
                if state.pasteAccess.canInsert && !state.pasteAccess.canTypeCharacters {
                    Text(state.pasteAccess.explanation).font(.caption).foregroundStyle(.secondary)
                }
                if !state.pasteAccess.canInsert {
                    LabeledContent(L("辅助功能信任"), value: state.pasteAccess.accessibility ? L("已允许") : L("未生效"))
                    LabeledContent(L("发送按键许可"), value: state.pasteAccess.postEvent ? L("已允许") : L("未生效"))
                    Text(state.pasteAccess.explanation).font(.caption).foregroundStyle(.orange)
                    LabeledContent(L("当前应用路径")) {
                        Text(Bundle.main.bundleURL.path).font(.caption).textSelection(.enabled)
                    }
                    Button(L("授权自动插入")) { state.requestPasteAccess() }
                }
                Button(L("打开辅助功能设置")) {
                    if let url = URL(
                        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                    {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button(L("刷新权限状态")) { state.refreshPermissions() }
            } header: {
                Text(L("系统权限"))
            } footer: {
                Text(state.clipboardAccess + L("。部分应用需临时使用剪贴板粘贴，其他应用可能读到文字。随后尝试恢复原内容，期间新复制的内容优先保留。"))
                Text(L("自动插入需要系统辅助功能权限。若系统开关已开启但仍显示未授权，请在系统设置中移除旧的 Clip3 条目，重新添加当前应用并重启 Clip3。"))
            }.modifier(SettingsSectionLayout())
            Section {
                if let error = state.storageError {
                    Text(error).foregroundStyle(.orange)
                    Button(L("重试载入或保存")) { state.retryStorage() }
                } else {
                    LabeledContent(L("保存状态"), value: state.isSaving ? L("正在保存") : L("已保存在本机"))
                }
                Button(L("删除全部历史与图片…"), role: .destructive) { confirmation = .clearAll }
                    .disabled(state.history.entries.isEmpty || state.isLoading)
            } header: {
                Text(L("本地数据"))
            } footer: {
                Text(L("删除包含固定项，不修改当前剪贴板或 AI 配置。AI 仅向所选服务发送本次操作需要的内容；API Key 保存在 Keychain。"))
            }.modifier(SettingsSectionLayout())
        }.modifier(SettingsFormLayout())
    }

    private var aboutForm: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    ApplicationIcon()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: Clip3Brand.name).font(.title2.weight(.semibold))
                        let version =
                            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.4"
                        Text("\(L("版本")) \(version)").foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Bundle ID", value: Clip3Identity.bundleIdentifier)
            }.modifier(SettingsSectionLayout())
            Section {
                Text(L("本地剪贴板历史与可自定义的 AI 工具。用户自带服务，调用费用由对应服务商收取。"))
                    .foregroundStyle(.secondary)
            }.modifier(SettingsSectionLayout())
            Section {
                LabeledContent(L("代码许可证"), value: "MIT")
                LabeledContent(L("应用与菜单栏图标"), value: "© 2026 likexin")
            }.modifier(SettingsSectionLayout())
        }.modifier(SettingsFormLayout())
    }

    // MARK: - 容量校验与删除确认

    /// 只有新上限小于当前普通记录数时才需要确认清理。固定项不占条数，
    /// 取消确认后保留原上限，避免在用户编辑数字的过程中提前删除历史。
    private func applyCapacity() {
        guard let value = Int(capacityInput), (10...10_000).contains(value) else {
            capacityError = L("请输入 10～10,000 之间的整数。")
            return
        }
        capacityError = nil
        let count = max(0, state.history.ordinaryCount - value)
        if count > 0 { confirmation = .reduce(value, count) } else { state.setCapacity(value) }
    }
    private var confirmationTitle: String {
        switch confirmation {
        case .reduce: return L("调低历史上限？")
        case .clearUnpinned: return L("清空未固定记录？")
        case .clearAll: return L("删除全部历史？")
        case nil: return L("确认操作")
        }
    }
    private var confirmationMessage: String {
        switch confirmation {
        case .reduce(let value, let count):
            return L("上限将设为 %@ 条，并删除最旧的 %@ 条普通记录。固定项保留。", String(describing: value), String(describing: count))
        case .clearUnpinned: return L("将清理所有未固定记录和关联图片，固定项保留。此操作不可撤销。")
        case .clearAll: return L("将删除所有普通记录、固定项和关联图片。此操作不可撤销。")
        case nil: return ""
        }
    }
}

// MARK: - 共享表单布局

/// 统一详情区的几何尺寸，仍由原生 grouped Form 绘制分组、分隔线和控件。
/// 保留表单自带的横向边距，说明放入 section footer，避免各页叠加 padding 导致对齐漂移。
struct SettingsFormLayout: ViewModifier {
    func body(content: Content) -> some View {
        content
            .formStyle(.grouped)
            .font(.system(size: 13))
            .controlSize(.regular)
            .environment(\.defaultMinListRowHeight, 36)
            // grouped Form 自带约 20pt 的外边距；这里设置 0 避免再叠成 40pt。
            .contentMargins(.horizontal, 0, for: .scrollContent)
            .contentMargins(.top, 0, for: .scrollContent)
            .contentMargins(.bottom, 0, for: .scrollContent)
    }
}

/// 对所有设置页及编辑 sheet 的 Section 使用相同的行内边距。
/// 仅设置行 inset，避免把 padding 叠在整个分组背景上。文字说明应使用 footer，
/// 避免说明文字被当成完整设置行并额外产生分隔线。
struct SettingsSectionLayout: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
    }
}

// MARK: - 应用图标与首次启动

/// 欢迎页和关于页使用同一份应用图标。相邻文字已包含名称，旁白无需重复朗读图像。
private struct ApplicationIcon: View {
    // 同一路径原地更新时，系统的应用图标缓存可能仍指向旧版本。
    // 两个页面直接沿用导出 AppIcon 的矢量绘图函数，SwiftPM 与 Xcode 显示一致。
    private static let icon = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
        Clip3Brand.drawApplicationIcon(in: rect)
        return true
    }

    var body: some View {
        Image(nsImage: Self.icon)
            .resizable()
            .scaledToFit()
            .frame(width: 60, height: 60)
            .accessibilityHidden(true)
    }
}

/// 引导不主动读取剪贴板，也不弹辅助功能授权。用户先决定是否开始记录，
/// 自动插入的系统授权留在设置中按需申请。
struct WelcomeView: View {
    let complete: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ApplicationIcon()
            VStack(alignment: .leading, spacing: 8) {
                Text(L("你好，Clip3。"))
                    .font(.system(size: 29, weight: .semibold, design: .rounded))
                Text(L("复制过的文字，不必再找一次。"))
                    .font(.title3).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 16) {
                Label(L("开启后，记录接下来复制的文字、图片和富文本"), systemImage: "clipboard")
                Label(L("按 ⌥V 唤起，也能在设置中修改快捷键"), systemImage: "keyboard")
                Label(L("默认保留 100 条，可设置；退出和重启后仍保留"), systemImage: "internaldrive")
                Label(L("AI 默认关闭，自行配置并启用后才会调用"), systemImage: "sparkles")
            }
            .font(.system(size: 13))
            Text(L("历史保存在本机。OCR 默认在本机处理，使用视觉大模型时才会发送图片。文字 AI 仅在主动操作时发送内容。可随时暂停记录，自动插入需要另行授权。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("暂不开启")) { complete(false) }
                Spacer()
                Button(L("开启记录")) { complete(true) }.buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .padding(32)
        .frame(width: 470)
    }
}
