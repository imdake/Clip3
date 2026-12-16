import Foundation
import XCTest

@testable import Clip3Core

final class OCRSettingsTests: XCTestCase {
    func testLegacySettingsPreserveExistingRemoteAutomaticConsent() throws {
        var original = AISettings()
        original.visionServiceID = UUID()
        for automatic in [false, true] {
            original.automaticOCR = automatic
            var object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
            object.removeValue(forKey: "ocrEngine")
            let migrated = try JSONDecoder().decode(
                AISettings.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertEqual(migrated.ocrEngine, automatic ? .visionModel : .local)
            XCTAssertEqual(migrated.automaticOCR, automatic)
        }
    }

    func testOCRSourceRoundTripAndLegacyHistoryCompatibility() throws {
        let local = OCRRecord(status: .success, text: "本地文字", cacheKey: "local:vision:r3", engine: .local)
        XCTAssertEqual(try JSONDecoder().decode(OCRRecord.self, from: JSONEncoder().encode(local)), local)
        let legacy = OCRRecord(status: .success, text: "旧文字", cacheKey: "old-remote")
        let decoded = try JSONDecoder().decode(OCRRecord.self, from: JSONEncoder().encode(legacy))
        XCTAssertNil(decoded.engine)
        XCTAssertEqual(decoded.sourceLabel, OCREngine.visionModel.title)
        XCTAssertEqual(decoded.text, "旧文字")
    }
}
