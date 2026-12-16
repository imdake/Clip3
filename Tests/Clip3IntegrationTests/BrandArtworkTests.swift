import AppKit
import XCTest

@testable import Clip3

final class BrandArtworkTests: XCTestCase {
    /// 离屏绘制，不创建菜单栏项目，也不改变用户当前的记录状态。
    @MainActor
    private func render(_ side: Int, draw: (NSRect) -> Void) throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let rect = NSRect(x: 0, y: 0, width: side, height: side)
        context.cgContext.clear(rect)
        draw(rect)
        return bitmap
    }

    @MainActor
    func testMenuImagesHaveDistinctMarksAndStableSize() throws {
        for scale in [1, 2] {
            for paused in [false, true] {
                let image = Clip3Brand.statusImage(paused: paused)
                XCTAssertEqual(image.size, NSSize(width: 16, height: 16))
                XCTAssertTrue(image.isTemplate)
                XCTAssertEqual(image.accessibilityDescription, "Clip3")
                let bitmap = try render(16 * scale) { image.draw(in: $0) }
                // 从画布左下角按 1pt 方格采样。位图行从顶部计数，2x 时对四个像素取平均，
                // 避免把某个抗锯齿像素的精确颜色当作图形是否存在的依据。
                func alpha(_ x: Int, _ y: Int) -> CGFloat {
                    var sum: CGFloat = 0
                    for dx in 0..<scale {
                        for dy in 0..<scale {
                            sum += bitmap.colorAt(x: x * scale + dx, y: (15 - y) * scale + dy)?.alphaComponent ?? 0
                        }
                    }
                    return sum / CGFloat(scale * scale)
                }
                for y in 0..<16 {
                    XCTAssertLessThan(alpha(0, y) + alpha(15, y), 0.05)
                }
                if paused {
                    XCTAssertLessThan(alpha(7, 6), 0.5, "两根竖线应分开")
                    for x in [6, 9] {
                        for y in 5...7 { XCTAssertGreaterThan(alpha(x, y), 0.6, "暂停竖线") }
                    }
                } else {
                    XCTAssertLessThan(alpha(7, 8), 0.15, "两眼之间留白")
                    XCTAssertGreaterThan(alpha(7, 5), 0.2, "双弧在中央相接")
                    for x in [6, 9] {
                        XCTAssertGreaterThan(alpha(x, 8), 0.3, "眼睛")
                        XCTAssertLessThan(alpha(x, 6), 0.15, "眼睛与嘴分开")
                        XCTAssertGreaterThan(alpha(x, 4), 0.25, "笑脸两侧的弧线")
                    }
                }
            }
        }
    }

    @MainActor
    func testApplicationIconHasPaperAndPaleBlueFold() throws {
        let bitmap = try render(256) { Clip3Brand.drawApplicationIcon(in: $0) }
        // 使用 1024 单位设计坐标，折角与底板分别在右下斜边的两侧采样。
        func pixel(_ x: Int, _ y: Int) throws -> NSColor {
            try XCTUnwrap(bitmap.colorAt(x: x / 4, y: 255 - y / 4)?.usingColorSpace(.sRGB))
        }
        for x in [0, 1023] {
            for y in [0, 1023] { XCTAssertLessThan(try pixel(x, y).alphaComponent, 0.05) }
        }
        let paper = try pixel(512, 300)
        let fold = try pixel(650, 300)
        let tile = try pixel(710, 250)
        XCTAssertGreaterThan(min(paper.redComponent, paper.greenComponent, paper.blueComponent), 0.9)
        XCTAssertGreaterThan(fold.blueComponent, fold.redComponent + 0.08)
        XCTAssertGreaterThan(fold.greenComponent, tile.greenComponent + 0.1)
        XCTAssertLessThan(fold.redComponent, paper.redComponent - 0.08)
    }
}
