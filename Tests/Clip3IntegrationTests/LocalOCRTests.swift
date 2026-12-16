import AppKit
import Clip3Core
import CoreText
import ImageIO
import XCTest

@testable import Clip3

/// 只生成应用自有文字的内存图片，不读取用户图片、剪贴板、历史或模型接口。
enum LocalOCRFixtures {
    static func image(height: Int = 360, lines: [(String, CGFloat)] = [("CLIP3 LOCAL OCR 2026", 100), ("本地文字识别", 230)])
        throws -> ClipboardContent
    {
        let width = 1200
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 52, nil)
        for (text, top) in lines {
            let string = NSAttributedString(
                string: text,
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
                ])
            context.textPosition = CGPoint(x: 60, y: CGFloat(height) - top)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return ClipboardContent(
            kind: .image, text: "", representations: [.init(type: "public.png", data: data as Data)])
    }
}

final class LocalOCRTests: XCTestCase {
    func testRealVisionRecognizesEnglishAndChinese() async throws {
        let text = try await AppleVisionOCRClient().recognize(LocalOCRFixtures.image())
        XCTAssertTrue(text.uppercased().contains("CLIP3 LOCAL OCR 2026"), text)
        XCTAssertTrue(text.filter { !$0.isWhitespace }.contains("本地文字识别"), text)
    }

    func testLongImagePreservesReadingOrderAcrossTileBoundaries() async throws {
        let text = try await AppleVisionOCRClient().recognize(
            LocalOCRFixtures.image(
                height: 5000,
                lines: [
                    ("TOP CLIP3 12345", 120), ("MIDDLE CLIP3 23456", 2000), ("BOTTOM CLIP3 34567", 4860),
                ]))
        let top = try XCTUnwrap(text.range(of: "TOP CLIP3 12345"))
        let middle = try XCTUnwrap(text.range(of: "MIDDLE CLIP3 23456"))
        let bottom = try XCTUnwrap(text.range(of: "BOTTOM CLIP3 34567"))
        XCTAssertLessThan(top.lowerBound, middle.lowerBound)
        XCTAssertLessThan(middle.lowerBound, bottom.lowerBound)
        XCTAssertEqual(text.components(separatedBy: "MIDDLE CLIP3 23456").count, 2, "跨块重叠行不能重复")
    }

    func testBlankImageProducesEmptyTextAndCorruptImageFails() async throws {
        let blank = try await AppleVisionOCRClient().recognize(LocalOCRFixtures.image(lines: []))
        XCTAssertTrue(blank.isEmpty)
        do {
            _ = try await AppleVisionOCRClient().recognize(
                .init(kind: .image, text: "", representations: [.init(type: "public.png", data: Data([1, 2, 3]))]))
            XCTFail("损坏图片不能作为成功识别")
        } catch { XCTAssertTrue(error is LocalOCRError) }
    }

    func testTileCoverageAndPositionAwareDeduplication() {
        let rects = AppleVisionOCRClient.tileRects(width: 1200, height: 5000)
        XCTAssertEqual(rects.first?.minY, 0)
        XCTAssertEqual(rects.last?.maxY, 5000)
        for pair in zip(rects, rects.dropFirst()) { XCTAssertEqual(pair.0.maxY - pair.1.minY, 160) }
        let line = AppleVisionOCRClient.OCRLine.self
        let merged = AppleVisionOCRClient.merge([
            line.init(text: "same text", rect: CGRect(x: 20, y: 10, width: 200, height: 30), confidence: 0.7),
            line.init(text: "same text", rect: CGRect(x: 20, y: 12, width: 200, height: 30), confidence: 0.9),
            line.init(text: "same text", rect: CGRect(x: 20, y: 200, width: 200, height: 30), confidence: 0.9),
        ])
        XCTAssertEqual(merged.count, 2, "同一位置重复识别只保留一次，不同位置的相同文字必须保留")
        XCTAssertEqual(merged[0].confidence, 0.9)
    }
}

private actor LocalOCRStub: LocalOCRClient {
    nonisolated let cacheKey = "local:test:v1"
    private(set) var requests = 0
    private var pending: [CheckedContinuation<String, Error>] = []
    func recognize(_ content: ClipboardContent) async throws -> String {
        requests += 1
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }
    func finish(_ result: Result<String, Error>) { if !pending.isEmpty { pending.removeFirst().resume(with: result) } }
    func finishAll() {
        for request in pending { request.resume(throwing: CancellationError()) }
        pending.removeAll()
    }
}
private actor OCRRemoteSpy: AIClient {
    private(set) var requests = 0
    func complete(
        service: AIServiceConfiguration, apiKey: String, model: String, instruction: String, text: String, image: Data?
    ) async throws -> String {
        requests += 1
        return "remote result"
    }
}

private final class OCRTestCredentials: CredentialStore {
    func read(_ id: UUID) throws -> String { "" }
    func save(_ key: String, for id: UUID) throws {}
    func remove(_ id: UUID) throws {}
}

final class LocalOCRWorkflowTests: XCTestCase {
    @MainActor
    private func withState(_ body: (AppState, NSPasteboard, LocalOCRStub, OCRRemoteSpy) async throws -> Void)
        async throws
    {
        let name = "\(Clip3Identity.bundleIdentifier).local-ocr-tests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        let board = NSPasteboard(name: .init(name))
        let local = LocalOCRStub()
        let remote = OCRRemoteSpy()
        let state = AppState(
            defaults: defaults, pasteboard: board, storageDirectory: nil, aiClient: remote,
            credentialStore: OCRTestCredentials(), localOCRClient: local)
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
        }
        do { try await body(state, board, local, remote) } catch {
            state.ai.shutdown()
            await local.finishAll()
            throw error
        }
        state.ai.shutdown()
        await local.finishAll()
    }
    @MainActor
    private func copy(_ bytes: [UInt8], state: AppState, board: NSPasteboard) {
        // 控制器测试不运行解码；使用私有剪贴板中的不同字节建立稳定而不同的记录。
        board.clearContents()
        board.setData(Data(bytes), forType: .png)
        state.poll()
    }
    @MainActor
    private func eventually(_ condition: () async -> Bool) async {
        for _ in 0..<200 {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("任务未在预期时间内完成")
    }

    @MainActor
    func testLocalDefaultNeedsNoServiceAndOnlyNewImagesAreAutomaticallyProcessed() async throws {
        try await withState { state, board, local, remote in
            XCTAssertEqual(state.ai.settings.ocrEngine, .local)
            XCTAssertTrue(state.ai.canEnableAutomaticOCR)
            XCTAssertFalse(state.ai.settings.automaticOCR)
            state.setRecording(true)
            copy([1], state: state, board: board)
            state.ai.enableAutomaticOCR()
            XCTAssertNil(state.history.entries[0].ocr, "开启自动识别不能补扫旧历史")
            copy([2], state: state, board: board)
            await eventually { await local.requests == 1 }
            await local.finish(.success("本地截图里的内容"))
            await eventually { state.history.entries.first?.ocr?.status == .success }
            XCTAssertEqual(state.history.entries.first?.ocr?.engine, .local)
            XCTAssertEqual(state.history.search("本地 内容").count, 1)
            copy([2], state: state, board: board)
            try? await Task.sleep(nanoseconds: 40_000_000)
            let localCount = await local.requests
            let remoteCount = await remote.requests
            XCTAssertEqual(localCount, 1, "相同图片应复用已完成的结果")
            XCTAssertEqual(remoteCount, 0, "本地识别绝不能调用 AI 接口")
        }
    }

    @MainActor
    func testRemoteServiceDoesNotAffectLocalAutomationAndManualOverrideIsExplicit() async throws {
        try await withState { state, board, local, remote in
            state.setRecording(true)
            state.ai.enableAutomaticOCR()
            var service = AIServiceConfiguration()
            service.name = "Local endpoint stub"
            service.baseURL = "http://localhost/v1"
            service.visionModel = "vision"
            try state.ai.saveService(service, newKey: "")
            service = try XCTUnwrap(state.ai.settings.services.first)
            service.visionModel = "new-vision"
            try state.ai.saveService(service, newKey: "")
            XCTAssertTrue(state.ai.settings.automaticOCR, "远端配置变化不能关闭本地自动识别")
            let png = try XCTUnwrap(LocalOCRFixtures.image().representations.first?.data)
            copy(Array(png), state: state, board: board)
            await eventually { await local.requests == 1 }
            await local.finish(.success("local text"))
            await eventually { state.history.entries.first?.ocr?.status == .success }
            let before = await remote.requests
            XCTAssertEqual(before, 0, "已配置远端也不能自动上传本地识别的图片")
            state.ai.recognize(try XCTUnwrap(state.history.entries.first), engine: .visionModel)
            await eventually { state.history.entries.first?.ocr?.engine == .visionModel }
            XCTAssertEqual(state.history.entries.first?.ocr?.text, "remote result")
            XCTAssertEqual(state.ai.settings.ocrEngine, .local, "单张增强不能修改默认引擎")
            XCTAssertTrue(state.ai.settings.automaticOCR)
            copy([2], state: state, board: board)
            await eventually { await local.requests == 2 }
            await local.finish(.success("second local text"))
            await eventually { state.history.entries.first?.ocr?.status == .success }
            let after = await remote.requests
            XCTAssertEqual(after, 1, "只有明确的单张增强可以调用远端")
        }
    }

    @MainActor
    func testChangingEngineDisablesAutomaticUploadsAndRejectsOldResult() async throws {
        try await withState { state, board, local, remote in
            state.setRecording(true)
            state.ai.enableAutomaticOCR()
            copy([1], state: state, board: board)
            await eventually { await local.requests == 1 }
            state.ai.setOCREngine(.visionModel)
            XCTAssertFalse(state.ai.settings.automaticOCR)
            XCTAssertFalse(state.ai.canEnableAutomaticOCR)
            await local.finish(.success("late local text"))
            try? await Task.sleep(nanoseconds: 40_000_000)
            XCTAssertNotEqual(state.history.entries.first?.ocr?.text, "late local text")
            let remoteCount = await remote.requests
            XCTAssertEqual(remoteCount, 0, "切换到视觉模型不能自动上传")
        }
    }

    @MainActor
    func testDeletedImageCannotBeRestoredByLateLocalResult() async throws {
        try await withState { state, board, local, _ in
            state.setRecording(true)
            state.ai.enableAutomaticOCR()
            copy([1], state: state, board: board)
            await eventually { await local.requests == 1 }
            state.delete(try XCTUnwrap(state.history.entries.first?.id))
            await local.finish(.success("late text"))
            try? await Task.sleep(nanoseconds: 40_000_000)
            XCTAssertTrue(state.history.entries.isEmpty)
        }
    }

    @MainActor
    func testLocalFailureDoesNotUploadAndKeepsPreviousSearchText() async throws {
        try await withState { state, board, local, remote in
            state.setRecording(true)
            copy([1], state: state, board: board)
            let entry = try XCTUnwrap(state.history.entries.first)
            state.ai.recognize(entry)
            await eventually { await local.requests == 1 }
            await local.finish(.success("preserved text"))
            await eventually { state.history.entries.first?.ocr?.status == .success }
            state.ai.recognize(try XCTUnwrap(state.history.entries.first))
            await eventually { await local.requests == 2 }
            await local.finish(.failure(LocalOCRError.recognitionFailed))
            await eventually { state.history.entries.first?.ocr?.status == .failed }
            XCTAssertEqual(state.history.entries.first?.ocr?.text, "preserved text")
            XCTAssertEqual(state.history.entries.first?.ocr?.engine, .local)
            let remoteCount = await remote.requests
            XCTAssertEqual(remoteCount, 0)
        }
    }

    @MainActor
    func testManualLocalOCRStillRunsWhileRecordingIsPaused() async throws {
        try await withState { state, board, local, remote in
            state.setRecording(true)
            state.ai.enableAutomaticOCR()
            copy([1], state: state, board: board)
            await eventually { await local.requests == 1 }
            copy([2], state: state, board: board)
            state.setRecording(false)
            await local.finish(.success("cancelled automatic text"))
            await eventually { state.history.entries.last?.ocr?.status == .interrupted }
            let entry = try XCTUnwrap(state.history.entries.first)
            state.ai.recognize(entry)
            await eventually { await local.requests == 2 }
            await local.finish(.success("manual local text"))
            await eventually { state.history.entries.first?.ocr?.status == .success }
            XCTAssertEqual(state.history.entries.first?.ocr?.text, "manual local text")
            let remoteCount = await remote.requests
            XCTAssertEqual(remoteCount, 0)
        }
    }
}
