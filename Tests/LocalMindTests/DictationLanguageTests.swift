import XCTest
@testable import LocalMind

final class DictationLanguageTests: XCTestCase {
    private let supported = ["ar-SA", "de-AT", "de-CH", "de-DE", "en-AU", "en-GB", "en-US", "fr-CA", "fr-FR", "pt-BR", "pt-PT", "yue-CN", "zh-CN", "zh-HK", "zh-TW"]

    private func automatic(_ preferred: String...) -> String {
        DictationLanguage.resolve(chosen: "", preferred: preferred, supported: supported)
    }

    func testItListensInTheMacsLanguage() {
        XCTAssertEqual(automatic("de-DE", "en-US"), "de-DE")
        XCTAssertEqual(automatic("en-GB"), "en-GB")
    }

    func testARegionWithoutItsOwnVariantUsesTheMainOne() {
        XCTAssertEqual(automatic("en-BG"), "en-US")
        XCTAssertEqual(automatic("de-BG"), "de-DE")
        XCTAssertEqual(automatic("fr"), "fr-FR")
        XCTAssertEqual(automatic("zh-Hans-SG"), "zh-CN")
        XCTAssertEqual(automatic("zh-Hant-TW"), "zh-TW")
    }

    func testALanguageThatCantBeRecognisedLeavesItToTheNext() {
        XCTAssertEqual(automatic("bg-BG", "de-DE"), "de-DE")
        XCTAssertEqual(automatic("bg-BG"), "en-US")
    }

    func testTheChosenLanguageWinsWhileItsSupported() {
        XCTAssertEqual(DictationLanguage.resolve(chosen: "fr-CA", preferred: ["de-DE"], supported: supported), "fr-CA")
        XCTAssertEqual(DictationLanguage.resolve(chosen: "xx-XX", preferred: ["de-DE"], supported: supported), "de-DE")
        XCTAssertEqual(DictationLanguage.resolve(chosen: "", preferred: ["de_DE"], supported: ["de_DE"]), "de-DE")
    }
}
