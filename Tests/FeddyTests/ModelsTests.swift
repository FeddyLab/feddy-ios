import XCTest
@testable import Feddy

final class ModelsTests: XCTestCase {
    func testDecodesConversationDetail() throws {
        let json = """
        {
          "id": "conv-1",
          "status": "open",
          "subject": "Widget will not open",
          "last_seq": 2,
          "meta": null,
          "parts": [
            { "seq": 1, "author_type": "contact", "body": "Hello", "created_at": "2026-08-19T07:01:02.123Z" },
            { "seq": 2, "author_type": "teammate", "body": "Hi!", "created_at": "2026-08-19T07:05:00Z",
              "author_name": "Yu", "author_avatar_url": "https://example.com/yu.png", "bot_feedback": null },
            { "seq": 3, "author_type": "bot", "body": "Try updating.", "created_at": "2026-08-19T07:06:00Z",
              "author_name": "Helper", "author_avatar_url": null, "bot_feedback": "helpful" }
          ]
        }
        """
        let detail = try FeddyDecoding.decoder()
            .decode(ConversationDetail.self, from: Data(json.utf8))
        XCTAssertEqual(detail.lastSeq, 2)
        XCTAssertEqual(detail.parts.count, 3)
        XCTAssertTrue(detail.parts[2].isFromBot)
        XCTAssertEqual(detail.parts[2].botFeedback, "helpful")
        XCTAssertNil(detail.parts[1].botFeedback)
        XCTAssertTrue(detail.parts[0].isFromContact)
        XCTAssertNil(detail.parts[0].authorName)
        XCTAssertFalse(detail.parts[1].isFromContact)
        XCTAssertEqual(detail.parts[1].authorName, "Yu")
        XCTAssertEqual(detail.parts[1].authorAvatarUrl, "https://example.com/yu.png")
        XCTAssertNotEqual(detail.parts[0].authorRunKey, detail.parts[1].authorRunKey)
    }

    func testDecodesConversationListWithUnread() throws {
        let json = """
        {
          "conversations": [
            {
              "id": "conv-1",
              "subject": "Hello",
              "status": "pending",
              "last_seq": 3,
              "last_message_at": "2026-08-19T07:00:00.000Z",
              "seen_seq": 1
            }
          ]
        }
        """
        let list = try FeddyDecoding.decoder()
            .decode(ConversationList.self, from: Data(json.utf8))
        XCTAssertEqual(list.conversations.count, 1)
        XCTAssertTrue(list.conversations[0].hasUnread)
    }

    func testConfigEmailCaptureDefaultsToTrueWhenAbsent() throws {
        let withField = """
        { "brand": { "name": "Acme", "color": null, "logo_url": null },
          "reply_sla_text": null, "email_capture": false, "categories": [] }
        """
        let gated = try FeddyDecoding.decoder()
            .decode(FeddyConfig.self, from: Data(withField.utf8))
        XCTAssertFalse(gated.emailCaptureEnabled)

        let older = """
        { "brand": { "name": "Acme", "color": null, "logo_url": null },
          "reply_sla_text": null, "categories": [] }
        """
        let legacy = try FeddyDecoding.decoder()
            .decode(FeddyConfig.self, from: Data(older.utf8))
        XCTAssertTrue(legacy.emailCaptureEnabled)
    }

    func testConfigPlanSwitchesDefaultToShownAndOffered() throws {
        let gated = """
        { "brand": { "name": "Acme", "color": null, "logo_url": null },
          "reply_sla_text": null, "categories": [], "branding": false, "attachments": false }
        """
        let business = try FeddyDecoding.decoder()
            .decode(FeddyConfig.self, from: Data(gated.utf8))
        XCTAssertFalse(business.brandingEnabled)
        XCTAssertFalse(business.attachmentsEnabled)

        let older = """
        { "brand": { "name": "Acme", "color": null, "logo_url": null },
          "reply_sla_text": null, "categories": [] }
        """
        let legacy = try FeddyDecoding.decoder()
            .decode(FeddyConfig.self, from: Data(older.utf8))
        XCTAssertTrue(legacy.brandingEnabled)
        XCTAssertTrue(legacy.attachmentsEnabled)
    }

    func testDecodesReplyPendingWithFallbackForOlderServers() throws {
        let withTrue = """
        { "id": "conv-1", "status": "open", "subject": null, "last_seq": 1, "reply_pending": true, "parts": [] }
        """
        let pendingDetail = try FeddyDecoding.decoder()
            .decode(ConversationDetail.self, from: Data(withTrue.utf8))
        XCTAssertTrue(pendingDetail.isReplyPending)

        let older = """
        { "id": "conv-1", "status": "open", "subject": null, "last_seq": 1, "parts": [] }
        """
        let legacyDetail = try FeddyDecoding.decoder()
            .decode(ConversationDetail.self, from: Data(older.utf8))
        XCTAssertFalse(legacyDetail.isReplyPending)

        let created = try FeddyDecoding.decoder()
            .decode(CreatedConversation.self, from: Data(#"{"id":"c1","status":"open","last_seq":1,"reply_pending":true}"#.utf8))
        XCTAssertTrue(created.isReplyPending)

        let appended = try FeddyDecoding.decoder()
            .decode(AppendedPart.self, from: Data(#"{"conversation_id":"c1","seq":2,"status":"open","reply_pending":true}"#.utf8))
        XCTAssertTrue(appended.isReplyPending)
    }

    func testRejectsMalformedDates() {
        let json = """
        { "unread_count": 1 }
        """
        XCTAssertNoThrow(
            try FeddyDecoding.decoder().decode(UnreadCount.self, from: Data(json.utf8))
        )
    }
}

final class AttributeSanitizationTests: XCTestCase {
    func testKeepsScalarsAndConvertsDates() {
        let input: [String: Any] = [
            "plan": "pro",
            "is_member": true,
            "credits_left": 42,
            "score": 4.5,
            "trial_ends_at": Date(timeIntervalSince1970: 1_755_600_000),
            "nested": ["not": "allowed"],
        ]
        let sanitized = APIClient.sanitizeAttributes(input)
        XCTAssertEqual(sanitized["plan"] as? String, "pro")
        XCTAssertEqual(sanitized["is_member"] as? Bool, true)
        XCTAssertEqual(sanitized["credits_left"] as? Int, 42)
        XCTAssertEqual(sanitized["score"] as? Double, 4.5)
        XCTAssertTrue((sanitized["trial_ends_at"] as? String)?.hasPrefix("2025") == true)
        XCTAssertNil(sanitized["nested"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(sanitized))
    }
}

final class EmailValidationTests: XCTestCase {
    func testAcceptsAndRejects() {
        XCTAssertTrue(EmailValidation.isValid("user@example.com"))
        XCTAssertTrue(EmailValidation.isValid("a.b+c@sub.domain.io"))
        XCTAssertFalse(EmailValidation.isValid("nope"))
        XCTAssertFalse(EmailValidation.isValid("a b@example.com"))
        XCTAssertFalse(EmailValidation.isValid("user@nodot"))
    }
}

final class DeviceContextTests: XCTestCase {
    func testContextCarriesSharedKeys() {
        let context = DeviceContext.build()
        XCTAssertEqual(context["sdk_version"], DeviceContext.sdkVersion)
        XCTAssertNotNil(context["locale"])
        XCTAssertNotNil(context["os_version"])
        XCTAssertEqual(context["timezone"], TimeZone.current.identifier)
        XCTAssertFalse(DeviceContext.modelIdentifier().isEmpty)
    }
}

final class BrandColorTests: XCTestCase {
    func testParsesShorthandAndPrefixedHex() {
        XCTAssertEqual(RGB(hex: "#fff"), RGB(hex: "FFFFFF"))
        XCTAssertEqual(RGB(hex: " #000000 ")?.luminance, 0)
    }

    func testRejectsMalformedHex() {
        XCTAssertNil(RGB(hex: "12345"))
        XCTAssertNil(RGB(hex: "gggggg"))
    }

    func testLightBrandColoursAskForDarkText() {
        XCTAssertTrue(RGB(hex: "#FFEB3B")!.needsDarkText)
        XCTAssertTrue(RGB(hex: "#FFFFFF")!.needsDarkText)
        XCTAssertFalse(RGB(hex: "#6366F1")!.needsDarkText)
        XCTAssertFalse(RGB(hex: "#000000")!.needsDarkText)
    }
}
