#if canImport(UIKit)
import SwiftUI

struct ConversationDetailView: View {
    @StateObject private var model: ConversationDetailModel
    @StateObject private var tray = AttachmentTrayModel()
    @State private var draft = ""
    /// Mirrors of state that lives in `UserDefaults`, which publishes
    /// nothing: without them a save or a skip would not redraw the view
    /// it happened in.
    @State private var emailBannerDismissed = false
    @State private var emailKnown = FeddyCore.shared.emailKnown
    @State private var showEmailSheet = false
    @FocusState private var replyFocused: Bool

    private var accent: Color { Theme.accent(FeddyCore.shared.config) }

    init(conversationId: String, initialReplyPending: Bool = false) {
        _model = StateObject(
            wrappedValue: ConversationDetailModel(
                conversationId: conversationId,
                initialReplyPending: initialReplyPending
            )
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            messageList
            bottomBar
        }
        .background(Theme.page)
        .navigationTitle(FeddyCore.shared.config?.brand.name ?? Strings.messages)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Stays for as long as we have no email, whether the ask
                // was skipped or never shown: skipping is honoured for
                // good, so there has to be a way back to it. Gone entirely
                // when the project cannot email replies.
                ToolbarItem(placement: .navigationBarTrailing) {
                    if FeddyCore.shared.emailCaptureEnabled && !emailKnown {
                        Button {
                            showEmailSheet = true
                        } label: {
                            Image(systemName: "envelope")
                        }
                        .accessibilityLabel(Strings.emailAdd)
                    }
                }
            }
            .sheet(isPresented: $showEmailSheet) {
                EmailAskSheet(accent: accent) { emailKnown = true }
                    .feddyLanguage()
            }
            .task {
                await model.loadInitial()
                await model.pollLoop()
            }
            .onDisappear {
                if model.replyPending {
                    FeddyCore.shared.scheduleFastReplyCheck()
                }
            }
    }

    private var firstBotSeq: Int? {
        model.parts.first(where: { $0.isFromBot })?.seq
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(Array(model.parts.enumerated()), id: \.element.seq) { index, part in
                        MessageBubble(
                            part: part,
                            accent: accent,
                            startsRun: index == 0
                                || model.parts[index - 1].authorRunKey != part.authorRunKey,
                            isFirstAutomatedReply: part.seq == firstBotSeq
                        )
                        .id(part.seq)
                    }
                    ForEach(model.pendingMessages) { pending in
                        PendingMessageBubble(message: pending) {
                            model.retry(pendingId: pending.id)
                        }
                        .id(pending.id)
                    }
                    if model.replyPending {
                        TypingIndicatorBubble(accent: accent)
                            .id(Self.typingIndicatorID)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .leading)))
                    }
                    // One view for both states rather than an if/else: a lazy
                    // stack caches its children by identity, and swapping two
                    // different views in and out at the same spot left the old
                    // row on screen with its props frozen.
                    if let state = handoffPromptState {
                        HandoffPromptRow(state: state) { seq in
                            Task { await model.requestHuman(seq: seq) }
                        }
                        .id(Self.handoffRowID)
                    }
                    if showEmailBanner {
                        EmailCaptureBanner(
                            accent: accent,
                            onSkip: {
                                FeddyCore.shared.markEmailAskDismissed()
                                emailBannerDismissed = true
                            },
                            onSaved: {
                                emailKnown = true
                                emailBannerDismissed = true
                            }
                        )
                            .id(Self.emailBannerID)
                            .padding(.top, 2)
                            // Sits on the teammate's side rather than spanning
                            // both, the way every bubble around it does.
                            .padding(.trailing, 24)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 20)
                .animation(.easeOut(duration: 0.2), value: model.replyPending)
            }
            .background(
                Theme.page
                    .onTapGesture { replyFocused = false }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 12).onChanged { _ in replyFocused = false }
            )
            .onChange(of: model.parts.count) { _ in
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: model.pendingMessages.count) { _ in
                scrollToBottom(proxy, animated: true)
            }
            .onChange(of: model.replyPending) { pending in
                if pending { scrollToBottom(proxy, animated: true) }
            }
            .onChange(of: replyFocused) { focused in
                if focused {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        scrollToBottom(proxy, animated: true)
                    }
                }
            }
            .onAppear { scrollToBottom(proxy, animated: false) }
        }
    }

    private static let emailBannerID = "feddy-email-ask"
    private static let typingIndicatorID = "feddy-typing-indicator"
    private static let handoffRowID = "feddy-handoff-row"

    private var handoffPromptState: HandoffPromptRow.State? {
        guard !model.replyPending, model.pendingMessages.isEmpty else { return nil }
        if let target = model.handoffPromptTarget, target.seq == model.parts.last?.seq {
            return .offer(seq: target.seq, disabled: model.isRequestingHuman)
        }
        if let seq = model.handedOffSeq, seq == model.parts.last?.seq {
            return .handedOff
        }
        return nil
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        let scroll = {
            if showEmailBanner {
                proxy.scrollTo(Self.emailBannerID, anchor: .bottom)
            } else if model.replyPending {
                proxy.scrollTo(Self.typingIndicatorID, anchor: .bottom)
            } else if handoffPromptState != nil {
                proxy.scrollTo(Self.handoffRowID, anchor: .bottom)
            } else if let pending = model.pendingMessages.last {
                proxy.scrollTo(pending.id, anchor: .bottom)
            } else if let last = model.parts.last {
                proxy.scrollTo(last.seq, anchor: .bottom)
            }
        }
        if animated {
            withAnimation(.easeOut(duration: 0.2), scroll)
        } else {
            scroll()
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Theme.hairline.frame(height: 0.5)
            if model.status == "closed" {
                Text(Strings.closedNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            if FeddyCore.shared.attachmentsEnabled {
                AttachmentArea(model: tray, disabled: false)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }
            composer
        }
        .background(.bar)
    }

    private var showEmailBanner: Bool {
        FeddyCore.shared.emailCaptureEnabled
            && !emailKnown && !emailBannerDismissed && !FeddyCore.shared.emailAskDismissed
            && model.hasTeammateReply
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 4) {
            replyField
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minHeight: 40)
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                // 40 + 2 + 2 is the button's 44, so bottom alignment reads as
                // centred on one line and pins to the last line as it grows.
                .padding(.vertical, 2)
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(canSend ? accent : Color(.tertiaryLabel))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(!canSend)
            .accessibilityLabel(Strings.send)
        }
        // The icon sits 5pt inside its tap area, so this still leaves it 12pt
        // from the edge, in line with the field on the other side.
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .padding(.vertical, 6)
    }

    /// Grows with the reply instead of scrolling a single line sideways.
    @ViewBuilder
    private var replyField: some View {
        if #available(iOS 16.0, *) {
            TextField(Strings.replyPlaceholder, text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($replyFocused)
        } else {
            TextField(Strings.replyPlaceholder, text: $draft)
                .submitLabel(.send)
                .onSubmit { send() }
                .focused($replyFocused)
        }
    }

    private func send() {
        let text = draft
        if model.enqueueSend(text, tray: tray) {
            draft = ""
        }
    }
}

/// Optimistic outgoing bubble rendered the instant the user taps Send.
private struct PendingMessageBubble: View {
    let message: PendingMessage
    let onRetry: () -> Void

    private var isFailed: Bool {
        if case .failed = message.state { return true }
        return false
    }

    private var errorText: String? {
        if case let .failed(reason) = message.state { return reason }
        return nil
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                if isFailed {
                    Button(action: onRetry) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(Color(.systemRed))
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Strings.retry)
                }
                Text(message.body)
                    .font(.subheadline)
                    .environment(\.layoutDirection, message.body.writingDirection)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.ownBubble)
                    .foregroundStyle(Color.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .opacity(message.state == .sending ? 0.8 : 1)
            }
            if !message.localImages.isEmpty {
                PendingAttachmentRow(
                    images: message.localImages,
                    isSending: message.state == .sending
                )
            }
            if let errorText {
                HStack(spacing: 8) {
                    Text(errorText)
                        .font(.caption2)
                        .foregroundStyle(Color(.systemRed))
                    Button(Strings.retry, action: onRetry)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color(.systemRed))
                        .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 48)
    }
}

private struct PendingAttachmentRow: View {
    let images: [AttachmentTrayModel.Item]
    let isSending: Bool

    private let tile: CGFloat = 84
    private let spacing: CGFloat = 6

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(images) { item in
                item.image
                    .resizable()
                    .scaledToFill()
                    .frame(width: tile, height: tile)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        if isSending {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.black.opacity(0.28))
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        }
                    }
            }
        }
    }
}

/// Natural three-dot typing bubble shown while a reply is on its way.
/// Uses system fills and subtle motion — never displays mechanical status copy.
private struct TypingIndicatorBubble: View {
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: ThreadAvatar.spacing) {
            SupportAvatar(
                avatarUrl: nil,
                isBot: true,
                name: FeddyCore.shared.config?.brand.name ?? "?",
                accent: accent
            )
            Group {
                if reduceMotion {
                    dots(phase: 0, animate: false)
                } else {
                    TimelineView(.periodic(from: .now, by: 0.12)) { context in
                        let t = context.date.timeIntervalSinceReferenceDate
                        dots(phase: t * 4.2, animate: true)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 48)
        .accessibilityHidden(true)
    }

    private func dots(phase: Double, animate: Bool) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                let wave = animate ? (sin(phase - Double(index) * 0.85) + 1) * 0.5 : 0.6
                Circle()
                    .fill(Color(.secondaryLabel))
                    .frame(width: 7, height: 7)
                    .opacity(0.35 + 0.65 * wave)
                    .offset(y: animate ? CGFloat(-2.5 * wave) : 0)
            }
        }
    }
}

/// One image on a message. The thread carries an API path, not a picture:
/// asking for it proves this contact owns the attachment and yields a URL
/// good for a minute. Requested when the bubble appears rather than when the
/// thread loads, so nothing long-lived is held — see `AttachmentImageStore`,
/// which owns the signing, the retry and the cache.
/// However many pictures came with one message, laid out so the bubble can
/// never grow wider than the screen.
///
/// A single image keeps its shape — that is the common case and cropping it
/// would hide what the sender was pointing at. Several become a grid of
/// equal tiles: ragged heights read as a mistake, and an unbounded row is
/// what pushed the message text off the right edge entirely. Cropping is
/// confined to the grid, and tapping any tile opens the picture whole.
private struct AttachmentRow: View {
    let attachments: [Attachment]
    let alignment: HorizontalAlignment

    private let tile: CGFloat = 84
    private let spacing: CGFloat = 6
    private let perRow = 3

    private var rows: [[Attachment]] {
        stride(from: 0, to: attachments.count, by: perRow).map {
            Array(attachments[$0..<min($0 + perRow, attachments.count)])
        }
    }

    var body: some View {
        if attachments.count == 1, let only = attachments.first {
            AttachmentThumbnail(attachment: only, tile: nil)
        } else {
            VStack(alignment: alignment, spacing: spacing) {
                ForEach(rows.indices, id: \.self) { index in
                    HStack(spacing: spacing) {
                        ForEach(rows[index]) { file in
                            AttachmentThumbnail(attachment: file, tile: tile)
                        }
                    }
                }
            }
        }
    }
}

private struct AttachmentThumbnail: View {
    let attachment: Attachment
    /// Side length when this is one tile of a grid; nil when it is the only
    /// picture and may keep its own proportions.
    let tile: CGFloat?
    @State private var showFullScreen = false

    // Capped, not framed square. A lone screenshot cropped to a tile loses
    // the very thing it was sent to show.
    private let maxWidth: CGFloat = 200
    private let maxHeight: CGFloat = 260

    var body: some View {
        AttachmentImageView(id: attachment.id) { phase in
            switch phase {
            case .loaded(let image):
                Button {
                    showFullScreen = true
                } label: {
                    sized(image)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .fullScreenCover(isPresented: $showFullScreen) {
                    AttachmentFullScreen(attachment: attachment)
                        .feddyLanguage()
                }
            case .loading:
                placeholder
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            case .failed:
                // A picture that will not load is not worth a broken-image
                // icon in the middle of a conversation. Scrolling it out of
                // view and back rebuilds this and tries again.
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func sized(_ image: Image) -> some View {
        if let tile {
            image.resizable().scaledToFill().frame(width: tile, height: tile)
        } else {
            image.resizable().scaledToFit().frame(maxWidth: maxWidth, maxHeight: maxHeight)
        }
    }

    // Exactly the size the loaded picture will take, so nothing reflows when
    // it arrives — the placeholders being larger than the images is what
    // made the first paint push the text off screen.
    private var placeholder: some View {
        Theme.surface
            .frame(width: tile ?? maxWidth, height: tile ?? maxWidth)
            .overlay(ProgressView().controlSize(.small))
    }
}

/// The picture on its own, over black. Nothing else on screen: whatever the
/// person is trying to read in the screenshot is the only thing that matters
/// here.
///
/// No zoom. What was here magnified but could not pan, so anything the
/// magnification brought within reading distance was pushed off the edges —
/// half a gesture is worse than none. A portrait screenshot fills a portrait
/// screen at its own proportions anyway, and it arrives at the size it was
/// taken (`AttachmentUpload.maxEdge`), so there is nothing to zoom towards.
private struct AttachmentFullScreen: View {
    let attachment: Attachment
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AttachmentImageView(id: attachment.id) { phase in
                switch phase {
                case .loaded(let image):
                    image
                        .resizable()
                        .scaledToFit()
                case .loading:
                    ProgressView().tint(.white)
                case .failed:
                    // Said out loud rather than spun forever. This is where
                    // an expired signature used to land, and the whole
                    // screen was black with a turning spinner on it.
                    VStack(spacing: 10) {
                        Image(systemName: "photo")
                            .font(.system(size: 30))
                        Text(Strings.errorGeneric)
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(32)
                }
            }
            .accessibilityLabel(attachment.filename)
        }
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(.black.opacity(0.45), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .padding(11)
            .accessibilityLabel(Strings.close)
        }
        // A tap anywhere is the gesture people try first.
        .onTapGesture { dismiss() }
    }
}

/// The speaker's avatar, and the column everything under it lines up on.
private enum ThreadAvatar {
    static let size: CGFloat = 32
    static let spacing: CGFloat = 8
    static let inset: CGFloat = size + spacing
}

private struct MessageBubble: View {
    let part: Part
    let accent: Color
    let startsRun: Bool
    let isFirstAutomatedReply: Bool

    private var authorLabel: String? {
        guard !part.isFromContact, startsRun else { return nil }
        return part.authorName ?? FeddyCore.shared.config?.brand.name
    }

    private var supportedActions: [PartAction] {
        guard !part.isFromContact, let actions = part.actions else { return [] }
        return actions.filter { Feddy.canTriggerAction($0.key) }
    }

    var body: some View {
        VStack(alignment: part.isFromContact ? .trailing : .leading, spacing: 3) {
            if let authorLabel {
                Text(authorLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, ThreadAvatar.inset)
            }
            HStack(alignment: .top, spacing: ThreadAvatar.spacing) {
                if !part.isFromContact {
                    avatar
                }
                Text(part.body)
                    .font(.subheadline)
                    .environment(\.layoutDirection, part.body.writingDirection)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(part.isFromContact ? Theme.ownBubble : Theme.surface)
                    .foregroundStyle(Color.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            if let attachments = part.attachments, !attachments.isEmpty {
                AttachmentRow(
                    attachments: attachments,
                    // Follows the message, not a fixed side: a last row that
                    // is not full has to hug the same edge the bubble does,
                    // or it hangs off the far side of its own block.
                    alignment: part.isFromContact ? .trailing : .leading
                )
                .padding(.leading, part.isFromContact ? 0 : ThreadAvatar.inset)
            }
            if !supportedActions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(supportedActions, id: \.key) { action in
                        Button {
                            Feddy.triggerAction(action.key)
                        } label: {
                            HStack(spacing: 6) {
                                Text(action.label)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Color.primary)
                                Image(systemName: "arrow.up.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(Theme.surface)
                            .overlay(
                                Capsule()
                                    .strokeBorder(Theme.hairline.opacity(0.6), lineWidth: 0.5)
                            )
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
                .padding(.leading, ThreadAvatar.inset)
            }
            HStack(spacing: 4) {
                Text(Self.timeFormatter.string(from: part.createdAt))
                if isFirstAutomatedReply {
                    Text("·")
                    Text(Strings.automatedNotice)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.leading, part.isFromContact ? 0 : ThreadAvatar.inset)
        }
        .frame(
            maxWidth: .infinity,
            alignment: part.isFromContact ? .trailing : .leading
        )
        .padding(part.isFromContact ? .leading : .trailing, 48)
    }

    @ViewBuilder
    private var avatar: some View {
        if startsRun {
            SupportAvatar(
                avatarUrl: part.authorAvatarUrl,
                isBot: part.isFromBot,
                name: part.authorName ?? FeddyCore.shared.config?.brand.name ?? "?",
                accent: accent
            )
        } else {
            Color.clear.frame(width: ThreadAvatar.size, height: ThreadAvatar.size)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = FeddyLanguage.locale
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()
}

/// Unified support avatar: explicit avatar URL first, brand logo for automated
/// replies when configured, falling back to an initial circle in the brand
/// colour. Never renders a robot or sparkle badge.
private struct SupportAvatar: View {
    let avatarUrl: String?
    let isBot: Bool
    let name: String
    let accent: Color

    private var resolvedUrl: String? {
        if let avatarUrl, !avatarUrl.isEmpty { return avatarUrl }
        if isBot, let logo = FeddyCore.shared.config?.brand.logoUrl, !logo.isEmpty {
            return logo
        }
        return nil
    }

    var body: some View {
        CachedRemoteImage(urlString: resolvedUrl) {
            initialCircle
        }
        .frame(width: ThreadAvatar.size, height: ThreadAvatar.size)
        .clipShape(Circle())
    }

    private var initialCircle: some View {
        Circle()
            .fill(accent)
            .overlay(
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: ThreadAvatar.size * 0.45, weight: .semibold))
                    .foregroundStyle(Theme.onAccent(FeddyCore.shared.config))
            )
    }
}

/// Subtle escape hatch below the latest automated reply so users are never
/// trapped with an automated answer when they need a person.
private struct HandoffPromptRow: View {
    enum State: Equatable {
        case offer(seq: Int, disabled: Bool)
        case handedOff
    }

    let state: State
    let onRequestHuman: (Int) -> Void

    var body: some View {
        Group {
            switch state {
            case let .offer(seq, disabled):
                Button {
                    onRequestHuman(seq)
                } label: {
                    Text(Strings.talkToHuman)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Theme.surface)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(disabled)
            case .handedOff:
                Text(Strings.handedOffNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, ThreadAvatar.inset)
        .padding(.trailing, 48)
    }
}

/// Second-chance email ask (spec flow): a teammate replied but we have
/// no email for this contact yet.
private struct EmailCaptureBanner: View {
    let accent: Color
    let onSkip: () -> Void
    let onSaved: () -> Void

    @State private var email = ""
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Strings.emailPromptTitle)
                .font(.subheadline.weight(.semibold))
            // A line of its own: side by side with the buttons it was just
            // another field competing with the reply box below it.
            TextField(Strings.emailPlaceholder, text: $email)
                .textFieldStyle(.plain)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Theme.page)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(Color(.systemRed))
            }
            // Trailing, with the primary action last: the leading corner is
            // where the system puts what you are meant to skip past.
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(Strings.emailSkip, action: onSkip)
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                Button(Strings.emailSave) { save() }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .opacity(saved ? 0 : 1)
    }

    private func save() {
        Task {
            let message = await EmailCapture.save(email)
            guard message == nil else {
                error = message
                return
            }
            error = nil
            saved = true
            onSaved()
        }
    }
}

#endif
