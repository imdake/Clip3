import AppKit
import ImageIO

#if SWIFT_PACKAGE
import Clip3Core
#endif

/// 将 AppKit 剪贴板项目转换成历史原件，并派生列表缩略图、预览图和远端识别图片。
///
/// 一次复制可能同时提供多个格式。保留可读取的受支持表示，独立提取可搜索的文字，
/// 让目标应用在粘贴时自行选择格式。
enum ClipboardCodec {
    static let supportedTypes: [NSPasteboard.PasteboardType] = [.string, .html, .rtf, .png, .tiff]
    static let maximumBytes = 20 * 1_024 * 1_024

    /// 读取单个项目。所有表示的总大小共用 20 MiB 配额，超限时跳过整个项目。
    ///
    /// 图片优先于富文本，富文本优先于普通文字。分类只影响展示与筛选。
    /// 调用方负责在读取前检查敏感标记，读取后复核剪贴板版本。
    @MainActor
    static func read(_ pasteboard: NSPasteboard) -> ClipboardContent? {
        guard let items = pasteboard.pasteboardItems, items.count == 1, let item = items.first else { return nil }
        var representations: [PayloadRepresentation] = []
        var total = 0
        for type in supportedTypes where item.types.contains(type) {
            guard let data = item.data(forType: type) else { continue }
            total += data.count
            guard total <= maximumBytes else { return nil }
            representations.append(.init(type: type.rawValue, data: data))
        }
        guard !representations.isEmpty else { return nil }
        let hasImage = item.types.contains(.png) || item.types.contains(.tiff)
        let hasRichText = item.types.contains(.rtf) || item.types.contains(.html)
        let text =
            item.string(forType: .string)
            ?? item.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil)?.string }
            ?? item.string(forType: .html).map(searchableHTML)
            ?? ""
        guard hasImage || hasRichText || !text.isEmpty else { return nil }
        return .init(
            kind: hasImage ? .image : (hasRichText ? .richText : .text), text: text, representations: representations)
    }

    /// 纯文本和 RTF 都不可用时，从 HTML 中提取搜索文字，避免渲染外部资源。
    /// 这里只处理常见标签与实体，结果只作文字使用，不可当作已清理的 HTML 渲染。
    static func searchableHTML(_ html: String) -> String {
        var text = html.replacingOccurrences(
            of: "(?is)<(script|style)\\b[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)<(?:br\\s*/?|/p|/div|/li)>", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        for (entity, replacement) in [
            ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&"),
        ] {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 使用 ImageIO 直接下采样，不先解码原尺寸大图。缩略图只用于显示，回放保留原图。
    static func thumbnail(_ content: ClipboardContent, maximumDimension: Int = 240) -> CGImage? {
        let data =
            content.representations.first { $0.type == NSPasteboard.PasteboardType.png.rawValue }?.data
            ?? content.representations.first { $0.type == NSPasteboard.PasteboardType.tiff.rawValue }?.data
        guard let data,
            let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
    }

    /// 为远端视觉模型生成 PNG 副本，默认将最长边限制在 4096 像素。
    /// 用户选择原分辨率时只做格式转换。两种方式都按 PNG 编码后的字节数检查
    /// 10 MiB 上限，超限时抛出 `AIError.tooLarge`。本地识别有独立的解码与分块策略。
    static func ocrPNG(_ content: ClipboardContent, originalResolution: Bool) throws -> Data {
        let data =
            content.representations.first { $0.type == NSPasteboard.PasteboardType.png.rawValue }?.data
            ?? content.representations.first { $0.type == NSPasteboard.PasteboardType.tiff.rawValue }?.data
        guard let data,
            let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { throw AIError.invalidResponse }
        let image: CGImage?
        if originalResolution {
            image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        } else {
            image = thumbnail(content, maximumDimension: 4_096)
        }
        guard let image else { throw AIError.invalidResponse }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            throw AIError.invalidResponse
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw AIError.invalidResponse }
        guard output.length <= 10 * 1_024 * 1_024 else { throw AIError.tooLarge }
        return output as Data
    }

    /// 独立预览比列表缩略图使用更高分辨率，同时限制解码总像素数避免超长图耗尽内存。
    /// 仅显示副本下采样，磁盘原图与复制回放的字节完全不受影响。
    static func previewImage(_ content: ClipboardContent) -> CGImage? {
        let data =
            content.representations.first { $0.type == NSPasteboard.PasteboardType.png.rawValue }?.data
            ?? content.representations.first { $0.type == NSPasteboard.PasteboardType.tiff.rawValue }?.data
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Double,
            let height = properties[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0
        else { return nil }
        let factor = min(1, sqrt(32_000_000 / (width * height)), 20_000 / max(width, height))
        return thumbnail(content, maximumDimension: max(1, Int(max(width, height) * factor)))
    }
}
