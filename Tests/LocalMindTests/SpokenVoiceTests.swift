import AVFoundation
import XCTest
@testable import LocalMind

final class SpokenVoiceTests: XCTestCase {

    func testAVoiceReadsItsOwnLanguage() {
        XCTAssertTrue(SpokenVoice.reads("en-GB", "en"))
        XCTAssertFalse(SpokenVoice.reads("en-GB", "de"))
        XCTAssertTrue(SpokenVoice.reads("zh-CN", "zh-Hans"))
        XCTAssertFalse(SpokenVoice.reads("zh-CN", "zh-Hant"))
        XCTAssertTrue(SpokenVoice.reads("zh-TW", "zh-Hant"))
        XCTAssertTrue(SpokenVoice.reads("ja-JP", "ja"))
    }

    func testTheChosenVoiceReadsOnlyItsLanguage() throws {
        let english = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        let chosen = try XCTUnwrap(english.last, "no English voices on this Mac")
        let text = "The weather is lovely today, so let us go for a walk in the park."
        XCTAssertEqual(VoiceManager.voice(for: text, chosen: chosen)?.identifier, chosen.identifier)
        let german = VoiceManager.voice(for: "Das Wetter ist heute schön, also gehen wir im Park spazieren.", chosen: chosen)
        XCTAssertNotEqual(german?.identifier, chosen.identifier)
    }

    func testSpeedStaysWithinReason() throws {
        let suite = "SpokenVoiceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SpokenVoice.rate(defaults: defaults), 0.5)
        defaults.set(0.6, forKey: SpokenVoice.rateKey)
        XCTAssertEqual(SpokenVoice.rate(defaults: defaults), 0.6, accuracy: 0.001)
        defaults.set(5.0, forKey: SpokenVoice.rateKey)
        XCTAssertEqual(SpokenVoice.rate(defaults: defaults), 0.65, accuracy: 0.001)
        XCTAssertNil(SpokenVoice.chosen(defaults: defaults))
    }

    func testVoicesAreOfferedInTheMacsLanguagesFirst() {
        let languages = SpokenVoice.choices(languages: ["fr-FR"]).map { String($0.language.prefix(2)) }
        XCTAssertTrue(Set(languages).isSubset(of: ["fr", "en"]))
        if let lastFrench = languages.lastIndex(of: "fr"), let firstEnglish = languages.firstIndex(of: "en") {
            XCTAssertLessThan(lastFrench, firstEnglish)
        }
    }

    func testALoginLaunchIsToldApart() {
        func event(_ property: OSType?) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(
                eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
                targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
            )
            if let property { event.setParam(NSAppleEventDescriptor(enumCode: property), forKeyword: AEKeyword(keyAEPropData)) }
            return event
        }
        XCTAssertTrue(OpenAtLogin.isLoginLaunch(event(OSType(keyAELaunchedAsLogInItem))))
        XCTAssertFalse(OpenAtLogin.isLoginLaunch(event(nil)))
        XCTAssertFalse(OpenAtLogin.isLoginLaunch(nil))
    }
}
