import Foundation

/// A local help entry registered by the host app (such as an offline video
/// tutorial or an in-app workflow). Shown ahead of cloud FAQ entries with zero
/// network dependency; tapping it invokes `Feddy.onAction` with `actionKey`.
public struct FeddyLocalArticle: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let actionKey: String
    /// Optional SF Symbol name shown on the trailing edge of the row before
    /// the disclosure chevron (for example `"play.circle"` for a video guide;
    /// nil by default for a clean text row).
    public let systemImage: String?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        actionKey: String,
        systemImage: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.actionKey = actionKey
        self.systemImage = systemImage
    }
}

/// In-app support for your users: submit feedback, get replies, done.
///
/// ```swift
/// Feddy.configure(projectId: "fd_...")
/// Feddy.present()
/// ```
public enum Feddy {
    /// Fired on the main thread whenever the unread count changes.
    /// Drive your own badge with it.
    ///
    /// Main-actor isolated: a bare mutable static is not concurrency-safe,
    /// and referencing one is a hard error under the Swift 6 language mode.
    @MainActor
    public static var onUnreadCountChanged: ((Int) -> Void)?

    /// Optional local help entries (for example bundled video guides) shown
    /// ahead of cloud FAQ items on the support home screen.
    @MainActor
    public static var localArticles: [FeddyLocalArticle] = []

    /// Action keys this version of the host app handles. Cloud FAQ articles
    /// and automated chat replies hide action buttons whose key is not listed
    /// here, so older app versions never show dead buttons.
    @MainActor
    public static var supportedActionKeys: Set<String> = []

    /// Invoked on the main thread when the user taps a local article, a cloud
    /// FAQ action button, or an in-chat action button.
    @MainActor
    public static var onAction: ((String) -> Void)?

    @MainActor
    static func canTriggerAction(_ key: String) -> Bool {
        onAction != nil && supportedActionKeys.contains(key)
    }

    @MainActor
    static func triggerAction(_ key: String) {
        guard canTriggerAction(key) else { return }
        onAction?(key)
    }

    @MainActor
    static func triggerLocalAction(_ key: String) {
        onAction?(key)
    }

    /// Call once at launch (AppDelegate or `App.init`). Subsequent calls
    /// are ignored.
    /// - Parameters:
    ///   - projectId: the project's ID, copied from the dashboard. It ships
    ///     inside your binary, so it is public by design — checking it into
    ///     source control is fine.
    public static func configure(
        projectId: String,
        apiURL: URL = URL(string: "https://core.feddy.app")!
    ) {
        FeddyCore.shared.configure(projectId: projectId, apiURL: apiURL)
    }

    /// Optionally bind the logged-in user. `avatarUrl` is an absolute http(s)
    /// URL of a picture your app already has of them, shown in the dashboard.
    /// Attribute values may be `String`, `Bool`, numbers, or `Date`; other
    /// types are dropped.
    ///
    /// Calls take effect in the order you make them, and the last one wins:
    /// each call replaces the whole attribute set. Calling again whenever a
    /// value changes is fine; calls made while one is still sending collapse
    /// into the newest.
    public static func identify(
        userId: String,
        email: String? = nil,
        name: String? = nil,
        avatarUrl: String? = nil,
        attributes: [String: Any] = [:]
    ) {
        guard let queue = FeddyCore.shared.identityQueue else { return }
        if email != nil { FeddyCore.shared.markEmailKnown() }
        let payload = IdentityPayload(
            externalId: userId, email: email, name: name, avatarUrl: avatarUrl,
            attributes: attributes
        )
        queue.submit(payload)
    }

    /// Fetches the current unread count (completion on the main thread).
    public static func unreadCount(_ completion: @escaping (Int) -> Void) {
        FeddyCore.shared.unreadCount(completion)
    }

    /// Re-pulls the unread count behind the entry-point badge. Call when
    /// your app enters the foreground.
    public static func refresh() {
        FeddyCore.shared.refresh()
    }

    #if canImport(UIKit)
    /// Presents the conversation list over the current screen. Works
    /// from UIKit and SwiftUI hosts alike.
    @MainActor
    public static func present() {
        Presenter.present(startInCompose: false)
    }

    /// Presents the UI straight into the new-message form.
    @MainActor
    public static func presentNewConversation() {
        Presenter.present(startInCompose: true)
    }

    /// When the user comes back to your app with a reply they have not
    /// seen, a card slides in at the top of the screen; tapping it opens
    /// the conversation. Each reply shows at most once, and only replies
    /// from the last 14 days. No notification permission is involved.
    ///
    /// On by default. Set it to `false` around screens that must not be
    /// interrupted, such as a paywall or a game level, and back to `true`
    /// afterwards; a waiting reply then shows.
    @MainActor
    public static var replyPopupsEnabled: Bool {
        get { ReplyPopupCoordinator.shared.enabled }
        set { ReplyPopupCoordinator.shared.enabled = newValue }
    }
    #endif
}
