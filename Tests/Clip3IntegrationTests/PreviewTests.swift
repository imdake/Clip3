import AppKit
import XCTest

@testable import Clip3

final class PreviewTests: XCTestCase {
    /// 使用内存图片验证长图缩放，不读取用户历史或修改系统剪贴板。
    /// 适应模式应随窗口改变，手动设为原始大小后必须保持 100%，不能被 layout 回弹。
    @MainActor
    func testFitAndManualZoomSurviveLayout() {
        let scroll = ImagePreviewScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        scroll.setImage(NSImage(size: NSSize(width: 1000, height: 2000)))
        scroll.layoutSubtreeIfNeeded()
        scroll.apply(.fit)
        XCTAssertGreaterThan(scroll.magnification, 0)
        XCTAssertLessThanOrEqual(scroll.magnification, 0.2)
        scroll.apply(.actual)
        scroll.frame.size = NSSize(width: 700, height: 500)
        scroll.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroll.magnification, 1, accuracy: 0.001)
        scroll.apply(.in)
        XCTAssertEqual(scroll.magnification, 1.25, accuracy: 0.001)
        scroll.apply(.out)
        XCTAssertEqual(scroll.magnification, 1, accuracy: 0.001)
        scroll.apply(.fit)
        XCTAssertLessThanOrEqual(scroll.magnification, 0.25)
    }

    @MainActor
    func testZoomIsBounded() {
        let scroll = ImagePreviewScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        scroll.setImage(NSImage(size: NSSize(width: 1000, height: 2000)))
        scroll.apply(.actual)
        for _ in 0..<80 { scroll.apply(.in) }
        XCTAssertEqual(scroll.magnification, scroll.maxMagnification, accuracy: 0.001)
        for _ in 0..<100 { scroll.apply(.out) }
        XCTAssertEqual(scroll.magnification, scroll.minMagnification, accuracy: 0.001)
    }
}
