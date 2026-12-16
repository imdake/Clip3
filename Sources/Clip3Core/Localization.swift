import Foundation

/// 三语界面统一入口。只翻译应用自己声明的文案，不处理剪贴板、OCR 结果或用户指令。
/// UserDefaults 的读取可跨线程使用；偏好写入与界面重建由主线程 LanguagePreferences 管理。
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case simplified = "zh-Hans"
    case traditional = "zh-Hant"
    case english = "en"
    public var id: Self { self }
    public var name: String {
        switch self {
        case .system: return L("跟随系统")
        case .simplified: return "简体中文"
        case .traditional: return "繁體中文"
        case .english: return "English"
        }
    }

    /// 优先采用明确选定的语言。跟随系统时按偏好顺序选择受支持的语言，均不匹配则使用英文。
    public static func resolve(_ preference: String?, preferredLanguages: [String] = Locale.preferredLanguages) -> Self
    {
        if let value = preference.flatMap(Self.init(rawValue:)), value != .system { return value }
        for language in preferredLanguages {
            let code = language.lowercased()
            if code.hasPrefix("zh") {
                return code.contains("hant") || code.contains("tw") || code.contains("hk") || code.contains("mo")
                    ? .traditional : .simplified
            }
            if code.hasPrefix("en") { return .english }
        }
        return .english
    }
    public static var current: Self { resolve(UserDefaults.standard.string(forKey: "appLanguage")) }
}

// 保留已有的本地化入口名称，避免破坏调用方及翻译键检查。
// swift-format-ignore: AlwaysUseLowerCamelCase
/// 按当前界面语言翻译固定文案。动态数据单独传入，避免为每个条数或快捷键生成新的翻译键。
public func L(_ key: String, _ arguments: String...) -> String {
    Localizer.string(key, language: AppLanguage.current, arguments: arguments)
}

/// 以简体中文原文为键的静态文案表。英文表同时提供繁体转换和翻译覆盖测试所需的键集。
public enum Localizer {
    public static var supportedKeys: [String] { Array(english.keys) }

    /// 在已解析的语言中查找模板，按顺序替换 `%@`。若参数数量不符，原样返回模板。
    public static func string(_ key: String, language: AppLanguage, arguments: [String] = []) -> String {
        let template: String
        switch language {
        case .english: template = english[key] ?? key
        case .traditional:
            template = traditional[key] ?? key
        default: template = key
        }
        // 只替换明确的 %@ 占位符，不让模板中的其他百分号被 printf 当作格式说明。
        var parts = template.components(separatedBy: "%@")
        guard parts.count == arguments.count + 1 else { return template }
        var output = parts.removeFirst()
        for (argument, suffix) in zip(arguments, parts) { output += argument + suffix }
        return output
    }

    // MARK: - 繁体地区用语

    private static let traditionalOverrides: [String: String] = [
        "设置": "設定", "设置…": "設定…", "打开设置": "開啟設定", "Clip3 设置": "Clip3 設定",
        "搜索历史内容": "搜尋剪貼簿記錄", "搜索": "搜尋", "剪贴板访问": "剪貼簿存取",
        "历史记录": "歷史記錄", "图片": "圖片", "文本": "文字", "富文本": "格式化文字",
        "AI 服务": "AI 服務", "隐私与权限": "隱私權與權限", "登录时启动": "登入時啟動",
        "恢复默认": "回復預設", "删除": "刪除", "复制": "複製", "粘贴": "貼上",
        "无法安全暂存剪贴板，请手动选择复制": "無法安全暫存剪貼簿，請手動選擇複製",
        "插入到原应用、仅复制到剪贴板或打开预览。回车与单击相同，⌘↩ 插入纯文本。": "插入原本的 App、只複製到剪貼簿或開啟預覽。按 Return 與點按相同，⌘↩ 插入純文字。",
        "。部分应用需临时使用剪贴板粘贴，其他应用可能读到文字。随后尝试恢复原内容，期间新复制的内容优先保留。":
            "。部分 App 需暫時使用剪貼簿貼上，其他 App 可能讀到文字。隨後嘗試還原原內容，期間新複製的內容優先保留。",
        "文件": "檔案", "单击历史项": "點按歷史記錄", "预览": "預覽",
        "历史保存在本机。OCR 默认在本机处理，使用视觉大模型时才会发送图片。文字 AI 仅在主动操作时发送内容。可随时暂停记录，自动插入需要另行授权。":
            "記錄儲存在此 Mac。OCR 預設在本機處理，只有使用視覺大模型時才會傳送圖片。文字 AI 僅在你主動操作時傳送內容。你可隨時暫停記錄，自動插入需要另行授權。",
        "请求地址已更改，请重新输入 API Key。若新服务无需密钥，请单独添加该服务。": "要求網址已變更，請重新輸入 API Key。若新服務不需要金鑰，請另外加入該服務。",
    ]
    // 固定文案只转换一次，避免每次 SwiftUI 重绘都调用 ICU 转换。
    // 地区用语优先采用上面的显式翻译；用户输入和模型输出从不进入此表。
    private static let traditional: [String: String] = english.keys.reduce(into: [:]) { result, key in
        result[key] =
            traditionalOverrides[key] ?? key.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? key
    }

    // MARK: - 英文与完整键集

    private static let english: [String: String] = [
        "辅助功能信任": "Accessibility trust",
        "发送按键许可": "Permission to post keystrokes",
        "未生效": "Not effective",
        "当前应用路径": "Current app path",
        "未插入：当前版本的系统授权未生效": "Not inserted: system permission is not effective for this build.",
        "可直接插入文字。部分输入框还需要发送按键许可。":
            "Direct insertion is available. Some fields also require permission to post keystrokes.",
        "发送按键已允许，但辅助功能信任未生效。请重新添加当前应用并重启。":
            "Keystrokes are allowed, but Accessibility trust is not effective. Add the current app again and restart.",
        "当前版本未获得系统插入权限。若系统开关已开启，请移除旧条目并重新添加当前应用。":
            "This build does not have system insertion permission. If the system switch is on, remove the old entry and add the current app again.",

        "识别服务已更改，请重新确认发送目的地。": "The recognition service changed. Confirm the destination again.",
        "本地识别（Apple Vision）": "On-device recognition (Apple Vision)",
        "视觉大模型": "Vision model",
        "视觉模型服务": "Vision model service",
        "识别方式": "Recognition method",
        "使用 Apple Vision 在本机识别，无需 API Key，不上传图片。长截图分块处理，原图保留。":
            "Recognize on this Mac with Apple Vision. No API key or image uploads. Long images are processed in sections; originals are preserved.",
        "切换识别方式会关闭自动识别；已有结果保留，不自动重新识别。":
            "Changing the recognition method turns off automatic recognition. Existing results are preserved and are not processed again automatically.",
        "仅在本机自动识别之后新复制的图片，保存文字用于搜索；不会上传图片，也不会处理已有历史。是否启用？":
            "Automatically recognize newly copied images on this Mac and save the text for search. Images are not uploaded and existing history is not processed. Enable?",
        "将在本机识别 %@ 张已有图片，不上传图片。可随时取消。":
            "Recognize %@ existing images on this Mac without uploading them. You can cancel at any time.",
        "图片无法解码，无法进行本地识别。": "This image could not be decoded for on-device recognition.",
        "本地识别未完成，请重试或更换图片。": "On-device recognition did not finish. Retry or use another image.",
        "使用本地识别": "Recognize on this Mac",
        "使用视觉模型识别…": "Recognize with a vision model…",
        "按原分辨率使用视觉模型识别…": "Recognize at original resolution with a vision model…",
        "本地识别": "On-device recognition",
        "视觉模型识别": "Vision model recognition",
        "使用视觉模型识别？": "Recognize with a vision model?",
        "发送并识别": "Send and recognize",
        "这张图片将发送到 %@，可能产生调用费用。本地识别结果会在成功后更新。":
            "This image will be sent to %@ and may incur fees. Existing recognition text will be updated after a successful result.",

        "缩小": "Zoom Out",
        "放大": "Zoom In",
        "适应窗口": "Fit to Window",
        "双指捏合缩放，双指滚动查看图片。": "Pinch to zoom. Scroll with two fingers to explore the image.",
        "文件": "File",
        "单击历史项": "Click a history item",
        "预览": "Preview",
        "插入到原应用、仅复制到剪贴板或打开预览。回车与单击相同，⌘↩ 插入纯文本。":
            "Insert into the original app, copy to the clipboard, or preview. Return performs the same action as a click. Press ⌘↩ to insert plain text.",
        "系统已禁止读取剪贴板，请在系统设置中允许 Clip3 访问。": "Clipboard access is denied. Allow Clip3 in System Settings.",
        "后台记录需要剪贴板访问许可。请点击授权，并在系统设置中允许持续访问。":
            "Background recording needs clipboard access. Request access, then allow ongoing access in System Settings.",
        "允许读取剪贴板": "Clipboard access allowed",
        "未知的剪贴板访问状态，请检查系统设置。": "Unknown clipboard permission. Check System Settings.",
        "当前系统允许程序读取剪贴板": "This system allows clipboard access",
        "固定项已占满本地容量，未保存新内容。请删除不再需要的固定项。":
            "Pinned items fill the storage budget. Remove unused pinned items to save new content.",
        "设置": "Settings",
        "关闭": "Close",
        "关闭历史": "Close history",
        "搜索历史内容": "Search clipboard history",
        "清除搜索": "Clear search",
        "内容类型": "Content type",
        "全部清除": "Clear All",
        "清除所有未固定记录，不受当前筛选影响": "Clear all unpinned items, regardless of the current filter",
        "需要允许剪贴板访问，才能在后台记录。": "Allow clipboard access to record in the background.",
        "重试": "Retry",
        "正在载入本地历史…": "Loading local history…",
        "还没有复制记录": "No clipboard history yet",
        "没有找到匹配内容": "No matching items",
        "去其他应用复制文字或图片，\n再按 %@ 回到这里。": "Copy text or an image in another app,\nthen press %@ to return.",
        "开启记录后，\n接下来复制的内容会保存在本机。": "Enable recording to save\nnewly copied content on this Mac.",
        "试试其他类型或更短的关键词。": "Try another type or a shorter search.",
        "开启记录": "Enable Recording",
        "清空未固定记录？": "Clear unpinned items?",
        "取消": "Cancel",
        "清空": "Clear",
        "固定项将保留，此操作不会改变当前系统剪贴板。": "Pinned items will remain. The current clipboard will not change.",
        "AI 操作": "AI Action",
        "好": "OK",
        "打开设置": "Open Settings",
        "富文本内容": "Rich text",
        "图片": "Image",
        "更多操作": "More actions",
        "取消固定": "Unpin",
        "固定": "Pin",
        "复制": "Copy",
        "复制纯文本": "Copy Plain Text",
        "插入纯文本": "Insert Plain Text",
        "复制识别文字": "Copy Recognized Text",
        "插入识别文字": "Insert Recognized Text",
        "识别文字": "Recognize Text",
        "重新识别": "Recognize Again",
        "按原分辨率识别": "Recognize at Original Resolution",
        "取消识别": "Cancel Recognition",
        "AI 处理": "AI Actions",
        "翻译为%@": "Translate to %@",
        "翻译": "Translate",
        "润色": "Rewrite",
        "纠正语法": "Correct Grammar",
        "简洁表达": "Make Concise",
        "正式语气": "Formal Tone",
        "总结要点": "Summarize Key Points",
        "总结": "Summarize",
        "查看完整内容": "View Full Content",
        "删除": "Delete",
        "图片预览": "Image Preview",
        "完整内容": "Full Content",
        "完成": "Done",
        "图片无法预览，原始内容可能已损坏或缺失。": "The image cannot be previewed. Its original content may be missing or damaged.",
        "未识别文字": "Text not recognized",
        "插入时由目标应用决定是否保留格式。在历史面板按 ⌘↩ 可插入纯文本。":
            "The destination app determines whether formatting is preserved. Press ⌘↩ in the history panel to insert plain text.",
        "确认清理": "Confirm Cleanup",
        "删除全部": "Delete All",
        "记录新复制的内容": "Record newly copied content",
        "登录时启动": "Launch at login",
        "在系统设置中允许登录启动": "Allow launch at login in System Settings",
        "快捷键": "Keyboard Shortcut",
        "打开剪贴板历史": "Open clipboard history",
        "按下组合键…": "Press a shortcut…",
        "恢复默认": "Restore Default",
        "至少包含 ⌘、⌃ 或 ⌥。按 Esc 取消。录入期间暂停唤起。":
            "Include ⌘, ⌃, or ⌥. Press Esc to cancel. The shortcut is suspended while recording.",
        "普通历史上限": "History limit",
        "条数": "Count",
        "条": "items",
        "保存": "Save",
        "当前记录": "Current history",
        "普通 %@ 条 · 固定 %@ 条": "%@ recent · %@ pinned",
        "原始内容总量": "Original content size",
        "容量": "Storage",
        "可设置 10～10,000 条，超出后删除最旧未固定项。固定项不占条数额度。原始内容预算 1 GiB，历史退出后仍保留。":
            "Choose 10–10,000 items. The oldest unpinned items are removed first. Pinned items do not count toward the limit. Original content budget: 1 GiB. History survives restarts.",
        "清空未固定记录…": "Clear Unpinned Items…",
        "剪贴板访问": "Clipboard access",
        "已允许": "Allowed",
        "需要授权": "Permission required",
        "请求剪贴板访问": "Request Clipboard Access",
        "自动插入": "Automatic insertion",
        "需要辅助功能权限": "Accessibility permission required",
        "授权自动插入": "Authorize Automatic Insertion",
        "打开辅助功能设置": "Open Accessibility Settings",
        "刷新权限状态": "Refresh Permissions",
        "系统权限": "System Permissions",
        "。部分应用需临时使用剪贴板粘贴，其他应用可能读到文字。随后尝试恢复原内容，期间新复制的内容优先保留。":
            ". Some apps require a temporary paste. Other apps may read the text. Clip3 then tries to restore the original clipboard unless you copied something new.",
        "重试载入或保存": "Retry Loading or Saving",
        "保存状态": "Save status",
        "正在保存": "Saving",
        "已保存在本机": "Saved on this Mac",
        "删除全部历史与图片…": "Delete All History and Images…",
        "本地数据": "Local Data",
        "删除包含固定项，不修改当前剪贴板或 AI 配置。AI 仅向所选服务发送本次操作需要的内容；API Key 保存在 Keychain。":
            "Deletion includes pinned items, but does not change the current clipboard or AI settings. AI sends only content needed for the selected action. API keys are stored in Keychain.",
        "应用": "Application",
        "代码许可证": "Code license",
        "应用与菜单栏图标": "App and menu bar icons",
        "版本": "Version",
        "本地剪贴板历史与可自定义的 AI 工具。用户自带服务，调用费用由对应服务商收取。":
            "Local clipboard history with customizable AI tools. Bring your own service; usage is billed by that provider.",
        "请输入 10～10,000 之间的整数。": "Enter an integer from 10 to 10,000.",
        "调低历史上限？": "Lower the history limit?",
        "删除全部历史？": "Delete all history?",
        "确认操作": "Confirm Action",
        "上限将设为 %@ 条，并删除最旧的 %@ 条普通记录。固定项保留。":
            "Set the limit to %@ and remove the %@ oldest unpinned items. Pinned items will remain.",
        "将清理所有未固定记录和关联图片，固定项保留。此操作不可撤销。":
            "Remove all unpinned items and associated images. Pinned items will remain. This cannot be undone.",
        "将删除所有普通记录、固定项和关联图片。此操作不可撤销。":
            "Remove all history, including pinned items and associated images. This cannot be undone.",
        "你好，Clip3。": "Hello, Clip3.",
        "复制过的文字，不必再找一次。": "Copied once. Always within reach.",
        "开启后，记录接下来复制的文字、图片和富文本": "Record newly copied text, images, and rich text",
        "按 ⌥V 唤起，也能在设置中修改快捷键": "Press ⌥V to open history; customize it in Settings",
        "默认保留 100 条，可设置；退出和重启后仍保留": "Keep 100 items by default, adjustable and retained after restarts",
        "AI 默认关闭，自行配置并启用后才会调用": "AI stays off until you configure and enable it",
        "历史保存在本机。OCR 默认在本机处理，使用视觉大模型时才会发送图片。文字 AI 仅在主动操作时发送内容。可随时暂停记录，自动插入需要另行授权。":
            "History stays on this Mac. OCR runs locally by default. Only vision models send images to a service. Text AI sends content only on request. You can pause recording at any time. Automatic insertion requires separate permission.",
        "暂不开启": "Not Now",
        "打开历史": "Open History",
        "设置…": "Settings…",
        "退出 Clip3": "Quit Clip3",
        "编辑": "Edit",
        "撤销": "Undo",
        "剪切": "Cut",
        "粘贴": "Paste",
        "全选": "Select All",
        "暂停记录": "Pause Recording",
        "历史保存在本机": "History is saved on this Mac",
        "Clip3 · %@ · %@": "Clip3 · %@ · %@",
        "打开历史    %@": "Open History    %@",
        "恢复记录": "Resume Recording",
        "历史保存异常，请查看设置": "History could not be saved. Check Settings.",
        "Clip3 设置": "Clip3 Settings",
        "欢迎使用 Clip3": "Welcome to Clip3",
        "还有历史未能保存": "Some history could not be saved",
        "\n返回后可在设置中重试；仍然退出可能丢失未保存的修改。": "\nReturn to Settings to retry. Quitting now may lose unsaved changes.",
        "返回重试": "Return and Retry",
        "仍然退出": "Quit Anyway",
        "无法访问 macOS Keychain（%@），请检查授权或重试。": "Cannot access macOS Keychain (%@). Check permission or try again.",
        "无法安装全局快捷键监听，请重新启动 Clip3。": "Cannot install the global shortcut handler. Restart Clip3.",
        "这个快捷键无法注册，可能已被占用（错误 %@）。原快捷键保持不变。":
            "This shortcut could not be registered and may be in use (error %@). The previous shortcut is unchanged.",
        "默认服务": "Default Services",
        "文字处理": "Text processing",
        "图片识别": "Image recognition",
        "删除服务…": "Delete Service…",
        "添加服务…": "Add Service…",
        "服务配置": "Service Configuration",
        "支持 Chat Completions 兼容接口。测试仅发送内置示例，也可能产生费用。":
            "Supports Chat Completions compatible APIs. Tests send built-in samples and may incur charges.",
        "自动识别新复制的图片": "Automatically recognize new images",
        "发送至": "Send to",
        "视觉模型": "Vision model",
        "识别已有图片（%@ 张）…": "Recognize Existing Images (%@)…",
        "取消后台识别": "Cancel Background Recognition",
        "图片文字识别": "Image Text Recognition",
        "配置视觉模型并完成图片测试后，才能启用自动识别。": "Configure and test a vision model before enabling automatic recognition.",
        "只自动处理新图片，默认发送最长边 4096 像素的副本，原图保留。":
            "Only new images are processed automatically. A copy with a maximum dimension of 4096 pixels is sent; originals are preserved.",
        "记录已暂停，后台识别会等待恢复；仍可手动识别单张图片。":
            "Recording is paused. Background recognition waits for resume; manual recognition remains available.",
        "启用自动识别": "Enable Automatic Recognition",
        "开始识别": "Start Recognition",
        "AI 服务": "AI Services",
        "未选择": "Not selected",
        "测试中…": "Testing…",
        "测试图片识别": "Test Image Recognition",
        "测试文字生成": "Test Text Generation",
        "已通过": "Verified",
        "所选服务": "selected service",
        "新复制的图片将发送到 %@ 进行识别，并保存识别文字用于本地搜索。调用费用由服务商收取。是否启用？":
            "New images will be sent to %@ for recognition. Recognized text will be saved for local search. Your provider may charge for usage. Enable automatic recognition?",
        "将发送 %@ 张已有图片到 %@，可能产生费用。可随时取消尚未发送的任务。":
            "Send %@ existing images to %@? Charges may apply. You can cancel tasks that have not been sent.",
        "删除此服务及 Keychain 中对应的 API Key，并停止相关请求。历史与已有 OCR 文字保留。":
            "Delete this service and its API key from Keychain, and stop related requests. History and existing OCR text will remain.",
        "服务": "Service",
        "名称": "Name",
        "地址不变时可留空保留原 Key。更换地址时，请填写新服务的 Key。本地无鉴权服务可留空。密钥保存在 macOS 钥匙串中。":
            "Leave the key blank to keep it for the same endpoint. For a new endpoint, enter its own key. Local services without authentication may omit it. Keys are stored in macOS Keychain.",
        "请求地址已更改，请重新输入 API Key。若新服务无需密钥，请单独添加该服务。":
            "The endpoint changed. Enter the API key for this address. If the new service needs no key, add it separately.",
        "模型 ID": "Model IDs",
        "文字模型": "Text model",
        "填写服务提供的模型 ID，至少填写一种。文字模型与视觉模型可以相同。":
            "Enter model IDs supplied by your provider. Fill at least one model. Text and vision may use the same model.",
        "最终请求地址": "Final Request URL",
        "翻译目标语言": "Translation language",
        "内置操作": "Built-in Actions",
        "在历史项的 AI 菜单使用翻译、润色和总结。结果先预览，再选择复制、插入或保存。":
            "Use Translate, Rewrite, and Summarize from an item's AI menu. Preview results before copying, inserting, or saving.",
        "自定义指令": "Custom Instructions",
        "添加指令…": "Add Instruction…",
        "处理指令": "Instruction",
        "所选历史的文字会单独作为输入发送，不需要添加占位符。": "The selected item's text is sent separately as input. No placeholder is needed.",
        "Clip3 剪贴板历史": "Clip3 Clipboard History",
        "插入": "Insert",
        "未插入，请先将光标放到目标输入框": "Place the cursor in the destination field first.",
        "此处不支持直接插入，请手动选择复制": "Direct insertion is unavailable here. Choose Copy manually.",
        "无法安全暂存剪贴板，请手动选择复制": "Cannot safely save the clipboard. Choose Copy manually.",
        "插入未确认，请检查目标输入框": "Check the destination field. Insertion could not be confirmed.",
        "写入剪贴板失败，请重试": "Could not write to the clipboard. Try again.",
        "已复制": "Copied",
        "系统安全输入已开启，快捷键可能暂不可用": "Secure Input is enabled; the shortcut may be unavailable.",
        "系统安全输入已开启，可能影响 %@。请先结束其他应用的密码输入；若持续不恢复，请退出占用应用。":
            "Secure Input is enabled and may affect %@. Finish entering passwords in other apps. If the issue persists, quit the app holding Secure Input.",
        "自动插入需要系统辅助功能权限。若系统开关已开启但仍显示未授权，请在系统设置中移除旧的 Clip3 条目，重新添加当前应用并重启 Clip3。":
            "Automatic insertion requires Accessibility permission. If the system switch is on but access is still denied, remove the old Clip3 entry in System Settings, add the current app again, and restart Clip3.",
        "AI 结果": "AI Result",
        "服务：%@": "Service: %@",
        "正在处理…": "Processing…",
        "取消请求": "Cancel Request",
        "未完成": "Not Completed",
        "重新生成": "Generate Again",
        "保存为新记录": "Save as New Item",
        "已加入保存队列": "Queued for saving",
        "未保存，请检查容量或存储状态": "Not saved. Check storage capacity or save status.",
        "复制失败": "Copy failed",
        "识别图中文字。": "Read the text in the image.",
        "测试通过": "Test passed",
        "请先完成视觉模型测试。": "Complete the vision model test first.",
        "上次运行未完成，请手动重试。": "The last session did not finish this request. Retry manually.",
        "已取消，可手动重试。": "Canceled. You can retry manually.",
        "请先选择视觉模型服务。": "Select a vision model service first.",
        "请识别图片中的文字。": "Recognize the text in this image.",
        "此记录已删除。": "This item has been deleted.",
        "此记录没有可处理的文字，请先识别图片。": "This item has no text to process. Recognize the image first.",
        "已取消。": "Canceled.",
        "请求超时，请手动重试。": "The request timed out. Retry manually.",
        "网络连接失败，请检查网络、接口地址或稍后重试。": "Network connection failed. Check the network or API address and try again.",
        "操作未完成，请检查模型配置、Keychain 权限或输入内容。":
            "The operation could not finish. Check model configuration, Keychain access, or input content.",
        "不支持这个修饰键。": "This modifier key is not supported.",
        "请至少包含 ⌘、⌃ 或 ⌥ 中的一个修饰键。": "Include at least one of ⌘, ⌃, or ⌥.",
        "请选择有效按键。": "Choose a valid key.",
        "请不要占用常用的系统编辑或窗口快捷键。": "Do not override common editing or window shortcuts.",
        "请不要占用应用切换或系统搜索快捷键。": "Do not override app switching or system search shortcuts.",
        "Esc 用于取消录入，请选择其他按键。": "Esc cancels recording. Choose another key.",
        "新服务": "New Service",
        "等待识别": "Queued",
        "识别中": "Recognizing",
        "已识别文字": "Text recognized",
        "未检测到文字": "No text detected",
        "识别失败": "Recognition failed",
        "识别已中断": "Recognition interrupted",
        "请输入有效的 HTTPS API 地址；本地模型可使用回环 HTTP 地址。地址不能包含凭证或查询参数。":
            "Enter a valid HTTPS API URL. Local models may use loopback HTTP. Do not include credentials or query parameters.",
        "请先在 AI 服务设置中选择服务。": "Select a service in AI Settings first.",
        "请填写对应的模型 ID。图片识别需要支持视觉输入的模型。": "Enter a model ID for this action. Image recognition requires a vision model.",
        "请在服务配置中保存 API Key。": "Save an API key in the service configuration.",
        "接口返回格式不符合 Chat Completions 兼容协议。": "The response does not match the Chat Completions compatible format.",
        "模型没有返回文字，请检查模型或重试。": "The model returned no text. Check the model or retry.",
        "模型输出被截断，未作为完整结果保存。请尝试更短的输入或其他模型。":
            "The model output was truncated and was not saved as complete. Try shorter input or another model.",
        "模型拒绝处理此次内容。": "The model refused to process this content.",
        "此次内容过大。文字最多 512 KiB，发送的图片最多 10 MiB；不会自动截断文字。":
            "Input is too large. Text is limited to 512 KiB and images to 10 MiB. Text is never silently truncated.",
        "接口拒绝访问，请检查 API Key 和服务权限。": "Access denied. Check your API key and service permissions.",
        "服务额度不足或请求过于频繁，请稍后手动重试。": "The service is rate limited or out of quota. Retry manually later.",
        "服务请求失败（HTTP %@），请检查接口地址与模型是否支持本次输入。":
            "Request failed (HTTP %@). Check the API address and whether the model supports this input.",
        "全部": "All",
        "文本": "Text",
        "富文本": "Rich Text",
        "本地历史数据库操作失败（%@）。请检查磁盘空间和访问权限。": "Local history database error (%@). Check disk space and access permissions.",
        "历史数据损坏或格式无效。原文件已保留，请勿直接清空数据目录。":
            "History data is damaged or invalid. Original files are preserved; do not clear the data folder.",
        "历史的原始内容文件缺失，无法回放。": "The original content file is missing and cannot be replayed.",
        "历史由更新版本的 Clip3 创建，请使用更新版本打开。": "This history was created by a newer Clip3 version. Update Clip3 to open it.",
        "通用": "General",
        "历史记录": "History",
        "AI 指令": "AI Instructions",
        "隐私与权限": "Privacy & Permissions",
        "关于": "About",
        "语言": "Language",
        "跟随系统": "System Default",
        "简体中文": "Simplified Chinese",
        "繁體中文": "Traditional Chinese",
        "正在记录": "Recording",
        "已暂停": "Paused",
    ]
}
