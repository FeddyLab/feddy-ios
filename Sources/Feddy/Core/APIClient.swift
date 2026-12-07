import Foundation

struct APIError: Error {
    let status: Int
    let message: String

    var isRateLimited: Bool { status == 429 }
}

enum FAQFetchResult: Equatable {
    case notModified
    case updated(items: [FAQItem], etag: String?)
}

/// Thin async wrapper over the Feddy v1 HTTP API. Request bodies go
/// through JSONSerialization because identify() carries heterogeneous
/// attribute values; responses decode via Codable.
final class APIClient: @unchecked Sendable {
    private let projectId: String
    private let baseURL: URL
    private let anonId: String
    private let session: URLSession
    private let userDefaults: UserDefaults
    private let deviceContextProvider: () -> [String: String]
    private let decoder = FeddyDecoding.decoder()
    /// Signed attachment URLs, kept until just before they expire. Guarded
    /// by a lock because the class is `@unchecked Sendable` and SwiftUI asks
    /// for these from whichever task drew the bubble. `NSLock` rather than
    /// `Mutex`, which needs iOS 18; the package targets 15.
    private let signedURLsLock = NSLock()
    private var signedURLs: [String: (url: String, until: Date)] = [:]
    private let syncLock = NSLock()
    private static let syncedDeviceKey = "feddy.synced_device_v1"

    private func cachedURL(_ id: String) -> String? {
        signedURLsLock.lock()
        defer { signedURLsLock.unlock() }
        guard let hit = signedURLs[id], hit.until > Date() else { return nil }
        return hit.url
    }

    private func cacheURL(_ id: String, url: String, until: Date) {
        signedURLsLock.lock()
        defer { signedURLsLock.unlock() }
        signedURLs[id] = (url, until)
    }

    /// Drops a cached signature so the next ask re-signs. For the one case
    /// the margin above cannot cover: a URL handed out while the thread was
    /// open, then used minutes later when someone finally tapped the
    /// picture.
    func forgetAttachmentURL(id: String) {
        signedURLsLock.lock()
        defer { signedURLsLock.unlock() }
        signedURLs[id] = nil
    }

    init(
        projectId: String,
        baseURL: URL,
        anonId: String,
        session: URLSession = .shared,
        userDefaults: UserDefaults = .standard,
        deviceContextProvider: @escaping () -> [String: String] = { DeviceContext.build() }
    ) {
        self.projectId = projectId
        self.baseURL = baseURL
        self.anonId = anonId
        self.session = session
        self.userDefaults = userDefaults
        self.deviceContextProvider = deviceContextProvider
    }

    private func syncedDeviceFingerprint() -> String? {
        syncLock.lock()
        defer { syncLock.unlock() }
        return userDefaults.string(forKey: Self.syncedDeviceKey)
    }

    private func saveSyncedDeviceFingerprint(_ value: String) {
        syncLock.lock()
        defer { syncLock.unlock() }
        userDefaults.set(value, forKey: Self.syncedDeviceKey)
    }

    private static func encodedContextJSON(_ context: [String: String]) -> String? {
        let nonEmpty = context.filter { !$0.value.isEmpty }
        guard !nonEmpty.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: nonEmpty, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else { return nil }
        return json
    }

    // MARK: - Endpoints

    func config() async throws -> FeddyConfig {
        try await request("v1/config")
    }

    func faq(ifNoneMatch: String? = nil) async throws -> FAQFetchResult {
        guard let url = URL(string: "v1/faq?platform=ios", relativeTo: baseURL) else {
            throw APIError(status: 0, message: "invalid URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(projectId)", forHTTPHeaderField: "Authorization")
        req.setValue(anonId, forHTTPHeaderField: "X-Feddy-Anon-Id")
        req.setValue(Self.preferredLocale, forHTTPHeaderField: "X-Feddy-Locale")
        if let ifNoneMatch, !ifNoneMatch.isEmpty {
            req.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }
        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        if status == 304 {
            return .notModified
        }
        guard (200...299).contains(status) else {
            let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let message = payload?["error"] as? String ?? "request failed (\(status))"
            throw APIError(status: status, message: message)
        }
        let decoded = try decoder.decode(FAQList.self, from: data)
        let etag = http?.value(forHTTPHeaderField: "ETag")
        return .updated(items: decoded.items, etag: etag)
    }

    func identify(
        externalId: String,
        email: String?,
        name: String?,
        avatarUrl: String?,
        attributes: [String: Any]
    ) async throws -> IdentifyResponse {
        let context = deviceContextProvider()
        var body: [String: Any] = [
            "external_id": externalId,
            "locale": Locale.preferredLanguages.first ?? Locale.current.identifier,
            "platform": "ios",
            "context": context,
            "attributes": Self.sanitizeAttributes(attributes),
        ]
        if let email { body["email"] = email }
        if let name { body["name"] = name }
        if let avatarUrl { body["avatar_url"] = avatarUrl }
        let res: IdentifyResponse = try await request("v1/contacts/identify", method: "POST", body: body)
        if let fp = Self.encodedContextJSON(context) {
            saveSyncedDeviceFingerprint(fp)
        }
        return res
    }

    func setEmail(_ email: String) async throws -> OkResponse {
        try await request("v1/contacts/email", method: "POST", body: ["email": email])
    }

    func conversations() async throws -> ConversationList {
        try await request("v1/conversations")
    }

    func conversation(id: String, sinceSeq: Int = 0) async throws -> ConversationDetail {
        let suffix = sinceSeq > 0 ? "?since_seq=\(sinceSeq)" : ""
        return try await request("v1/conversations/\(id)\(suffix)")
    }

    func createConversation(
        body text: String,
        categoryCode: String?,
        attachments: [UploadedAttachment] = [],
        idempotencyKey: String
    ) async throws -> CreatedConversation {
        var body: [String: Any] = [
            "body": text,
            "platform": "ios",
            "context": DeviceContext.build(),
            "attachments": attachments.map(\.payload),
        ]
        if let categoryCode { body["category_code"] = categoryCode }
        return try await request(
            "v1/conversations", method: "POST", body: body, idempotencyKey: idempotencyKey
        )
    }

    func appendPart(
        conversationId: String,
        body text: String,
        attachments: [UploadedAttachment] = [],
        idempotencyKey: String
    ) async throws -> AppendedPart {
        let body: [String: Any] = [
            "body": text,
            "platform": "ios",
            "context": DeviceContext.build(),
            "attachments": attachments.map(\.payload),
        ]
        return try await request(
            "v1/conversations/\(conversationId)/parts",
            method: "POST", body: body, idempotencyKey: idempotencyKey
        )
    }

    /// "Was this helpful?" on an auto-reply. One answer per bot message;
    /// a yes closes the conversation server-side.
    func sendBotFeedback(
        conversationId: String,
        seq: Int,
        helpful: Bool
    ) async throws -> BotFeedbackResponse {
        try await request(
            "v1/conversations/\(conversationId)/bot_feedback",
            method: "POST", body: ["seq": seq, "helpful": helpful]
        )
    }

    func markRead(conversationId: String, seenSeq: Int) async throws -> OkResponse {
        try await request(
            "v1/conversations/\(conversationId)/read",
            method: "POST", body: ["seen_seq": seenSeq]
        )
    }

    func unreadCount() async throws -> UnreadCount {
        let fp = Self.encodedContextJSON(deviceContextProvider())
        let changed = fp != nil && fp != syncedDeviceFingerprint()
        var headers: [String: String] = [:]
        if changed, let fp {
            headers["X-Feddy-Platform"] = "ios"
            headers["X-Feddy-Context"] = Data(fp.utf8).base64EncodedString()
        }
        let res: UnreadCount = try await request("v1/unread_count", extraHeaders: headers)
        if changed, let fp {
            saveSyncedDeviceFingerprint(fp)
        }
        return res
    }

    /// Permission to write one object, of one type, for one hour. The
    /// bucket credential never leaves the server.
    func createUpload(filename: String, mimeType: String, sizeBytes: Int) async throws -> UploadSlot {
        try await request(
            "v1/uploads",
            method: "POST",
            body: ["filename": filename, "mime_type": mimeType, "size_bytes": sizeBytes]
        )
    }

    /// A signed URL good for a minute, issued only after this contact is
    /// shown to own the attachment. Asked for when the image is displayed,
    /// not when the thread is loaded.
    ///
    /// Cached until shortly before it expires. Scrolling a thread back and
    /// forth otherwise asks again every time the bubble is rebuilt, and each
    /// answer is a different URL, so nothing downstream can cache it either
    /// — one billed read per view of the same picture.
    func attachmentURL(id: String) async throws -> AttachmentURL {
        if let cached = cachedURL(id) {
            return AttachmentURL(url: cached, expiresIn: 0)
        }
        let fresh: AttachmentURL = try await request("v1/attachments/\(id)")
        // A margin off the end so a URL handed out here never expires
        // mid-load.
        let ttl = max(0, Double(fresh.expiresIn - 15))
        cacheURL(id, url: fresh.url, until: Date().addingTimeInterval(ttl))
        return fresh
    }

    /// Fetches an attachment's bytes from its signed URL. Like `upload`,
    /// this one talks to R2 rather than to Feddy, so the status is worth
    /// keeping: 403 there means the signature aged out, which is a retry,
    /// not a failure.
    func download(from urlString: String) async throws -> Data {
        guard let url = URL(string: urlString) else {
            throw APIError(status: 0, message: "invalid attachment URL")
        }
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw APIError(status: status, message: "attachment fetch failed")
        }
        return data
    }

    /// Puts the bytes straight into the bucket with the signed URL. Not
    /// through `request`: this one talks to R2, not to Feddy, and carries
    /// none of our headers.
    func upload(data: Data, to urlString: String, mimeType: String) async throws {
        guard let url = URL(string: urlString) else {
            throw APIError(status: 0, message: "invalid upload URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        let (_, response) = try await session.upload(for: request, from: data)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw APIError(status: status, message: "upload failed")
        }
    }

    // MARK: - Transport

    /// The same value DeviceContext reports, so the server sees one
    /// language per device rather than two that could disagree.
    static var preferredLocale: String {
        Locale.preferredLanguages.first ?? Locale.current.identifier
    }

    private func request<T: Decodable>(
        _ path: String,
        method: String = "GET",
        body: [String: Any]? = nil,
        idempotencyKey: String? = nil,
        extraHeaders: [String: String] = [:]
    ) async throws -> T {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw APIError(status: 0, message: "invalid URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(projectId)", forHTTPHeaderField: "Authorization")
        request.setValue(anonId, forHTTPHeaderField: "X-Feddy-Anon-Id")
        // The language developer-written text comes back in (topic names,
        // the reply promise, auto-replies); the API translates server-side
        // and falls back to the default text for anything it lacks.
        request.setValue(Self.preferredLocale, forHTTPHeaderField: "X-Feddy-Locale")
        for (key, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let idempotencyKey {
            request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let message = payload?["error"] as? String ?? "request failed (\(status))"
            throw APIError(status: status, message: message)
        }
        return try decoder.decode(T.self, from: data)
    }

    /// Keeps only JSON-representable scalar values; Date becomes an
    /// ISO 8601 string. Anything else is dropped client-side (the server
    /// silently drops out-of-contract values as well).
    static func sanitizeAttributes(_ attributes: [String: Any]) -> [String: Any] {
        var sanitized: [String: Any] = [:]
        let iso = ISO8601DateFormatter()
        for (key, value) in attributes {
            switch value {
            case let string as String:
                sanitized[key] = string
            case let bool as Bool:
                sanitized[key] = bool
            case let number as NSNumber:
                sanitized[key] = number
            case let date as Date:
                sanitized[key] = iso.string(from: date)
            default:
                continue
            }
        }
        return sanitized
    }
}
