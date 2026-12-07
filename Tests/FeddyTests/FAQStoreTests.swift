import XCTest
@testable import Feddy

final class FAQStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("feddy-faq-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testDiskPersistenceETagAndOfflineFallback() async {
        let item1 = FAQItem(
            id: "faq-1",
            title: "Restore purchase",
            answer: "Tap the button below.",
            featured: true,
            action: PartAction(key: "restore_purchase", label: "Restore"),
            mediaUrl: "https://example.com/guide"
        )
        let store1 = FAQStore(projectId: "fd_test_123", locale: "zh-Hans", cacheDirectory: tempDir)
        XCTAssertTrue(store1.cachedItems().isEmpty)

        let first = await store1.refresh { etag in
            XCTAssertNil(etag)
            return .updated(items: [item1], etag: "W/\"abc123\"")
        }
        XCTAssertEqual(first, [item1])
        XCTAssertEqual(store1.cachedETag(), "W/\"abc123\"")

        // A fresh instance reads the persisted cache synchronously before network completes.
        let store2 = FAQStore(projectId: "fd_test_123", locale: "zh-Hans", cacheDirectory: tempDir)
        XCTAssertEqual(store2.cachedItems(), [item1])
        XCTAssertEqual(store2.cachedETag(), "W/\"abc123\"")

        // 304 Not Modified preserves cached items.
        var receivedETag: String?
        let notModified = await store2.refresh { etag in
            receivedETag = etag
            return .notModified
        }
        XCTAssertEqual(receivedETag, "W/\"abc123\"")
        XCTAssertEqual(notModified, [item1])

        // Offline error silently keeps cached items.
        let offline = await store2.refresh { _ in
            throw URLError(.notConnectedToInternet)
        }
        XCTAssertEqual(offline, [item1])
    }

    func testDecodesDarkColorFAQAndPartActions() throws {
        let decoder = FeddyDecoding.decoder()

        let configJSON = """
        {
          "brand": {
            "name": "Acme",
            "color": "#ff9500",
            "dark_color": "#7d7aff",
            "on_accent": "light",
            "dark_on_accent": "dark",
            "card_style": "monochrome",
            "logo_url": null
          },
          "reply_sla_text": "Usually within 24 hours",
          "categories": []
        }
        """.data(using: .utf8)!
        let config = try decoder.decode(FeddyConfig.self, from: configJSON)
        XCTAssertEqual(config.brand.color, "#ff9500")
        XCTAssertEqual(config.brand.darkColor, "#7d7aff")
        XCTAssertEqual(config.brand.onAccent, "light")
        XCTAssertEqual(config.brand.darkOnAccent, "dark")
        XCTAssertEqual(config.brand.cardStyle, "monochrome")
        XCTAssertFalse(RGB(hex: "#FF9500")!.needsDarkText)
        XCTAssertFalse(RGB(hex: "#34C759")!.needsDarkText)
        XCTAssertTrue(RGB(hex: "#FFEB3B")!.needsDarkText)

        let faqJSON = """
        {
          "items": [
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "title": "How to restore",
              "answer": "Tap restore.",
              "featured": true,
              "action": { "key": "restore_purchase", "label": "Restore now" },
              "media_url": "https://example.com/video"
            }
          ]
        }
        """.data(using: .utf8)!
        let list = try decoder.decode(FAQList.self, from: faqJSON)
        XCTAssertEqual(list.items.count, 1)
        XCTAssertEqual(list.items[0].action?.key, "restore_purchase")
        XCTAssertEqual(list.items[0].mediaUrl, "https://example.com/video")

        let partJSON = """
        {
          "seq": 2,
          "author_type": "bot",
          "body": "Here is the guide.",
          "created_at": "2026-12-07T06:00:00Z",
          "actions": [
            { "key": "open_video", "label": "Watch 30s tutorial" }
          ]
        }
        """.data(using: .utf8)!
        let part = try decoder.decode(Part.self, from: partJSON)
        XCTAssertEqual(part.actions, [PartAction(key: "open_video", label: "Watch 30s tutorial")])
    }

    @MainActor
    func testActionKeyGatingAndLocalTrigger() {
        var fired: [String] = []
        Feddy.supportedActionKeys = ["restore_purchase"]
        Feddy.onAction = { fired.append($0) }
        defer {
            Feddy.supportedActionKeys = []
            Feddy.onAction = nil
        }

        XCTAssertTrue(Feddy.canTriggerAction("restore_purchase"))
        XCTAssertFalse(Feddy.canTriggerAction("unknown_future_action"))

        Feddy.triggerAction("unknown_future_action")
        Feddy.triggerAction("restore_purchase")
        Feddy.triggerLocalAction("open_local_video")
        XCTAssertEqual(fired, ["restore_purchase", "open_local_video"])
    }
}
