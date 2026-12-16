import SwiftUI

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 服务配置使用系统 Form、Picker、SecureField 和 sheet，不自行模拟系统设置控件。
/// 测试按钮和 OCR 开关分别表达“测试能力”与“允许后台发送”，两者不能混为一个操作。
struct AIServiceSettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var ai: AIController
    @State private var editing: AIServiceConfiguration?
    @State private var confirmation: Confirmation?
    private enum Confirmation {
        case enableOCR, batch
        case remove(UUID)
    }

    var body: some View {
        Form {
            Section(L("默认服务")) {
                servicePicker(L("文字处理"), vision: false)
                servicePicker(L("视觉模型服务"), vision: true)
            }.modifier(SettingsSectionLayout())
            Section {
                ForEach(ai.settings.services) { profile in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(profile.name)
                                Text((try? profile.endpoint().host) ?? profile.baseURL).font(.caption).foregroundStyle(
                                    .secondary)
                            }
                            Spacer()
                            Button(L("编辑")) { editing = profile }
                            Menu {
                                Button(L("删除服务…"), role: .destructive) { confirmation = .remove(profile.id) }
                            } label: {
                                Image(systemName: "ellipsis")
                            }.menuStyle(.borderlessButton).frame(width: 20)
                        }
                        HStack {
                            if !profile.textModel.isEmpty { testButton(profile, vision: false) }
                            if !profile.visionModel.isEmpty { testButton(profile, vision: true) }
                        }
                    }
                }
                Button(L("添加服务…")) { editing = AIServiceConfiguration() }
            } header: {
                Text(L("服务配置"))
            } footer: {
                Text(L("支持 Chat Completions 兼容接口。测试仅发送内置示例，也可能产生费用。"))
            }.modifier(SettingsSectionLayout())
            Section {
                Picker(L("识别方式"), selection: Binding(get: { ai.settings.ocrEngine }, set: { ai.setOCREngine($0) })) {
                    ForEach(OCREngine.allCases) { engine in Text(engine.title).tag(engine) }
                }
                Toggle(
                    L("自动识别新复制的图片"),
                    isOn: Binding(
                        get: { ai.settings.automaticOCR },
                        set: {
                            if $0 { confirmation = .enableOCR } else { ai.disableAutomaticOCR() }
                        })
                ).disabled(!ai.canEnableAutomaticOCR && !ai.settings.automaticOCR)
                if ai.settings.ocrEngine == .visionModel, let service = ai.service(vision: true) {
                    LabeledContent(L("发送至"), value: (try? service.endpoint().host) ?? service.name)
                    LabeledContent(L("视觉模型"), value: service.visionModel)
                }
                HStack {
                    Button(L("识别已有图片（%@ 张）…", String(describing: ai.batchCandidates.count))) { confirmation = .batch }
                        .disabled(ai.batchCandidates.isEmpty || !ai.canEnableAutomaticOCR)
                    Spacer()
                    Button(L("取消后台识别")) { ai.cancelBackgroundOCR() }
                }
            } header: {
                Text(L("图片文字识别"))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if !ai.canEnableAutomaticOCR { Text(L("配置视觉模型并完成图片测试后，才能启用自动识别。")) }
                    if ai.settings.ocrEngine == .local {
                        Text(L("使用 Apple Vision 在本机识别，无需 API Key，不上传图片。长截图分块处理，原图保留。"))
                    } else {
                        Text(L("只自动处理新图片，默认发送最长边 4096 像素的副本，原图保留。"))
                    }
                    Text(L("切换识别方式会关闭自动识别；已有结果保留，不自动重新识别。"))
                    if !state.recordingEnabled { Text(L("记录已暂停，后台识别会等待恢复；仍可手动识别单张图片。")) }
                }
            }.modifier(SettingsSectionLayout())
        }
        .modifier(SettingsFormLayout())
        .sheet(item: $editing) { profile in AIServiceEditor(ai: ai, profile: profile) }
        .alert(L("确认操作"), isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })) {
            Button(L("取消"), role: .cancel) {}
            switch confirmation {
            case .enableOCR: Button(L("启用自动识别")) { ai.enableAutomaticOCR() }
            case .batch: Button(L("开始识别")) { ai.recognizeExistingImages() }
            case .remove(let id):
                Button(L("删除"), role: .destructive) {
                    do { try ai.removeService(id) } catch { ai.errorMessage = error.localizedDescription }
                }
            case nil: EmptyView()
            }
        } message: {
            Text(confirmationText)
        }
        .alert(
            L("AI 服务"), isPresented: Binding(get: { ai.errorMessage != nil }, set: { if !$0 { ai.errorMessage = nil } })
        ) {
            Button(L("好")) { ai.errorMessage = nil }
        } message: {
            Text(ai.errorMessage ?? "")
        }
    }

    private func servicePicker(_ title: String, vision: Bool) -> some View {
        Picker(
            title,
            selection: Binding(
                get: { vision ? ai.settings.visionServiceID : ai.settings.textServiceID },
                set: { ai.selectService($0, vision: vision) })
        ) {
            Text(L("未选择")).tag(UUID?.none)
            ForEach(ai.settings.services) { profile in Text(profile.name).tag(Optional(profile.id)) }
        }
    }

    /// 验证状态按服务、配置版本和模型能力区分。文字测试通过不能代替视觉测试，
    /// 编辑配置后也不能继续展示旧版本的通过状态。
    private func testButton(_ profile: AIServiceConfiguration, vision: Bool) -> some View {
        let key = ai.verificationKey(profile, vision: vision)
        return VStack(alignment: .leading, spacing: 3) {
            Button(ai.testing.contains(key) ? L("测试中…") : (vision ? L("测试图片识别") : L("测试文字生成"))) {
                ai.testService(profile, vision: vision)
            }
            .disabled(ai.testing.contains(key))
            if let message = ai.testMessages[key] {
                Text(message).font(.caption).foregroundStyle(.secondary)
            } else if (vision ? ai.testedVision : ai.testedText).contains(key) {
                Label(L("已通过"), systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var confirmationText: String {
        let destination = ai.service(vision: true).flatMap { try? $0.endpoint().host } ?? L("所选服务")
        switch confirmation {
        case .enableOCR where ai.settings.ocrEngine == .local:
            return L("仅在本机自动识别之后新复制的图片，保存文字用于搜索；不会上传图片，也不会处理已有历史。是否启用？")
        case .batch where ai.settings.ocrEngine == .local:
            return L("将在本机识别 %@ 张已有图片，不上传图片。可随时取消。", String(ai.batchCandidates.count))
        case .enableOCR: return L("新复制的图片将发送到 %@ 进行识别，并保存识别文字用于本地搜索。调用费用由服务商收取。是否启用？", String(describing: destination))
        case .batch:
            return L(
                "将发送 %@ 张已有图片到 %@，可能产生费用。可随时取消尚未发送的任务。", String(describing: ai.batchCandidates.count),
                String(describing: destination))
        case .remove: return L("删除此服务及 Keychain 中对应的 API Key，并停止相关请求。历史与已有 OCR 文字保留。")
        case nil: return ""
        }
    }
}

/// 使用独立草稿编辑服务，密钥输入框始终从空值开始，避免回显已有凭证。
/// 保存时由 AIController 根据最终请求地址判断能否沿用钥匙串中的密钥。
private struct AIServiceEditor: View {
    @ObservedObject var ai: AIController
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AIServiceConfiguration
    @State private var key = ""
    @State private var error: String?

    init(ai: AIController, profile: AIServiceConfiguration) {
        self.ai = ai
        _draft = State(initialValue: profile)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L("服务")) {
                    TextField(L("名称"), text: $draft.name)
                    TextField("API Base URL", text: $draft.baseURL, prompt: Text("https://api.example.com/v1"))
                    SecureField("API Key", text: $key)
                    Text(L("地址不变时可留空保留原 Key。更换地址时，请填写新服务的 Key。本地无鉴权服务可留空。密钥保存在 macOS 钥匙串中。"))
                        .font(.caption).foregroundStyle(.secondary)
                }.modifier(SettingsSectionLayout())
                Section(L("模型 ID")) {
                    TextField(L("文字模型"), text: $draft.textModel)
                    TextField(L("视觉模型"), text: $draft.visionModel)
                    Text(L("填写服务提供的模型 ID，至少填写一种。文字模型与视觉模型可以相同。"))
                        .font(.caption).foregroundStyle(.secondary)
                }.modifier(SettingsSectionLayout())
                if let endpoint = try? draft.endpoint() {
                    Section(L("最终请求地址")) { Text(endpoint.absoluteString).font(.caption).textSelection(.enabled) }
                        .modifier(SettingsSectionLayout())
                }
                if let error { Section { Text(error).foregroundStyle(.orange) }.modifier(SettingsSectionLayout()) }
            }.modifier(SettingsFormLayout())
            HStack {
                Button(L("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("保存")) {
                    do {
                        try ai.saveService(draft, newKey: key)
                        key = ""
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }.padding()
        }.frame(width: 570, height: 500)
            .background(SheetCloseAction { dismiss() })
    }
}

// MARK: - 文字处理指令

/// 管理内置翻译的目标语言及用户定义的操作。修改设置不会自动发送历史内容。
struct AIInstructionSettingsView: View {
    @ObservedObject var ai: AIController
    @State private var editing: AIInstruction?

    var body: some View {
        Form {
            Section {
                Picker(
                    L("翻译目标语言"), selection: Binding(get: { ai.settings.targetLanguage }, set: { ai.setLanguage($0) })
                ) {
                    ForEach(["简体中文", "English", "日本語", "한국어", "Français", "Deutsch", "Español"], id: \.self) {
                        Text($0)
                    }
                }
            } header: {
                Text(L("内置操作"))
            } footer: {
                Text(L("在历史项的 AI 菜单使用翻译、润色和总结。结果先预览，再选择复制、插入或保存。"))
            }.modifier(SettingsSectionLayout())
            Section(L("自定义指令")) {
                ForEach(ai.settings.instructions) { instruction in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(instruction.name)
                            Text(instruction.prompt).lineLimit(2).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L("编辑")) { editing = instruction }
                    }.contextMenu { Button(L("删除"), role: .destructive) { ai.removeInstruction(instruction.id) } }
                }
                Button(L("添加指令…")) { editing = AIInstruction(name: "", prompt: "") }
            }.modifier(SettingsSectionLayout())
        }.modifier(SettingsFormLayout())
            .sheet(item: $editing) { instruction in AIInstructionEditor(ai: ai, instruction: instruction) }
    }
}

/// 只编辑指令本身。实际执行时所选记录的文字会作为单独的消息传入模型。
private struct AIInstructionEditor: View {
    @ObservedObject var ai: AIController
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AIInstruction
    init(ai: AIController, instruction: AIInstruction) {
        self.ai = ai
        _draft = State(initialValue: instruction)
    }
    var body: some View {
        VStack {
            Form {
                TextField(L("名称"), text: $draft.name)
                Section(L("处理指令")) { TextEditor(text: $draft.prompt).frame(minHeight: 180) }.modifier(
                    SettingsSectionLayout())
                Text(L("所选历史的文字会单独作为输入发送，不需要添加占位符。"))
                    .font(.caption).foregroundStyle(.secondary)
            }.modifier(SettingsFormLayout())
            HStack {
                Button(L("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("保存")) {
                    ai.saveInstruction(draft)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(
                        draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding()
        }.frame(width: 540, height: 390)
            .background(SheetCloseAction { dismiss() })
    }
}
