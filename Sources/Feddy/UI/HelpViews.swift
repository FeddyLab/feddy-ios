#if canImport(UIKit)
import SafariServices
import SwiftUI

/// Unified item rendered in the home featured card and the full Help Center list.
enum HelpEntry: Identifiable, Hashable {
    case local(FeddyLocalArticle)
    case cloud(FAQItem)

    var id: String {
        switch self {
        case let .local(article): return "local:\(article.id)"
        case let .cloud(item): return "cloud:\(item.id)"
        }
    }

    var title: String {
        switch self {
        case let .local(article): return article.title
        case let .cloud(item): return item.title
        }
    }

    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        switch self {
        case let .local(article):
            if article.title.localizedCaseInsensitiveContains(needle) { return true }
            if let subtitle = article.subtitle, subtitle.localizedCaseInsensitiveContains(needle) {
                return true
            }
            return false
        case let .cloud(item):
            return item.title.localizedCaseInsensitiveContains(needle)
                || item.answer.localizedCaseInsensitiveContains(needle)
        }
    }

    /// Merges host-registered local articles ahead of cloud featured entries,
    /// capped at `limit` so the home screen stays balanced. If a project only
    /// published non-featured items, those fill the slots rather than staying hidden.
    static func featuredEntries(
        local: [FeddyLocalArticle],
        cloud: [FAQItem],
        limit: Int
    ) -> (entries: [HelpEntry], hasMore: Bool) {
        let featuredCloud = cloud.filter(\.featured)
        let primaryCloud = featuredCloud.isEmpty ? cloud : featuredCloud
        let combined = local.map(HelpEntry.local) + primaryCloud.map(HelpEntry.cloud)
        let shown = Array(combined.prefix(limit))
        let total = local.count + cloud.count
        return (shown, total > shown.count)
    }

    static func allEntries(local: [FeddyLocalArticle], cloud: [FAQItem]) -> [HelpEntry] {
        local.map(HelpEntry.local) + cloud.map(HelpEntry.cloud)
    }
}

/// One row inside the grouped Common questions card or Help Center list.
struct HelpEntryRow: View {
    let entry: HelpEntry
    let accent: Color
    let tintSurface: Color

    var body: some View {
        HStack(spacing: 12) {
            if case let .local(article) = entry, let symbol = article.systemImage, !symbol.isEmpty {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 28, height: 28)
                    .background(tintSurface)
                    .clipShape(Circle())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .environment(\.layoutDirection, entry.title.writingDirection)
                if case let .local(article) = entry, let subtitle = article.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .environment(\.layoutDirection, subtitle.writingDirection)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color(.tertiaryLabel))
                .flipsForRightToLeftLayoutDirection(true)
        }
        .contentShape(Rectangle())
    }

    var dividerLeadingInset: CGFloat {
        if case let .local(article) = entry, let symbol = article.systemImage, !symbol.isEmpty {
            return 56
        }
        return 16
    }
}

/// Full offline-searchable Help Center pushed from "See all".
struct HelpCenterListView: View {
    let localArticles: [FeddyLocalArticle]
    let cloudItems: [FAQItem]
    let onNewMessage: () -> Void

    @State private var query = ""

    private var config: FeddyConfig? { FeddyCore.shared.config }
    private var accent: Color { Theme.accent(config) }
    private var tintSurface: Color { Theme.accentTintSurface(config) }

    private var filtered: [HelpEntry] {
        HelpEntry.allEntries(local: localArticles, cloud: cloudItems)
            .filter { $0.matches(query) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if filtered.isEmpty {
                    VStack(spacing: 12) {
                        Text(Strings.noHelpMatches)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button(Strings.sendUsAMessage, action: onNewMessage)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                    .padding(.horizontal, 20)
                    .background(Theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    VStack(spacing: 0) {
                        ForEach(filtered) { entry in
                            rowView(for: entry)
                            if entry.id != filtered.last?.id {
                                Divider().padding(.leading, dividerInset(for: entry))
                            }
                        }
                    }
                    .background(Theme.ownBubble)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .background(Theme.page)
        .navigationTitle(Strings.helpCenter)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Strings.searchHelp
        )
    }

    @ViewBuilder
    private func rowView(for entry: HelpEntry) -> some View {
        switch entry {
        case let .local(article):
            Button {
                Feddy.triggerLocalAction(article.actionKey)
            } label: {
                HelpEntryRow(entry: entry, accent: accent, tintSurface: tintSurface)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
        case let .cloud(item):
            NavigationLink {
                HelpArticleDetailView(article: item, onNewMessage: onNewMessage)
            } label: {
                HelpEntryRow(entry: entry, accent: accent, tintSurface: tintSurface)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
        }
    }

    private func dividerInset(for entry: HelpEntry) -> CGFloat {
        HelpEntryRow(entry: entry, accent: accent, tintSurface: tintSurface).dividerLeadingInset
    }
}

/// Cloud FAQ article screen: text steps first so the answer is always readable,
/// followed by an optional host action button and an optional external media
/// link card opened in `SFSafariViewController`.
struct HelpArticleDetailView: View {
    let article: FAQItem
    let onNewMessage: () -> Void

    @State private var safariURL: IdentifiableURL?

    private var config: FeddyConfig? { FeddyCore.shared.config }
    private var accent: Color { Theme.accent(config) }
    private var onAccent: Color { Theme.onAccent(config) }

    private var supportedAction: PartAction? {
        guard let action = article.action, Feddy.canTriggerAction(action.key) else { return nil }
        return action
    }

    private var externalMediaURL: URL? {
        guard let raw = article.mediaUrl,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https"
        else { return nil }
        return url
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(article.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.layoutDirection, article.title.writingDirection)

                Text(article.answer)
                    .font(.body)
                    .foregroundStyle(Color.primary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .environment(\.layoutDirection, article.answer.writingDirection)

                if let action = supportedAction {
                    Button {
                        Feddy.triggerAction(action.key)
                    } label: {
                        Text(action.label)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(onAccent)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .padding(.horizontal, 16)
                            .background(accent)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                if let url = externalMediaURL {
                    Button {
                        safariURL = IdentifiableURL(url: url)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(accent)
                                .frame(width: 36, height: 36)
                                .background(Theme.page)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Strings.watchVideo)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Color.primary)
                                Text(Strings.openInBrowser)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.up.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Divider()
                    .padding(.top, 4)

                HStack(spacing: 12) {
                    Text(Strings.stillNeedHelp)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(Strings.sendUsAMessage, action: onNewMessage)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 32)
        }
        .background(Theme.page)
        .navigationTitle(Strings.helpCenter)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $safariURL) { item in
            SafariSheetView(url: item.url)
                .ignoresSafeArea()
        }
    }
}

private struct IdentifiableURL: Identifiable {
    let id = UUID()
    let url: URL
}

private struct SafariSheetView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}
#endif
