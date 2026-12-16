import XCTest

@testable import Clip3Core

final class LocalizationTests: XCTestCase {
    func testSystemLanguageResolutionAndExplicitOverride() {
        XCTAssertEqual(AppLanguage.resolve("system", preferredLanguages: ["zh-TW"]), .traditional)
        XCTAssertEqual(AppLanguage.resolve(nil, preferredLanguages: ["zh-Hant-HK"]), .traditional)
        XCTAssertEqual(AppLanguage.resolve(nil, preferredLanguages: ["zh-CN"]), .simplified)
        XCTAssertEqual(AppLanguage.resolve(nil, preferredLanguages: ["en-GB"]), .english)
        XCTAssertEqual(AppLanguage.resolve("en", preferredLanguages: ["zh-Hans"]), .english)
        XCTAssertEqual(AppLanguage.resolve("invalid", preferredLanguages: ["fr-FR"]), .english)
    }

    func testEnglishTraditionalAndSimplifiedLabels() {
        XCTAssertEqual(Localizer.string("设置", language: .english), "Settings")
        XCTAssertEqual(Localizer.string("设置", language: .traditional), "設定")
        XCTAssertEqual(Localizer.string("搜索历史内容", language: .traditional), "搜尋剪貼簿記錄")
        XCTAssertEqual(Localizer.string("设置", language: .simplified), "设置")
        XCTAssertEqual(Localizer.string("正在载入本地历史…", language: .traditional), "正在載入本地歷史…")
    }

    func testClip3SpellingAcrossLanguages() {
        // 数字 3 与产品名在同一基线上，不能随语言切换变成上标或旧名称。
        for language in [AppLanguage.simplified, .traditional, .english] {
            for key in ["Clip3 设置", "欢迎使用 Clip3", "退出 Clip3", "Clip3 剪贴板历史", "你好，Clip3。"] {
                XCTAssertTrue(Localizer.string(key, language: language).contains("Clip3"), key)
            }
        }
        XCTAssertEqual(Localizer.string("Clip3 设置", language: .english), "Clip3 Settings")
        XCTAssertEqual(Localizer.string("Clip3 设置", language: .traditional), "Clip3 設定")
    }

    func testInterpolationPreservesUserContentAndPercentCharacters() {
        XCTAssertEqual(
            Localizer.string("普通 %@ 条 · 固定 %@ 条", language: .english, arguments: ["100", "5"]), "100 recent · 5 pinned")
        XCTAssertEqual(
            Localizer.string("服务：%@", language: .english, arguments: ["私有服务 %@ 100%"]), "Service: 私有服务 %@ 100%")
        XCTAssertEqual(
            Localizer.string("not a translated user string", language: .traditional), "not a translated user string")
    }

    func testEveryEnglishCatalogEntryHasTranslationAndMatchingPlaceholders() {
        for key in Localizer.supportedKeys {
            let translated = Localizer.string(key, language: .english)
            XCTAssertFalse(translated.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }, key)
            XCTAssertEqual(key.components(separatedBy: "%@").count, translated.components(separatedBy: "%@").count, key)
            XCTAssertFalse(Localizer.string(key, language: .traditional).isEmpty, key)
        }
    }
}
