import AppKit
import Clip3Core
import XCTest

@testable import Clip3

private final class MemoryCredentials: CredentialStore {
    var values: [UUID: String] = [:]
    func read(_ id: UUID) throws -> String { values[id] ?? "" }
    func save(_ key: String, for id: UUID) throws { values[id] = key }
    func remove(_ id: UUID) throws { values[id] = nil }
}

/// 故意在取消后仍允许返回，模拟网络已到服务端、但本机已经删除/取消任务的竞态。
/// 如果业务层没有 token 检查，这些测试就会把晚到内容错误写回历史。
private actor ControlledAIClient: AIClient {
    struct Request: Sendable {
        let text: String
        let hasImage: Bool
    }
    var requests: [Request] = []
    private var pending: [CheckedContinuation<String, Error>] = []
    func complete(
        service: AIServiceConfiguration, apiKey: String, model: String, instruction: String, text: String, image: Data?
    ) async throws -> String {
        requests.append(.init(text: text, hasImage: image != nil))
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }
    func finishNext(_ text: String) { if !pending.isEmpty { pending.removeFirst().resume(returning: text) } }
    func finishAll() {
        for request in pending { request.resume(throwing: CancellationError()) }
        pending.removeAll()
    }
}

final class AIWorkflowTests: XCTestCase {
    @MainActor
    private func withState(_ action: (AppState, NSPasteboard, ControlledAIClient) async throws -> Void) async throws {
        let name = "\(Clip3Identity.bundleIdentifier).ai-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let board = NSPasteboard(name: .init(name))
        let client = ControlledAIClient()
        let state = AppState(
            defaults: defaults, pasteboard: board, storageDirectory: nil,
            aiClient: client, credentialStore: MemoryCredentials())
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
        }
        do { try await action(state, board, client) } catch {
            state.ai.shutdown()
            await client.finishAll()
            throw error
        }
        state.ai.shutdown()
        await client.finishAll()
    }

    @MainActor
    private func eventually(_ predicate: () async -> Bool) async {
        for _ in 0..<200 {
            if await predicate() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("异步状态没有在 2 秒内完成预期变化")
    }

    @MainActor
    private func image(_ width: Int) throws -> Data {
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: width * 4, bitsPerPixel: 32))
        // 使用不同宽度并直接填 RGBA 字节，避免语义色在无窗口测试进程中无法解析。
        let bytes = try XCTUnwrap(bitmap.bitmapData)
        for pixel in 0..<(width * 2) {
            bytes[pixel * 4] = UInt8(width * 50)
            bytes[pixel * 4 + 1] = 20
            bytes[pixel * 4 + 2] = 180
            bytes[pixel * 4 + 3] = 255
        }
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    @MainActor
    private func copyImage(_ data: Data, state: AppState, board: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        board.clearContents()
        board.writeObjects([item])
        state.poll()
    }

    @MainActor
    private func configure(_ ai: AIController) throws -> AIServiceConfiguration {
        var service = AIServiceConfiguration()
        service.name = "Test"
        service.baseURL = "https://example.invalid/v1"
        service.textModel = "text"
        service.visionModel = "vision"
        ai.setOCREngine(.visionModel)
        try ai.saveService(service, newKey: "fake-test-secret")
        return try XCTUnwrap(ai.settings.services.first)
    }

    @MainActor
    private func enableVision(state: AppState, client: ControlledAIClient) async throws {
        let service = try configure(state.ai)
        state.ai.testService(service, vision: true)
        await eventually { await client.requests.count == 1 }
        await client.finishNext("CLIP3")
        await eventually { state.ai.canEnableAutomaticOCR }
        state.ai.enableAutomaticOCR()
    }

    @MainActor
    func testDefaultAndEnablingOCRDoNotUploadExistingHistory() async throws {
        try await withState { state, board, client in
            state.setRecording(true)
            copyImage(try image(2), state: state, board: board)
            XCTAssertFalse(state.ai.settings.automaticOCR)
            let initialRequests = await client.requests.count
            XCTAssertEqual(initialRequests, 0)
            try await enableVision(state: state, client: client)
            try? await Task.sleep(nanoseconds: 60_000_000)
            let count = await client.requests.count
            XCTAssertEqual(count, 1, "启用时只发生示例测试，不能上传旧图片")
            XCTAssertNil(state.history.entries[0].ocr)
        }
    }

    @MainActor
    func testNewImageOCRJoinsSearchAndExternalDuplicateUsesCachedResult() async throws {
        try await withState { state, board, client in
            state.setRecording(true)
            try await enableVision(state: state, client: client)
            let png = try image(3)
            copyImage(png, state: state, board: board)
            await eventually { await client.requests.count == 2 }
            await client.finishNext("你好 Clip3\n截图中的文字")
            await eventually { state.history.entries.first?.ocr?.status == .success }
            XCTAssertEqual(state.history.search("你好 截图").count, 1)
            let id = state.history.entries[0].id
            copyImage(png, state: state, board: board)
            try? await Task.sleep(nanoseconds: 50_000_000)
            let count = await client.requests.count
            XCTAssertEqual(count, 2)
            XCTAssertEqual(state.history.entries[0].id, id)
        }
    }

    @MainActor
    func testDeleteDuringOCRDoesNotRecreateRecordWhenResponseArrives() async throws {
        try await withState { state, board, client in
            state.setRecording(true)
            try await enableVision(state: state, client: client)
            copyImage(try image(2), state: state, board: board)
            await eventually { await client.requests.count == 2 }
            let id = try XCTUnwrap(state.history.entries.first?.id)
            state.delete(id)
            await client.finishNext("late private text")
            try? await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertTrue(state.history.entries.isEmpty)
        }
    }

    @MainActor
    func testPauseStopsBackgroundUploadAndResumeOnlyProcessesUnsentJob() async throws {
        try await withState { state, board, client in
            state.setRecording(true)
            try await enableVision(state: state, client: client)
            let red = try image(2)
            let blue = try image(3)
            XCTAssertNotEqual(red, blue, "两个测试图必须有不同字节")
            copyImage(red, state: state, board: board)
            await eventually { await client.requests.count == 2 }
            let previousChange = board.changeCount
            copyImage(blue, state: state, board: board)
            XCTAssertNotEqual(board.changeCount, previousChange)
            XCTAssertEqual(board.data(forType: .png), blue)
            XCTAssertEqual(state.history.entries.count, 2)
            XCTAssertEqual(state.history.entries.first?.ocr?.status, .queued)
            state.setRecording(false)
            await client.finishNext("late red result")
            try? await Task.sleep(nanoseconds: 50_000_000)
            let pausedCount = await client.requests.count
            XCTAssertEqual(pausedCount, 2)
            XCTAssertEqual(state.history.entries.last?.ocr?.status, .interrupted)
            state.setRecording(true)
            await eventually { await client.requests.count == 3 }
            XCTAssertEqual(
                state.history.entries.first?.ocr?.status, .running,
                state.history.entries.first?.ocr?.error ?? "no OCR error")
            await client.finishNext("blue result")
            await eventually { state.history.entries.first?.ocr?.status == .success }
            XCTAssertEqual(state.history.entries.first?.ocr?.text, "blue result")
            XCTAssertNotEqual(state.history.entries.last?.ocr?.text, "late red result")
        }
    }

    @MainActor
    func testChangingServiceInvalidatesConsentAndRejectsOldResponse() async throws {
        try await withState { state, board, client in
            state.setRecording(true)
            try await enableVision(state: state, client: client)
            copyImage(try image(2), state: state, board: board)
            await eventually { await client.requests.count == 2 }
            var profile = try XCTUnwrap(state.ai.settings.services.first)
            profile.baseURL = "https://another.invalid/v1"
            try state.ai.saveService(profile, newKey: "fake-replacement-key")
            XCTAssertFalse(state.ai.settings.automaticOCR)
            XCTAssertFalse(state.ai.canEnableAutomaticOCR)
            await client.finishNext("old service result")
            try? await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertNotEqual(state.history.entries.first?.ocr?.text, "old service result")
            let encoded = try JSONEncoder().encode(state.ai.settings)
            XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("fake-test-secret"))
        }
    }

    /// 地址的路径、端口或主机都可能指向另一个服务。拒绝保存时，原配置、
    /// 原凭证和已确认的目的地必须保持一致，避免半更新后把正文或凭证发错位置。
    @MainActor
    func testChangedEndpointCannotSilentlyReuseCredentials() throws {
        let name = "\(Clip3Identity.bundleIdentifier).credentials.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let credentials = MemoryCredentials()
        let ai = AIController(defaults: defaults, credentials: credentials, client: ControlledAIClient())
        let original = try configure(ai)
        for address in [
            "https://another.invalid/v1", "https://example.invalid:8443/v1",
            "https://example.invalid/v2", "http://localhost:8888/v1",
        ] {
            var changed = original
            changed.baseURL = address
            XCTAssertThrowsError(try ai.saveService(changed, newKey: ""))
            XCTAssertEqual(ai.service(vision: true), original)
            XCTAssertEqual(try credentials.read(original.id), "fake-test-secret")
        }

        // 改名和尾斜杠不改变实际请求地址，无需用户重复输入同一把 Key。
        var renamed = original
        renamed.name = "Renamed"
        renamed.baseURL += "/chat/completions/"
        try ai.saveService(renamed, newKey: "")
        XCTAssertEqual(try credentials.read(original.id), "fake-test-secret")

        var local = AIServiceConfiguration()
        local.textModel = "local"
        local.baseURL = "http://localhost:9000/v1"
        try ai.saveService(local, newKey: "")
        local.baseURL = "http://localhost:9001/v1"
        try ai.saveService(local, newKey: "")
        XCTAssertEqual(try credentials.read(local.id), "")
    }

    @MainActor
    func testUnpinEvictionInvalidatesSelectionAndPendingTextResult() async throws {
        try await withState { state, board, client in
            _ = try configure(state.ai)
            state.setRecording(true)
            state.setCapacity(10)
            board.clearContents()
            board.setString("oldest", forType: .string)
            state.poll()
            let entry = try XCTUnwrap(state.history.entries.first)
            state.togglePin(entry.id)
            state.selectedID = entry.id
            for index in 1...10 {
                board.clearContents()
                board.setString("newer \(index)", forType: .string)
                state.poll()
            }
            XCTAssertEqual(state.selectedID, entry.id)
            state.ai.runText(entry: entry, title: "Summarize", instruction: "Summarize")
            await eventually { await client.requests.count == 1 }

            // 普通历史已满，最老的固定项取消固定后会立即被淘汰。
            state.togglePin(entry.id)
            XCTAssertFalse(state.history.entries.contains { $0.id == entry.id })
            XCTAssertNil(state.selectedID)
            XCTAssertNil(state.ai.output)
            await client.finishNext("late result")
            XCTAssertEqual(state.history.ordinaryCount, 10)
        }
    }

    @MainActor
    func testCancelledTextResultDoesNotReturnAndCopyDoesNotSaveHistory() async throws {
        try await withState { state, board, client in
            _ = try configure(state.ai)
            state.setRecording(true)
            board.clearContents()
            board.setString("selected text", forType: .string)
            state.poll()
            let entry = try XCTUnwrap(state.history.entries.first)
            state.ai.runText(entry: entry, title: "测试", instruction: "Summarize")
            await eventually { await client.requests.count == 1 }
            let request = await client.requests[0]
            XCTAssertEqual(request.text, "selected text")
            XCTAssertFalse(request.hasImage)
            state.ai.cancelText()
            await client.finishNext("late generation")
            try? await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(state.ai.output?.text, "")
            XCTAssertNotNil(state.ai.output?.error)
            _ = state.write("generated output")
            state.poll()
            XCTAssertEqual(state.history.entries.count, 1)
            XCTAssertTrue(state.saveGeneratedText("generated output"))
            XCTAssertEqual(state.history.entries.count, 2)
        }
    }
    @MainActor
    func testTextResultRetryAndExplicitSaveDoNotOverwriteOriginal() async throws {
        try await withState { state, board, client in
            _ = try configure(state.ai)
            state.setRecording(true)
            board.clearContents()
            board.setString("original input", forType: .string)
            state.poll()
            let original = try XCTUnwrap(state.history.entries.first)
            state.ai.runText(entry: original, title: "Translate", instruction: "Translate into English")
            await eventually { await client.requests.count == 1 }
            await client.finishNext("first output")
            await eventually { state.ai.output?.isRunning == false }
            XCTAssertEqual(state.ai.output?.text, "first output")
            XCTAssertEqual(state.history.entries.count, 1)
            XCTAssertEqual(board.string(forType: .string), "original input")
            state.ai.retryText()
            await eventually { await client.requests.count == 2 }
            await client.finishNext("second output")
            await eventually { state.ai.output?.isRunning == false }
            XCTAssertEqual(state.ai.output?.text, "second output")
            XCTAssertTrue(state.saveGeneratedText("second output"))
            XCTAssertEqual(state.history.entries.count, 2)
            XCTAssertEqual(state.history.entries.first { $0.id == original.id }?.text, "original input")
            XCTAssertEqual(board.string(forType: .string), "original input")
        }
    }

    @MainActor
    func testDeletingTextSourceRejectsLateGeneration() async throws {
        try await withState { state, board, client in
            _ = try configure(state.ai)
            state.setRecording(true)
            board.clearContents()
            board.setString("temporary source", forType: .string)
            state.poll()
            let original = try XCTUnwrap(state.history.entries.first)
            state.ai.runText(entry: original, title: "Summarize", instruction: "Summarize input")
            await eventually { await client.requests.count == 1 }
            state.delete(original.id)
            await client.finishNext("late output")
            try? await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertNil(state.ai.output)
            XCTAssertTrue(state.history.entries.isEmpty)
        }
    }

}
