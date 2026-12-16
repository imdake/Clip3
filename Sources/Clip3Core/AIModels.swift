import Foundation

// MARK: - 服务与指令

/// 写入偏好设置的服务参数。API Key 由应用层单独存入钥匙串。
/// 配置仍可能包含私有服务地址和模型名称，不应直接输出到日志。
public struct AIServiceConfiguration: Identifiable, Codable, Equatable, Sendable {
    /// 服务的稳定标识，供默认服务选择和钥匙串凭证关联。
    public var id = UUID()
    /// 请求参数或凭证变化时由应用层更新，用于丢弃旧测试结论和迟到的响应。
    public var revision = UUID()
    public var name = L("新服务")
    public var baseURL = ""
    public var textModel = ""
    public var visionModel = ""
    public init() {}

    /// 校验用户设置的基地址，去掉末尾斜杠并按需补全 `/chat/completions` 路径。
    ///
    /// 仅列出的回环主机允许 HTTP，其余地址必须使用 HTTPS。拒绝含凭证、
    /// 查询参数或片段的地址，避免把凭证作为地址的一部分保存。
    public func endpoint() throws -> URL {
        guard var parts = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
            let host = parts.host?.lowercased(), !host.isEmpty,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
        else { throw AIError.invalidEndpoint }
        let local = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        guard parts.scheme?.lowercased() == "https" || (local && parts.scheme?.lowercased() == "http") else {
            throw AIError.invalidEndpoint
        }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix("/chat/completions") { path += "/chat/completions" }
        parts.path = path
        guard let url = parts.url else { throw AIError.invalidEndpoint }
        return url
    }
}

/// 用户保存的文字处理指令。名称用于菜单展示，提示词与待处理的正文分开发送。
public struct AIInstruction: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var prompt: String
    public init(name: String, prompt: String) {
        self.name = name
        self.prompt = prompt
    }
}

/// 本地识别直接使用 Apple Vision。视觉大模型通过用户指定的兼容服务处理图片。
public enum OCREngine: String, Codable, CaseIterable, Identifiable, Sendable {
    case local, visionModel
    public var id: Self { self }
    public var title: String {
        switch self {
        case .local: return L("本地识别（Apple Vision）")
        case .visionModel: return L("视觉大模型")
        }
    }
}

/// 同一偏好域内的模型和识别设置。文字服务与视觉服务可以分别指定。
///
/// 新安装默认选择本地引擎，自动识别需单独启用。
public struct AISettings: Codable, Equatable, Sendable {
    public var services: [AIServiceConfiguration] = []
    public var textServiceID: UUID?
    public var visionServiceID: UUID?
    public var automaticOCR = false
    public var ocrEngine: OCREngine = .local
    public var targetLanguage = "简体中文"
    public var instructions: [AIInstruction] = []
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case services, textServiceID, visionServiceID, automaticOCR, ocrEngine, targetLanguage, instructions
    }
    /// 只兼容当前偏好域内缺少 ocrEngine 字段的 JSON，不跨应用标识导入授权。
    /// 已配置远端自动识别的旧格式保留引擎选择，新安装默认本地识别且关闭自动识别。
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        services = try values.decodeIfPresent([AIServiceConfiguration].self, forKey: .services) ?? []
        textServiceID = try values.decodeIfPresent(UUID.self, forKey: .textServiceID)
        visionServiceID = try values.decodeIfPresent(UUID.self, forKey: .visionServiceID)
        automaticOCR = try values.decodeIfPresent(Bool.self, forKey: .automaticOCR) ?? false
        ocrEngine =
            try values.decodeIfPresent(OCREngine.self, forKey: .ocrEngine)
            ?? (automaticOCR && visionServiceID != nil ? .visionModel : .local)
        targetLanguage = try values.decodeIfPresent(String.self, forKey: .targetLanguage) ?? "简体中文"
        instructions = try values.decodeIfPresent([AIInstruction].self, forKey: .instructions) ?? []
    }
}

// MARK: - 图片文字识别

/// 一张图片最近一次识别的状态。`empty` 表示识别完成但未检测到文字，可与请求失败区分。
public enum OCRStatus: String, Codable, Sendable {
    case queued, running, success, empty, failed, interrupted
    public var label: String {
        switch self {
        case .queued: return L("等待识别")
        case .running: return L("识别中")
        case .success: return L("已识别文字")
        case .empty: return L("未检测到文字")
        case .failed: return L("识别失败")
        case .interrupted: return L("识别已中断")
        }
    }
}

/// 图片条目的派生数据。重新识别失败时，`text` 仍可保留上次的识别结果用于搜索。
public struct OCRRecord: Codable, Equatable, Sendable {
    public var status: OCRStatus
    public var text: String
    /// 在同一图片条目内区分识别配置，只有成功或未检测到文字的结果可按此键复用。
    public var cacheKey: String
    public var error: String?
    /// 可选字段兼容旧历史；旧版结果均来自视觉模型，不标记成本地结果。
    public var engine: OCREngine?
    public var sourceLabel: String { (engine ?? .visionModel).title }
    public var updatedAt = Date()
    public init(status: OCRStatus, text: String = "", cacheKey: String, error: String? = nil, engine: OCREngine? = nil)
    {
        self.status = status
        self.text = text
        self.cacheKey = cacheKey
        self.error = error
        self.engine = engine
    }
}

// MARK: - 模型客户端

/// 可本地化的模型错误。HTTP 错误仅携带状态码，服务端正文可能含有原始输入。
public enum AIError: LocalizedError, Equatable {
    case endpointKeyRequired
    case invalidEndpoint, missingConfiguration, missingModel, missingKey, invalidResponse, emptyResponse, truncated,
        refused, tooLarge
    case http(Int)
    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return L("请输入有效的 HTTPS API 地址；本地模型可使用回环 HTTP 地址。地址不能包含凭证或查询参数。")
        case .missingConfiguration: return L("请先在 AI 服务设置中选择服务。")
        case .missingModel: return L("请填写对应的模型 ID。图片识别需要支持视觉输入的模型。")
        case .missingKey: return L("请在服务配置中保存 API Key。")
        case .endpointKeyRequired: return L("请求地址已更改，请重新输入 API Key。若新服务无需密钥，请单独添加该服务。")
        case .invalidResponse: return L("接口返回格式不符合 Chat Completions 兼容协议。")
        case .emptyResponse: return L("模型没有返回文字，请检查模型或重试。")
        case .truncated: return L("模型输出被截断，未作为完整结果保存。请尝试更短的输入或其他模型。")
        case .refused: return L("模型拒绝处理此次内容。")
        case .tooLarge: return L("此次内容过大。文字最多 512 KiB，发送的图片最多 10 MiB；不会自动截断文字。")
        case .http(401), .http(403): return L("接口拒绝访问，请检查 API Key 和服务权限。")
        case .http(429): return L("服务额度不足或请求过于频繁，请稍后手动重试。")
        case .http(let status): return L("服务请求失败（HTTP %@），请检查接口地址与模型是否支持本次输入。", String(describing: status))
        }
    }
}

/// 模型服务调用接口，测试可注入离线实现。
public protocol AIClient: Sendable {
    /// 处理一段文字及可选的 PNG 图片。调用方选择模型并为本次请求提供凭证。
    func complete(
        service: AIServiceConfiguration, apiKey: String, model: String,
        instruction: String, text: String, image: Data?
    ) async throws -> String
}
