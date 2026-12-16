import AppKit
import Clip3Core
import SwiftUI
import XCTest

@testable import Clip3

final class FilterControlTests: XCTestCase {
    /// 先由 AppKit 在实际布局中命中按钮，再调用原生的 performClick。
    /// 无需唤起 Clip3、鼠标事件循环或系统剪贴板，也不会污染用户当前的输入焦点。
    @MainActor
    func testOneClickOnUnselectedIconsAndGapsChangesFilter() throws {
        var selections: [HistoryFilter] = []
        let panel = HistoryPanel(
            contentRect: NSRect(x: 0, y: 0, width: 110, height: 36),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let host = NSHostingView(rootView: HistoryFilterControl(selection: .all) { selections.append($0) })
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.fittingSize, NSSize(width: 110, height: 36))
        // 每个逻辑点都必须落在自己的筛选按钮上，包括上下留白和未选中按钮的透明区。
        for y in 0..<36 {
            for x in 0..<110 {
                let point = NSPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                let hit = try XCTUnwrap(host.hitTest(point) as? NSButton, "漏掉点击区域 \(point)")
                let filter = HistoryFilter.allCases[(x + 1) / 28]
                XCTAssertEqual(hit.accessibilityIdentifier(), "historyTypeFilter." + filter.rawValue)
            }
        }
        // 原来每条 2pt 空隙取左右两个落点，分别应当触发相邻的两个按钮。
        let points: [(CGFloat, CGFloat, HistoryFilter)] = [
            (41, 18, .text), (56, 1, .image), (109, 35, .richText),
            (26.5, 13, .all), (27.5, 13, .text), (54.5, 13, .text),
            (55.5, 13, .image), (82.5, 13, .image), (83.5, 13, .richText),
        ]
        for (x, y, expected) in points {
            selections.removeAll()
            let location = NSPoint(x: x, y: y)
            let button = try XCTUnwrap(host.hitTest(location) as? NSButton, "\(location)")
            XCTAssertTrue(button.acceptsFirstMouse(for: nil))
            XCTAssertEqual(button.accessibilityIdentifier(), "historyTypeFilter." + expected.rawValue)
            XCTAssertEqual(button.accessibilityLabel(), expected.title)
            XCTAssertEqual(button.isAccessibilitySelected(), expected == .all)
            button.performClick(nil)
            XCTAssertEqual(selections, [expected], "点按 \(location) 应且仅应触发一次筛选")
        }
    }
}
