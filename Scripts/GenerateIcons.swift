import AppKit
import Foundation

/// 仅使用项目的矢量定义。参数为输出目录，默认不会改写工程的资产目录。
@main
enum GenerateIcons {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            FileHandle.standardError.write(Data("Usage: clip3-generate-icons <output directory>\n".utf8))
            exit(2)
        }
        let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let iconset = destination.appendingPathComponent("Clip3.iconset", isDirectory: true)
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let suffix = scale == 2 ? "@2x" : ""
                let name = "icon_\(points)x\(points)\(suffix).png"
                let png = try render(pixels: points * scale, draw: Clip3Brand.drawApplicationIcon)
                try png.write(to: iconset.appendingPathComponent(name), options: .atomic)
                if points * scale == 1024 {
                    try png.write(to: destination.appendingPathComponent("Clip3-1024.png"), options: .atomic)
                }
            }
        }

        // 仅作核对用，不把模板预览混入 AppIcon.appiconset 或 .iconset。
        // 直接调用应用使用的 NSImage 绘图闭包，防止预览与实际托盘图标出现差异。
        for paused in [false, true] {
            let image = Clip3Brand.statusImage(paused: paused)
            let state = paused ? "Paused" : "Recording"
            for scale in [1, 2] {
                let suffix = scale == 2 ? "@2x" : ""
                let png = try render(pixels: 16 * scale) { image.draw(in: $0) }
                try png.write(to: destination.appendingPathComponent("Clip3-\(state)\(suffix).png"), options: .atomic)
            }
        }
    }

    private static func render(pixels: Int, draw: (NSRect) -> Void) throws -> Data {
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { throw CocoaError(.fileWriteUnknown) }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        draw(NSRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }
}
