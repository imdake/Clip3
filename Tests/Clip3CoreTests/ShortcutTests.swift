import XCTest

@testable import Clip3Core

final class ShortcutTests: XCTestCase {
    func testDefaultAndSettingsRoundTrip() throws {
        let shortcut = GlobalShortcut.default
        XCTAssertNil(shortcut.validationError)
        XCTAssertEqual(shortcut.display, "⌥V")
        XCTAssertEqual(try JSONDecoder().decode(GlobalShortcut.self, from: JSONEncoder().encode(shortcut)), shortcut)
    }

    func testRejectsTypingAndSystemShortcuts() {
        XCTAssertNotNil(GlobalShortcut(keyCode: 9, modifiers: [], keyLabel: "V").validationError)
        XCTAssertNotNil(GlobalShortcut(keyCode: 9, modifiers: .shift, keyLabel: "V").validationError)
        XCTAssertNotNil(GlobalShortcut(keyCode: 9, modifiers: .command, keyLabel: "V").validationError)
        XCTAssertNotNil(GlobalShortcut(keyCode: 48, modifiers: [.command, .shift], keyLabel: "⇥").validationError)
        XCTAssertNil(GlobalShortcut(keyCode: 9, modifiers: [.control, .option], keyLabel: "V").validationError)
    }
}
