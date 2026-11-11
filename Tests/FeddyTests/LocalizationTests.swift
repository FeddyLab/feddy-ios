import SwiftUI
import XCTest
@testable import Feddy

final class LocalizationTests: XCTestCase {
    private func table(_ localization: String) throws -> [String: String] {
        let path = try XCTUnwrap(
            Bundle.module.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: localization),
            "no strings for \(localization)"
        )
        return try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
    }

    func testEveryLanguageHasEveryKey() throws {
        let english = try table("en")
        let languages = Bundle.module.localizations.filter { $0 != "Base" }
        XCTAssertEqual(languages.count, 17)
        for language in languages {
            let strings = try table(language)
            XCTAssertEqual(Set(strings.keys), Set(english.keys), language)
            for (key, value) in strings {
                XCTAssertFalse(value.isEmpty, "\(language) \(key)")
                // A format string keeps its placeholder, or the name is lost.
                XCTAssertEqual(value.components(separatedBy: "%@").count, english[key]!.components(separatedBy: "%@").count, "\(language) \(key)")
            }
        }
    }

    func testDeviceLanguagePicksTheSameTableTheServerWould() {
        func pick(_ preferences: [String]) -> String? {
            Bundle.preferredLocalizations(from: Bundle.module.localizations, forPreferences: preferences).first
        }
        XCTAssertEqual(pick(["zh-Hans-CN"]), "zh-Hans")
        XCTAssertEqual(pick(["zh-Hant-TW"]), "zh-Hant")
        XCTAssertEqual(pick(["ar-SA"]), "ar")
        XCTAssertEqual(pick(["id-ID"]), "id")
        XCTAssertEqual(pick(["th-TH"]), "th")
        XCTAssertEqual(pick(["sv-SE", "en-US"]), "en")
    }

    func testMessageDirectionFollowsItsFirstLetter() {
        XCTAssertEqual("كيف أزامن النصوص؟".writingDirection, .rightToLeft)
        XCTAssertEqual("2 كيف".writingDirection, .rightToLeft)
        XCTAssertEqual("How do I sync? شكرا".writingDirection, .leftToRight)
        XCTAssertEqual("안녕하세요, 잘 받았습니다".writingDirection, .leftToRight)
    }
}
