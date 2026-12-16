import Foundation
import XCTest

@testable import Clip3Core

/// URLProtocol 在进程内返回固定响应，所有测试都不联网，也不需要真实 API Key。
private final class AIStubProtocol: URLProtocol {
    static var response: (status: Int, headers: [String: String], body: Data) = (200, [:], Data())
    static var requests = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests += 1
        let stub = Self.response
        let response = HTTPURLResponse(
            url: request.url!, statusCode: stub.status, httpVersion: nil, headerFields: stub.headers)!
        // 真正触发 URLSession 的重定向回调。若客户端错误地跟随跳转，下一次请求仍被
        // 本协议拦截，不会联网，也不会再重定向到同一个地址形成死循环。
        if let location = stub.headers["Location"], let url = URL(string: location), url != request.url {
            var redirected = request
            redirected.url = url
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            // 被拒绝的重定向仍应交付原始 3xx 响应并结束加载，不能让客户端等待超时。
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class AIClientTests: XCTestCase {
    private func service(_ address: String = "https://example.invalid/v1/") -> AIServiceConfiguration {
        var service = AIServiceConfiguration()
        service.baseURL = address
        service.textModel = "text-model"
        service.visionModel = "vision-model"
        return service
    }
    private func client(status: Int = 200, headers: [String: String] = [:], json: String) -> ChatCompletionsClient {
        AIStubProtocol.response = (status, headers, Data(json.utf8))
        AIStubProtocol.requests = 0
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AIStubProtocol.self]
        return ChatCompletionsClient(session: URLSession(configuration: configuration))
    }

    func testEndpointNormalizationAndLoopbackHTTP() throws {
        XCTAssertEqual(try service().endpoint().absoluteString, "https://example.invalid/v1/chat/completions")
        XCTAssertEqual(
            try service("https://example.invalid/v1/chat/completions/").endpoint().absoluteString,
            "https://example.invalid/v1/chat/completions")
        XCTAssertEqual(try service("http://127.0.0.1:1234/v1").endpoint().host, "127.0.0.1")
    }

    func testRejectsInsecureRemoteAndCredentialBearingURLs() {
        for address in [
            "http://example.invalid/v1", "https://user:secret@example.invalid/v1",
            "https://example.invalid/v1?key=secret", "file:///private/tmp/key", "https://example.invalid/v1#fragment",
        ] {
            XCTAssertThrowsError(try service(address).endpoint())
        }
    }

    func testImageRequestSeparatesInstructionAndDataAndDoesNotEmbedKeyInBody() throws {
        let png = Data([1, 2, 3])
        let request = try ChatCompletionsClient.request(
            service: service(), apiKey: "test-secret", model: "vision-model", instruction: "transcribe",
            text: "selected content", image: png)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-secret")
        let data = try XCTUnwrap(request.httpBody)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("test-secret"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["stream"] as? Bool, false)
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0]["role"] as? String, "system")
        let content = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
        XCTAssertEqual(content[0]["text"] as? String, "selected content")
        XCTAssertEqual((content[1]["image_url"] as? [String: String])?["url"], "data:image/png;base64,AQID")
    }

    func testLargeInputAndNewlineCredentialAreRejectedBeforeRequest() {
        XCTAssertThrowsError(
            try ChatCompletionsClient.request(
                service: service(), apiKey: "", model: "m", instruction: "",
                text: String(repeating: "x", count: 512 * 1_024 + 1), image: nil))
        XCTAssertThrowsError(
            try ChatCompletionsClient.request(
                service: service(), apiKey: "key\ninjected", model: "m", instruction: "", text: "", image: nil))
    }

    func testCompletionPreservesOutputWhitespace() async throws {
        let client = client(json: #"{"choices":[{"finish_reason":"stop","message":{"content":"line 1\nline 2\n"}}]}"#)
        let result = try await client.complete(
            service: service(), apiKey: "fake", model: "m", instruction: "", text: "input", image: nil)
        XCTAssertEqual(result, "line 1\nline 2\n")
    }

    func testHTTPFailureDoesNotExposeProviderBodyOrAutomaticallyRetry() async {
        let client = client(status: 429, json: #"{"error":"echoed secret-key and private input"}"#)
        do {
            _ = try await client.complete(
                service: service(), apiKey: "fake", model: "m", instruction: "", text: "private", image: nil)
            XCTFail("应报告 HTTP 错误")
        } catch {
            XCTAssertEqual(error as? AIError, .http(429))
            XCTAssertFalse(error.localizedDescription.contains("secret-key"))
        }
        XCTAssertEqual(AIStubProtocol.requests, 1)
    }

    func testRedirectCannotForwardClipboardToAnotherService() async {
        let client = client(status: 307, headers: ["Location": "https://redirect.invalid/"], json: "")
        do {
            _ = try await client.complete(
                service: service(), apiKey: "fake", model: "m", instruction: "", text: "private")
            XCTFail("不应把剪贴板内容转发到新的地址")
        } catch {
            XCTAssertEqual(error as? AIError, .http(307))
        }
        XCTAssertEqual(AIStubProtocol.requests, 1)
    }

    func testResponseLimitChecksBothDeclaredAndActualSize() async throws {
        let limit = 4 * 1_024 * 1_024
        let json = #"{"choices":[{"finish_reason":"stop","message":{"content":"ok"}}]}"#
        // 空白后缀是合法 JSON 的一部分，确保超限时失败的原因是大小检查而非解码错误。
        let atLimit = json + String(repeating: " ", count: limit - json.utf8.count)
        let output = try await client(json: atLimit).complete(
            service: service(), apiKey: "fake", model: "m", instruction: "", text: "input")
        XCTAssertEqual(output, "ok")

        let cases: [([String: String], String)] = [
            (["Content-Length": String(limit + 1)], json),
            ([:], atLimit + " "),
        ]
        for (headers, body) in cases {
            do {
                _ = try await client(headers: headers, json: body).complete(
                    service: service(), apiKey: "fake", model: "m", instruction: "", text: "input")
                XCTFail("声明长度或实际读取长度超过上限时都应停止下载")
            } catch {
                XCTAssertEqual(error as? AIError, .invalidResponse)
            }
        }
    }

    func testTruncatedRefusedAndEmptyResponsesAreNotSuccessful() async {
        let cases: [(String, AIError)] = [
            (#"{"choices":[{"finish_reason":"length","message":{"content":"partial"}}]}"#, .truncated),
            (#"{"choices":[{"finish_reason":"stop","message":{"refusal":"no","content":null}}]}"#, .refused),
            (#"{"choices":[{"finish_reason":"stop","message":{"content":"  "}}]}"#, .emptyResponse),
            (#"{"choices":[]}"#, .invalidResponse),
        ]
        for (json, expected) in cases {
            do {
                _ = try await client(json: json).complete(
                    service: service(), apiKey: "fake", model: "m", instruction: "", text: "input", image: nil)
                XCTFail("非完整结果不应被保存为成功")
            } catch { XCTAssertEqual(error as? AIError, expected) }
        }
    }
}
