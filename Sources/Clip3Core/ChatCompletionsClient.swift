import Foundation

/// 禁止所有重定向。即使 URLSession 默认会去掉跨域 Authorization，也不能允许
/// 包含剪贴板正文/图片的请求体被转发到另一个服务。
private final class RejectRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(nil) }
}

/// Chat Completions 的非流式客户端，支持文字和内嵌的 Base64 图片。
///
/// 实例仅持有可并发使用的 URLSession。请求体、凭证和解码结果均局限于单次调用，
/// 不在多个任务之间共享可变缓冲区。
public final class ChatCompletionsClient: AIClient, @unchecked Sendable {
    private let session: URLSession
    private static let maximumResponseBytes = 4 * 1_024 * 1_024

    /// 默认使用关闭缓存、凭证存储和 Cookie 的临时会话。测试可注入使用 URLProtocol 的会话。
    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            // 只发送本次选定的 API Key，避免 HTTP 认证挑战复用其他请求保存的凭证。
            configuration.urlCredentialStorage = nil
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.timeoutIntervalForRequest = 90
            configuration.timeoutIntervalForResource = 100
            self.session = URLSession(configuration: configuration)
        }
    }

    /// 返回首个候选的完整正文，保留原始空白和换行。
    ///
    /// 仅接受 `finish_reason` 为 `stop` 且含有效文本的结果，避免把截断或拒绝响应保存为识别文字。
    public func complete(
        service: AIServiceConfiguration, apiKey: String, model: String,
        instruction: String, text: String, image: Data? = nil
    ) async throws -> String {
        try Task.checkCancellation()
        let request = try Self.request(
            service: service, apiKey: apiKey, model: model, instruction: instruction, text: text, image: image)
        let data = try await responseBody(for: request)
        guard let result = try? JSONDecoder().decode(Response.self, from: data), let choice = result.choices.first
        else { throw AIError.invalidResponse }
        if choice.finishReason == "length" { throw AIError.truncated }
        if choice.finishReason == "content_filter" || !(choice.message.refusal ?? "").isEmpty { throw AIError.refused }
        guard choice.finishReason == "stop", let output = choice.message.content,
            !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw AIError.emptyResponse }
        return output
    }

    /// 先检查状态码和声明的长度，再按实际读取量限制响应。直接调用 data(for:) 会等
    /// 整个响应进内存后才能检查大小，异常服务持续返回数据时，事后检查无法保护客户端。
    private func responseBody(for request: URLRequest) async throws -> Data {
        // 将禁止重定向的规则绑定到当前任务，注入的 URLSession 也遵循相同的转发限制。
        let (bytes, response) = try await session.bytes(for: request, delegate: RejectRedirects())
        // 任何提前退出都停止剩余下载。正常读完后，cancel 对已完成的任务没有影响。
        defer { bytes.task.cancel() }
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw AIError.invalidResponse }
        // 失败时只反馈 HTTP 状态码，不读取或展示可能复述凭证和剪贴板内容的错误正文。
        guard (200...299).contains(response.statusCode) else { throw AIError.http(response.statusCode) }
        guard response.expectedContentLength <= Self.maximumResponseBytes else { throw AIError.invalidResponse }

        // 分块传输可能没有 Content-Length，且压缩后的长度不能代表解压后的 JSON 大小。
        // 上限按字节计算，不能使用字符数，否则多字节文字可以超出内存预算。
        var data = Data()
        for try await byte in bytes {
            guard data.count < Self.maximumResponseBytes else { throw AIError.invalidResponse }
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }

    /// 构造请求，不触发网络访问。应用指令和用户内容分别写入 system 和 user 消息。
    ///
    /// 正文和指令按 UTF-8 字节计量，上限分别为 512 KiB 和 32 KiB。
    /// 图片由调用方编码为 PNG，10 MiB 限制在 Base64 转换前检查。
    /// 返回值可能包含授权头和剪贴板原文，请勿记录整个请求。
    public static func request(
        service: AIServiceConfiguration, apiKey: String, model: String,
        instruction: String, text: String, image: Data?
    ) throws -> URLRequest {
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AIError.missingModel }
        guard text.utf8.count <= 512 * 1_024, instruction.utf8.count <= 32 * 1_024,
            (image?.count ?? 0) <= 10 * 1_024 * 1_024
        else { throw AIError.tooLarge }
        guard apiKey.rangeOfCharacter(from: .newlines) == nil else { throw AIError.missingKey }
        var request = URLRequest(url: try service.endpoint())
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization") }
        var content: Any = text
        if let image {
            content =
                [
                    ["type": "text", "text": text],
                    [
                        "type": "image_url",
                        "image_url": ["url": "data:image/png;base64," + image.base64EncodedString()],
                    ],
                ] as [[String: Any]]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "stream": false,
            "messages": [["role": "system", "content": instruction], ["role": "user", "content": content]],
        ])
        return request
    }

    private struct Response: Decodable {
        let choices: [Choice]
        struct Choice: Decodable {
            enum CodingKeys: String, CodingKey {
                case finishReason = "finish_reason"
                case message
            }

            let finishReason: String?
            let message: Message
        }
        struct Message: Decodable {
            let content: String?
            let refusal: String?
        }
    }
}
