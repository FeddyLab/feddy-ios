import Foundation

/// Persists the localized cloud FAQ list on disk alongside its HTTP ETag so
/// opening the support panel renders immediately with zero network wait and
/// stays readable offline.
final class FAQStore: @unchecked Sendable {
    private struct Snapshot: Codable {
        let etag: String?
        let items: [FAQItem]
    }

    private let fileURL: URL
    private let lock = NSLock()
    private var memory: Snapshot?
    private var loadedFromDisk = false

    init(
        projectId: String,
        locale: String,
        cacheDirectory: URL? = nil
    ) {
        let base = cacheDirectory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let safeProject = Self.sanitizeFilename(projectId)
        let safeLocale = Self.sanitizeFilename(locale)
        self.fileURL = base.appendingPathComponent("feddy_faq_\(safeProject)_\(safeLocale).json")
    }

    /// Synchronous cache read used on sheet appearance for 0ms first paint.
    func cachedItems() -> [FAQItem] {
        readSnapshot()?.items ?? []
    }

    func cachedETag() -> String? {
        readSnapshot()?.etag
    }

    /// Revalidates against `/v1/faq` with `If-None-Match`. Returns the latest
    /// items (either refreshed or the existing cache on 304 / offline failure).
    func refresh(using fetch: (String?) async throws -> FAQFetchResult) async -> [FAQItem] {
        let current = readSnapshot()
        do {
            switch try await fetch(current?.etag) {
            case .notModified:
                return current?.items ?? []
            case let .updated(items, etag):
                let next = Snapshot(etag: etag, items: items)
                writeSnapshot(next)
                return items
            }
        } catch {
            return current?.items ?? []
        }
    }

    private func readSnapshot() -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        if loadedFromDisk { return memory }
        loadedFromDisk = true
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(Snapshot.self, from: data)
        else {
            return nil
        }
        memory = decoded
        return decoded
    }

    private func writeSnapshot(_ snapshot: Snapshot) {
        lock.lock()
        memory = snapshot
        loadedFromDisk = true
        lock.unlock()

        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(cleaned)
        return result.isEmpty ? "default" : result
    }
}
