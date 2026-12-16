import XCTest

@testable import Clip3Core

final class PasteAccessTests: XCTestCase {
    /// 两种插入机制的权限边界不同，单独具备按键权限时两种都禁止。
    func testDirectInsertionAndUnicodeEventsHaveSeparatePermissions() {
        for accessibility in [false, true] {
            for postEvent in [false, true] {
                let status = PasteAccessStatus(accessibility: accessibility, postEvent: postEvent)
                XCTAssertEqual(status.canInsert, accessibility)
                XCTAssertEqual(status.canTypeCharacters, accessibility && postEvent)
            }
        }
    }
}
