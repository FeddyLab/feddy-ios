import Foundation

/// Internal singleton behind the static `Feddy` facade: holds the
/// configuration, API client, cached config, and unread state.
final class FeddyCore: @unchecked Sendable {
    static let shared = FeddyCore()

    private(set) var client: APIClient?
    private(set) var identityQueue: IdentityQueue?
    private(set) var faqStore: FAQStore?
    private(set) var config: FeddyConfig?
    private(set) var unreadCount = 0

    private let stateQueue = DispatchQueue(label: "app.feddy.sdk.state")
    private var refreshTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var fastReplyCheckTask: Task<Void, Never>?

    /// Spec 5.1: the entry-point badge is fed by a foreground poll as well
    /// as by explicit refreshes. iOS suspends the task in the background,
    /// so this costs nothing while the app is away.
    private static let pollInterval: UInt64 = 30_000_000_000

    private static let emailKnownKey = "feddy.email_known"
    private static let emailAskDismissedKey = "feddy.email_ask_dismissed"

    private init() {}

    var isConfigured: Bool { client != nil }

    // MARK: - Lifecycle

    func configure(projectId: String, apiURL: URL) {
        guard client == nil else { return }
        let client = APIClient(projectId: projectId, baseURL: apiURL, anonId: AnonIdStore.anonId())
        self.client = client
        self.faqStore = FAQStore(projectId: projectId, locale: APIClient.preferredLocale)
        identityQueue = IdentityQueue { payload in
            _ = try await client.identify(
                externalId: payload.externalId, email: payload.email, name: payload.name,
                avatarUrl: payload.avatarUrl, attributes: payload.attributes
            )
        }
        Task { await self.loadConfig() }
        Task { _ = await self.refreshFAQ() }
        refresh()
        startPolling()
        #if canImport(UIKit)
        Task { @MainActor in ReplyPopupCoordinator.shared.start() }
        #endif
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.pollInterval)
                guard !Task.isCancelled, let self else { return }
                self.refresh()
            }
        }
    }

    func loadConfig() async {
        guard let client, config == nil else { return }
        config = try? await client.config()
    }

    func cachedFAQ() -> [FAQItem] {
        faqStore?.cachedItems() ?? []
    }

    @discardableResult
    func refreshFAQ() async -> [FAQItem] {
        guard let client, let faqStore else { return [] }
        return await faqStore.refresh { etag in
            try await client.faq(ifNoneMatch: etag)
        }
    }

    /// Runs two short follow-up checks (at 5s and 15s) after the user leaves
    /// a thread while a reply is still in flight, so the in-app reply banner
    /// surfaces quickly instead of waiting for the 30s background poll.
    func scheduleFastReplyCheck() {
        guard isConfigured else { return }
        fastReplyCheckTask?.cancel()
        fastReplyCheckTask = Task { [weak self] in
            for delay in [5_000_000_000 as UInt64, 10_000_000_000 as UInt64] {
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled, let self else { return }
                self.refresh()
            }
        }
    }

    func cancelFastReplyCheck() {
        fastReplyCheckTask?.cancel()
        fastReplyCheckTask = nil
    }

    // MARK: - Unread

    /// Pulls the unread count that feeds the entry-point badge. Also resends
    /// an identify that failed earlier, so the foreground poll doubles as
    /// its retry.
    func refresh() {
        guard let client else { return }
        identityQueue?.flush()
        refreshTask?.cancel()
        refreshTask = Task {
            if let unread = try? await client.unreadCount() {
                self.setUnread(unread.unreadCount)
            }
        }
    }

    func unreadCount(_ completion: @escaping (Int) -> Void) {
        guard let client else {
            completion(0)
            return
        }
        Task {
            let count = (try? await client.unreadCount())?.unreadCount ?? 0
            self.setUnread(count)
            DispatchQueue.main.async { completion(count) }
        }
    }

    func setUnread(_ count: Int) {
        let previous = stateQueue.sync { () -> Int in
            let previous = unreadCount
            unreadCount = count
            return previous
        }
        guard previous != count else { return }
        Task { @MainActor in
            FeddyUnread.shared.update(count)
            Feddy.onUnreadCountChanged?(count)
            #if canImport(UIKit)
            // A reply arrived (or the first count after launch came in):
            // the popup decides whether there is anything new to show.
            if count > previous { ReplyPopupCoordinator.shared.scheduleCheck() }
            #endif
        }
    }

    // MARK: - Email capture state

    /// Server-side gate on every email ask. True while the config has not
    /// arrived, matching what a server without the field means.
    var emailCaptureEnabled: Bool { config?.emailCaptureEnabled ?? true }

    /// Plan-dependent switches from the config. Both default to the
    /// conservative reading while the config has not arrived: the line is
    /// shown, attachments are offered (and refused server-side if not
    /// included).
    var brandingEnabled: Bool { config?.brandingEnabled ?? true }
    var attachmentsEnabled: Bool { config?.attachmentsEnabled ?? true }

    var emailKnown: Bool {
        UserDefaults.standard.bool(forKey: Self.emailKnownKey)
    }

    func markEmailKnown() {
        UserDefaults.standard.set(true, forKey: Self.emailKnownKey)
    }

    /// Skipping is a decision, not per-screen state. Held only in a view's
    /// `@State`, it reset on every visit to a thread and on every submit,
    /// so someone who had already declined kept being asked. Once this is
    /// set the SDK never asks unprompted again; the thread's toolbar button
    /// stays as the way back in.
    var emailAskDismissed: Bool {
        UserDefaults.standard.bool(forKey: Self.emailAskDismissedKey)
    }

    func markEmailAskDismissed() {
        UserDefaults.standard.set(true, forKey: Self.emailAskDismissedKey)
    }
}
