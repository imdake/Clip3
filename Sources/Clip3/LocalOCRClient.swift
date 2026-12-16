import Foundation
import ImageIO
import Vision

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 在设备上从历史原件提取文字。识别器可跨执行器调用，测试可注入可控的异步实现。
protocol LocalOCRClient: Sendable {
    /// 标识当前识别策略。修改影响识别结果的参数时，应同步更新此值。
    var cacheKey: String { get }

    /// 未检测到文字时返回空字符串，解码或识别失败时抛出错误，便于区分空白图片与可重试的失败。
    func recognize(_ content: ClipboardContent) async throws -> String
}

enum LocalOCRError: LocalizedError {
    case invalidImage, recognitionFailed
    var errorDescription: String? {
        switch self {
        case .invalidImage: return L("图片无法解码，无法进行本地识别。")
        case .recognitionFailed: return L("本地识别未完成，请重试或更换图片。")
        }
    }
}

/// 使用 Apple Vision 在本机逐块识别长截图，无需网络或服务凭证。
///
/// 先限制解码副本的宽度、像素总量和最长边，再沿纵向切片，保留小字细节。
/// 每块使用独立的自动释放池，避免临时对象积累到整张截图处理完毕。
struct AppleVisionOCRClient: LocalOCRClient {
    var cacheKey: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return
            "local:vision:r3:accurate:hans-hant-en:no-correction:tile2048-overlap160:v1:os\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    func recognize(_ content: ClipboardContent) async throws -> String {
        let worker = Task.detached(priority: .utility) { try Self.recognizeSynchronously(content) }
        // detached 不继承调用方的取消，因此显式转发。Vision 当前分块可执行完，
        // 随后立即检查取消并停止后续块；业务层还会检查 token，拒绝过期结果。
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func recognizeSynchronously(_ content: ClipboardContent) throws -> String {
        try Task.checkCancellation()
        let image = try decode(content)
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false  // 避免把代码、地址或编号自动“纠正”成普通词语。
        request.automaticallyDetectsLanguage = true
        let supported = try request.supportedRecognitionLanguages()
        let languages = ["zh-Hans", "zh-Hant", "en-US"].filter { supported.contains($0) }
        request.recognitionLanguages = languages.isEmpty ? supported : languages
        request.minimumTextHeight = 0  // 不主动过滤长截图中的小字。
        var lines: [OCRLine] = []
        for rect in tileRects(width: image.width, height: image.height) {
            try Task.checkCancellation()
            let observations: [OCRLine] = try autoreleasepool {
                guard let tile = image.cropping(to: rect) else { throw LocalOCRError.invalidImage }
                do { try VNImageRequestHandler(cgImage: tile, options: [:]).perform([request]) } catch {
                    throw LocalOCRError.recognitionFailed
                }
                return (request.results ?? []).compactMap { observation in
                    guard let candidate = observation.topCandidates(1).first,
                        !candidate.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else { return nil }
                    let box = observation.boundingBox
                    // Vision 的原点在左下，CGImage 分块坐标按左上开始，统一到整张图的像素位置。
                    return OCRLine(
                        text: candidate.string,
                        rect: CGRect(
                            x: rect.minX + box.minX * rect.width,
                            y: rect.minY + (1 - box.maxY) * rect.height,
                            width: box.width * rect.width, height: box.height * rect.height),
                        confidence: candidate.confidence)
                }
            }
            lines.append(contentsOf: observations)
        }
        try Task.checkCancellation()
        return merge(lines).map(\.text).joined(separator: "\n")
    }

    /// 通过图像元数据计算识别副本的缩放比例，原件始终保留。
    /// 宽高按同一比例变化，面积随比例的平方变化，因此总像素预算要先开平方。
    private static func decode(_ content: ClipboardContent) throws -> CGImage {
        let data =
            content.representations.first { $0.type == "public.png" }?.data
            ?? content.representations.first { $0.type == "public.tiff" }?.data
        guard let data,
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = info[kCGImagePropertyPixelWidth] as? Double,
            let height = info[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0
        else { throw LocalOCRError.invalidImage }
        let scale = min(1, 2_560 / width, sqrt(32_000_000 / (width * height)), 65_536 / max(width, height))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(max(width, height) * scale)),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw LocalOCRError.invalidImage
        }
        return image
    }

    /// 纵向重叠避免文字恰好落在切片边缘被截断；末块无需补白，不做有损压缩。
    static func tileRects(width: Int, height: Int) -> [CGRect] {
        guard width > 0, height > 0 else { return [] }
        var result: [CGRect] = []
        var y = 0
        while y < height {
            let tileHeight = min(2_048, height - y)
            result.append(CGRect(x: 0, y: y, width: width, height: tileHeight))
            if y + tileHeight == height { break }
            y += 2_048 - 160
        }
        return result
    }

    /// 行框统一使用解码副本的像素坐标，原点在左上角，跨分块时可直接比较位置。
    struct OCRLine {
        let text: String
        let rect: CGRect
        let confidence: Float
    }

    /// 仅在交叠面积超过较小行框的一半，且文本相同或存在足够长的包含关系时去重。
    ///
    /// 用较小行框的面积作分母，让切片边缘截断的短行也能匹配完整行。优先保留
    /// 更长的候选，文字完全相同时比较置信度。最后按位置排序，不推断多栏阅读顺序。
    static func merge(_ input: [OCRLine]) -> [OCRLine] {
        var unique: [OCRLine] = []
        for line in input {
            let normalized = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let index = unique.firstIndex(where: { previous in
                let other = previous.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let area = min(line.rect.width * line.rect.height, previous.rect.width * previous.rect.height)
                let overlap = line.rect.intersection(previous.rect)
                let sameText =
                    normalized == other
                    || (min(normalized.count, other.count) >= 4
                        && (normalized.contains(other) || other.contains(normalized)))
                return area > 0 && !overlap.isNull && overlap.width * overlap.height / area > 0.5 && sameText
            }) {
                let previous = unique[index]
                if line.text.count > previous.text.count
                    || (line.text == previous.text && line.confidence > previous.confidence)
                {
                    unique[index] = line
                }
            } else {
                unique.append(line)
            }
        }
        return unique.sorted {
            if $0.rect.minY != $1.rect.minY { return $0.rect.minY < $1.rect.minY }
            return $0.rect.minX < $1.rect.minX
        }
    }
}
