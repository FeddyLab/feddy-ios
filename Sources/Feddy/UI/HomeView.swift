#if canImport(UIKit)
import SwiftUI

/// The blocks the home screen stacks, top to bottom. A list rather than a
/// fixed layout so the server can one day choose and order them (a help
/// centre slots in under `newMessage`) without the other blocks changing.
enum HomeSection: Hashable {
    case greeting
    case newMessage
    case recentConversations
    case featuredHelp

    /// Fixed top-to-bottom order so sections never jump around when a user
    /// reads an unread reply and navigates back. Users with no messages yet
    /// do not render `recentConversations`, so `featuredHelp` sits directly
    /// under `newMessage` automatically.
    static let defaultOrder: [HomeSection] = [
        .greeting,
        .newMessage,
        .recentConversations,
        .featuredHelp,
    ]
}

/// What `Feddy.present()` opens on: who you are writing to, the one way to
/// start, featured self-service help, and the last few threads.
struct HomeView: View {
    @ObservedObject var model: ConversationListModel
    @ObservedObject var faqModel: FAQListModel
    @Binding var selectedConversationId: String?
    var replyPendingConversationId: String?
    let onNewMessage: () -> Void

    /// Enough to pick a thread back up without pushing whatever comes
    /// after the list off the first screen; the rest is one tap away.
    static let recentLimit = 3
    /// Cap featured help rows on the home screen so messaging stays prominent.
    static let featuredHelpLimit = 5

    @State private var showAllHelp = false
    @State private var showAllConversations = false

    private var config: FeddyConfig? { FeddyCore.shared.config }
    private var accent: Color { Theme.accent(config) }

    var body: some View {
        List {
            ForEach(HomeSection.defaultOrder, id: \.self) { section in
                switch section {
                case .greeting:
                    greetingSection
                case .newMessage:
                    newMessageSection
                case .recentConversations:
                    recentConversationsSection
                case .featuredHelp:
                    featuredHelpSection
                }
            }
        }
        .listStyle(.insetGrouped)
        .homeSectionSpacing()
        .bounceOnlyWhenScrollable()
        .background(hiddenNavigationLinks)
    }

    private var hiddenNavigationLinks: some View {
        VStack(spacing: 0) {
            offListLink
            NavigationLink(isActive: $showAllHelp) {
                HelpCenterListView(
                    localArticles: Feddy.localArticles,
                    cloudItems: faqModel.items,
                    onNewMessage: onNewMessage
                )
            } label: {
                EmptyView()
            }
            NavigationLink(isActive: $showAllConversations) {
                ConversationListView(model: model)
            } label: {
                EmptyView()
            }
        }
        .hidden()
    }

    /// Opens a thread the recent rows do not show. Arriving from the reply
    /// popup normally lands on one of them, but a newer thread of the
    /// user's own can push the replied one past the first three.
    @ViewBuilder
    private var offListLink: some View {
        let recentIds = model.conversations.prefix(Self.recentLimit).map(\.id)
        if let id = selectedConversationId, !recentIds.contains(id) {
            NavigationLink(
                isActive: Binding(
                    get: { selectedConversationId == id },
                    set: { if !$0 { selectedConversationId = nil } }
                )
            ) {
                ConversationDetailView(
                    conversationId: id,
                    initialReplyPending: replyPendingConversationId == id
                )
            } label: {
                EmptyView()
            }
        }
    }

    /// The mark and the name say who you are writing to; the question is
    /// the headline. Placed in a section header rather than a list cell so
    /// the system's grouped cell corner mask never clips the leading mark.
    private var greetingSection: some View {
        Section {
            EmptyView()
        } header: {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    BrandMark(size: 44)
                    if let name = config?.brand.name {
                        Text(name)
                            .font(.headline)
                            .foregroundStyle(Color(.label))
                            .lineLimit(1)
                    }
                }
                Text(Strings.homeGreeting)
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(Color(.label))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .textCase(nil)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 4, trailing: 0))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }

    /// The one primary action on the screen, inheriting the native grouped
    /// card geometry and corner radius directly from the system `List`.
    private var newMessageSection: some View {
        let cardFill = Theme.primaryCardFill(config)
        let cardForeground = Theme.primaryCardForeground(config)
        return Section {
            Button(action: onNewMessage) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Strings.sendUsAMessage)
                            .font(.body.weight(.semibold))
                        if let sla = config?.replySlaText, !sla.isEmpty {
                            Text(sla)
                                .font(.subheadline)
                                .opacity(0.85)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "paperplane.fill")
                        .font(.body.weight(.semibold))
                }
                .foregroundStyle(cardForeground)
                .multilineTextAlignment(.leading)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .listRowBackground(cardFill)
            .accessibilityElement(children: .combine)
        }
    }

    /// Featured local guides and cloud FAQ entries, rendered as a native
    /// inset-grouped `Section`. Absent when neither local nor cloud items exist.
    @ViewBuilder
    private var featuredHelpSection: some View {
        let local = Feddy.localArticles
        let result = HelpEntry.featuredEntries(
            local: local,
            cloud: faqModel.items,
            limit: Self.featuredHelpLimit
        )
        if !result.entries.isEmpty {
            Section {
                ForEach(result.entries) { entry in
                    featuredRow(for: entry)
                }
            } header: {
                HStack(alignment: .firstTextBaseline) {
                    Text(Strings.commonQuestions)
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if result.hasMore {
                        Button(Strings.seeAll) {
                            showAllHelp = true
                        }
                        .font(.subheadline.weight(.regular))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .textCase(nil)
            }
            .headerProminence(.increased)
        }
    }

    @ViewBuilder
    private func featuredRow(for entry: HelpEntry) -> some View {
        switch entry {
        case let .local(article):
            Button {
                Feddy.triggerLocalAction(article.actionKey)
            } label: {
                HelpEntryRow(entry: entry, showsChevron: true)
            }
            .foregroundStyle(.primary)
        case let .cloud(item):
            NavigationLink {
                HelpArticleDetailView(article: item, onNewMessage: onNewMessage)
            } label: {
                HelpEntryRow(entry: entry)
            }
        }
    }

    /// Absent until there is something to show: no empty-state block, the
    /// new-message card above already says what to do.
    @ViewBuilder
    private var recentConversationsSection: some View {
        if model.isLoading {
            Section {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
        } else if !model.conversations.isEmpty {
            Section {
                let recent = Array(model.conversations.prefix(Self.recentLimit))
                ForEach(recent) { conversation in
                    NavigationLink(tag: conversation.id, selection: $selectedConversationId) {
                        ConversationDetailView(
                            conversationId: conversation.id,
                            initialReplyPending: replyPendingConversationId == conversation.id
                        )
                    } label: {
                        ConversationRow(conversation: conversation, accent: accent)
                    }
                }
            } header: {
                HStack(alignment: .firstTextBaseline) {
                    Text(Strings.yourMessages)
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if model.conversations.count > Self.recentLimit {
                        Button(Strings.seeAll) {
                            showAllConversations = true
                        }
                        .font(.subheadline.weight(.regular))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .textCase(nil)
            }
            .headerProminence(.increased)
        } else if model.loadFailed {
            Section {
                HStack(spacing: 12) {
                    Text(Strings.errorGeneric)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(Strings.retry) {
                        Task { await model.load() }
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(accent)
                }
            }
        }
    }
}

/// Every conversation, for when there are more than the home screen shows.
struct ConversationListView: View {
    @ObservedObject var model: ConversationListModel
    @State private var selectedConversationId: String?

    private var accent: Color { Theme.accent(FeddyCore.shared.config) }

    var body: some View {
        List(model.conversations) { conversation in
            NavigationLink(tag: conversation.id, selection: $selectedConversationId) {
                ConversationDetailView(conversationId: conversation.id)
            } label: {
                ConversationRow(conversation: conversation, accent: accent)
            }
        }
        .listStyle(.plain)
        .refreshable { await model.load() }
        .navigationTitle(Strings.yourMessages)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: selectedConversationId) { id in
            if let id {
                model.markReadLocally(id)
            } else {
                Task { await model.load() }
            }
        }
    }
}

private extension View {
    /// Tightens inter-section gaps slightly on iOS 17+ so greeting, CTA,
    /// Common questions, and Your messages sit comfortably on one screen.
    @ViewBuilder
    func homeSectionSpacing() -> some View {
        if #available(iOS 17.0, *) {
            listSectionSpacing(20)
        } else {
            self
        }
    }

    /// The home screen fits on one screen almost always; it scrolls only
    /// for large text or a small phone, and should not rubber-band as a
    /// whole otherwise. iOS 15 has no way to say so and keeps the bounce.
    @ViewBuilder
    func bounceOnlyWhenScrollable() -> some View {
        if #available(iOS 16.4, *) {
            scrollBounceBehavior(.basedOnSize)
        } else {
            self
        }
    }
}
#endif
