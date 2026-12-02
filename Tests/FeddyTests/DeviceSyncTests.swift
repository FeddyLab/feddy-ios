import Foundation
import XCTest
@testable import Feddy

final class DeviceSyncTests: XCTestCase {
    private final class StubProtocol: URLProtocol, @unchecked Sendable {
        static let lock = NSLock()
        static var handler: ((URLRequest) -> (Int, Data))?
        static var recordedRequests: [URLRequest] = []
        static var recordedBodies: [Data] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            var body = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                defer { buf.deallocate(); stream.close() }
                while stream.hasBytesAvailable {
                    let read = stream.read(buf, maxLength: 4096)
                    if read > 0 { body.append(buf, count: read) } else { break }
                }
            } else if let data = request.httpBody {
                body = data
            }

            Self.lock.lock()
            Self.recordedRequests.append(request)
            Self.recordedBodies.append(body)
            let handler = Self.handler
            Self.lock.unlock()

            let (status, data) = handler?(request) ?? (200, Data("{}".utf8))
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        static func reset() {
            lock.lock()
            recordedRequests = []
            recordedBodies = []
            handler = nil
            lock.unlock()
        }
    }

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var session: URLSession!

    override func setUp() {
        super.setUp()
        StubProtocol.reset()
        suiteName = "app.feddy.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        session = URLSession(configuration: config)
    }

    override func tearDown() {
        StubProtocol.reset()
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testUnreadCountSendsDeviceHeadersOnceAndOnChange() async throws {
        var version = "2.2.0"
        let client = APIClient(
            projectId: "proj_test",
            baseURL: URL(string: "https://example.invalid/")!,
            anonId: "anon-test-1234",
            session: session,
            userDefaults: defaults,
            deviceContextProvider: { ["app_version": version, "os_version": "iOS 18.0"] }
        )

        StubProtocol.handler = { _ in (500, Data("{\"error\":\"boom\"}".utf8)) }
        do {
            _ = try await client.unreadCount()
            XCTFail("expected error")
        } catch {}

        // First call failed, so fingerprint was not saved and the next call retries headers.
        StubProtocol.handler = { _ in (200, Data("{\"unread_count\":1}".utf8)) }
        _ = try await client.unreadCount()
        _ = try await client.unreadCount()

        version = "2.2.1"
        _ = try await client.unreadCount()

        XCTAssertEqual(StubProtocol.recordedRequests.count, 4)
        XCTAssertEqual(StubProtocol.recordedRequests[0].value(forHTTPHeaderField: "X-Feddy-Platform"), "ios")
        XCTAssertNotNil(StubProtocol.recordedRequests[0].value(forHTTPHeaderField: "X-Feddy-Context"))

        let firstHeader = StubProtocol.recordedRequests[1].value(forHTTPHeaderField: "X-Feddy-Context")!
        let decoded1 = try JSONSerialization.jsonObject(with: Data(base64Encoded: firstHeader)!) as! [String: String]
        XCTAssertEqual(decoded1["app_version"], "2.2.0")

        // Third request (second 200) omitted the headers.
        XCTAssertNil(StubProtocol.recordedRequests[2].value(forHTTPHeaderField: "X-Feddy-Platform"))
        XCTAssertNil(StubProtocol.recordedRequests[2].value(forHTTPHeaderField: "X-Feddy-Context"))

        // Fourth request had updated app_version, so headers were sent again.
        let fourthHeader = StubProtocol.recordedRequests[3].value(forHTTPHeaderField: "X-Feddy-Context")!
        let decoded4 = try JSONSerialization.jsonObject(with: Data(base64Encoded: fourthHeader)!) as! [String: String]
        XCTAssertEqual(decoded4["app_version"], "2.2.1")
    }

    func testIdentifyIncludesDeviceContextAndMarksSynced() async throws {
        let client = APIClient(
            projectId: "proj_test",
            baseURL: URL(string: "https://example.invalid/")!,
            anonId: "anon-test-5678",
            session: session,
            userDefaults: defaults,
            deviceContextProvider: { ["app_version": "3.0.0", "device_model": "iPhone16,1"] }
        )

        StubProtocol.handler = { req in
            if req.url?.path.hasSuffix("identify") == true {
                return (200, Data("{\"id\":\"contact-1\"}".utf8))
            }
            return (200, Data("{\"unread_count\":0}".utf8))
        }

        _ = try await client.identify(
            externalId: "user-1",
            email: nil,
            name: nil,
            avatarUrl: nil,
            attributes: ["is_pro": true]
        )
        _ = try await client.unreadCount()

        XCTAssertEqual(StubProtocol.recordedRequests.count, 2)
        let identifyJson = try JSONSerialization.jsonObject(with: StubProtocol.recordedBodies[0]) as! [String: Any]
        XCTAssertEqual(identifyJson["platform"] as? String, "ios")
        let ctx = identifyJson["context"] as? [String: String]
        XCTAssertEqual(ctx?["app_version"], "3.0.0")
        XCTAssertEqual(ctx?["device_model"], "iPhone16,1")

        // Since identify already synced this device context, unreadCount skips the headers.
        XCTAssertNil(StubProtocol.recordedRequests[1].value(forHTTPHeaderField: "X-Feddy-Context"))
    }
}
