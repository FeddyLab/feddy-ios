#if canImport(UIKit)
import Foundation

@MainActor
final class ConversationListModel: ObservableObject {
    @Published var conversations: [ConversationSummary] = []
    @Published var isLoading = false
    @Published var loadFailed = false

    private var hasLoaded = false

    func load() async {
        guard let client = FeddyCore.shared.client else { return }
        // Only the very first load swaps the whole screen for a spinner;
        // later refreshes update in place.
        if !hasLoaded { isLoading = true }
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            conversations = try await client.conversations().conversations
            loadFailed = false
        } catch {
            loadFailed = conversations.isEmpty
        }
    }

    /// Keeps the list fresh while the panel is open: without this a reply
    /// arriving mid-session only shows up on a manual refresh.
    func pollLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            // A failed config fetch leaves the compose form without topics,
            // so keep retrying it alongside the list. Once loaded this is
            // a no-op.
            await FeddyCore.shared.loadConfig()
            await load()
        }
    }

    /// Opening a thread clears its unread dot without waiting for the
    /// round trip; the detail view reports the read to the server.
    func markReadLocally(_ conversationId: String) {
        guard let index = conversations.firstIndex(where: { $0.id == conversationId }) else { return }
        conversations[index].seenSeq = conversations[index].lastSeq
    }
}

/// Holds the cloud FAQ list, seeded synchronously from the on-disk cache for
/// 0ms first paint and revalidated silently in the background via ETag.
@MainActor
final class FAQListModel: ObservableObject {
    @Published var items: [FAQItem]

    init() {
        items = FeddyCore.shared.cachedFAQ()
    }

    func refresh() async {
        let latest = await FeddyCore.shared.refreshFAQ()
        if latest != items {
            items = latest
        }
    }
}

/// An optimistic message displayed immediately on tap until the server
/// confirms it with a permanent seq, or kept in place for one-tap retry on
/// network failure.
@MainActor
struct PendingMessage: Identifiable {
    enum State: Equatable {
        case sending
        case failed(String)
    }

    let id: UUID
    let body: String
    let localImages: [AttachmentTrayModel.Item]
    let idempotencyKey: String
    let createdAt: Date
    var state: State
}

@MainActor
final class ConversationDetailModel: ObservableObject {
    @Published private(set) var conversationId: String
    @Published var parts: [Part] = []
    @Published var pendingMessages: [PendingMessage] = []
    @Published var subject: String?
    @Published var status = "open"
    /// True while the server is preparing an automated reply; drives the
    /// typing indicator bubble and switches polling to 1.5s.
    @Published var replyPending: Bool
    @Published var isRequestingHuman = false
    /// Seq of the auto-reply the user just escalated to a person.
    @Published var handedOffSeq: Int?

    private var reportedSeq = 0
    private var deliveryTask: Task<Void, Never>?

    private static let normalPollInterval: UInt64 = 5_000_000_000
    private static let fastPollInterval: UInt64 = 1_500_000_000
    private static let pollSleepStep: UInt64 = 500_000_000

    init(conversationId: String, initialReplyPending: Bool = false) {
        self.conversationId = conversationId
        self.replyPending = initialReplyPending
    }

    var maxSeq: Int { parts.last?.seq ?? 0 }
    /// The email ask follows a person's reply, not an automated one: an
    /// automated answer gives no reason to expect mail worth being notified about.
    var hasTeammateReply: Bool { parts.contains { $0.authorType == "teammate" } }

    /// The latest automated reply that has not been escalated yet, while the
    /// thread is still open and no human teammate has replied after it.
    var handoffPromptTarget: Part? {
        guard status != "closed" else { return nil }
        guard let bot = parts.last(where: { $0.isFromBot }), bot.botFeedback == nil else {
            return nil
        }
        if parts.contains(where: { $0.seq > bot.seq && $0.authorType == "teammate" }) {
            return nil
        }
        return bot
    }

    func requestHuman(seq: Int) async {
        guard let client = FeddyCore.shared.client, !isRequestingHuman else { return }
        isRequestingHuman = true
        defer { isRequestingHuman = false }
        do {
            let result = try await client.sendBotFeedback(
                conversationId: conversationId, seq: seq, helpful: false
            )
            if let index = parts.firstIndex(where: { $0.seq == seq }) {
                parts[index].botFeedback = "not_helpful"
            }
            handedOffSeq = seq
            replyPending = false
            if result.status == "closed" {
                status = "closed"
            }
            // Pull the immediate reassurance message written server-side.
            await pollOnce()
        } catch {
            if let index = parts.firstIndex(where: { $0.seq == seq }) {
                parts[index].botFeedback = "not_helpful"
            }
            handedOffSeq = seq
        }
    }

    func loadInitial() async {
        guard let client = FeddyCore.shared.client else { return }
        FeddyCore.shared.cancelFastReplyCheck()
        guard let detail = try? await client.conversation(id: conversationId) else { return }
        parts = detail.parts
        subject = detail.subject
        status = detail.status
        replyPending = detail.isReplyPending
        await reportRead()
    }

    func pollLoop() async {
        while !Task.isCancelled {
            var elapsed: UInt64 = 0
            while !Task.isCancelled {
                let target = replyPending ? Self.fastPollInterval : Self.normalPollInterval
                if elapsed >= target { break }
                let step = min(Self.pollSleepStep, target - elapsed)
                try? await Task.sleep(nanoseconds: step)
                elapsed += step
            }
            guard !Task.isCancelled else { return }
            await pollOnce()
        }
    }

    func pollOnce() async {
        guard let client = FeddyCore.shared.client else { return }
        guard let fresh = try? await client.conversation(id: conversationId, sinceSeq: maxSeq)
        else { return }
        subject = fresh.subject ?? subject
        status = fresh.status
        replyPending = fresh.isReplyPending
        guard !fresh.parts.isEmpty else { return }
        merge(fresh.parts)
        await reportRead()
    }

    /// Inserts an optimistic bubble right away, clears the attachment tray,
    /// and delivers in order in the background. Returns true when accepted.
    @discardableResult
    func enqueueSend(_ text: String, tray: AttachmentTrayModel? = nil) -> Bool {
        guard FeddyCore.shared.client != nil else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let images = tray?.items ?? []
        let pending = PendingMessage(
            id: UUID(),
            body: trimmed,
            localImages: images,
            idempotencyKey: UUID().uuidString,
            createdAt: Date(),
            state: .sending
        )
        pendingMessages.append(pending)
        tray?.clear()
        scheduleDelivery(pendingId: pending.id)
        return true
    }

    func retry(pendingId: UUID) {
        guard let index = pendingMessages.firstIndex(where: { $0.id == pendingId }) else { return }
        guard case .failed = pendingMessages[index].state else { return }
        pendingMessages[index].state = .sending
        scheduleDelivery(pendingId: pendingId)
    }

    private func scheduleDelivery(pendingId: UUID) {
        let previous = deliveryTask
        deliveryTask = Task { [weak self] in
            await previous?.value
            await self?.deliver(pendingId: pendingId)
        }
    }

    private func deliver(pendingId: UUID) async {
        guard let client = FeddyCore.shared.client,
              let item = pendingMessages.first(where: { $0.id == pendingId })
        else { return }
        do {
            var uploaded: [UploadedAttachment] = []
            for image in item.localImages {
                uploaded.append(
                    try await AttachmentUpload.send(image.data, filename: image.filename, api: client)
                )
            }
            let result = try await client.appendPart(
                conversationId: conversationId,
                body: item.body,
                attachments: uploaded,
                idempotencyKey: item.idempotencyKey
            )
            if result.conversationId != conversationId {
                // Closed for 7+ days: the server started a fresh conversation.
                conversationId = result.conversationId
                parts = []
                reportedSeq = 0
                pendingMessages.removeAll { $0.id == pendingId }
                replyPending = result.isReplyPending
                await loadInitial()
            } else {
                replyPending = result.isReplyPending
                await pollOnce()
                if !parts.contains(where: { $0.seq == result.seq }) {
                    merge([
                        Part(
                            seq: result.seq,
                            authorType: "contact",
                            body: item.body,
                            createdAt: item.createdAt,
                            authorName: nil,
                            authorAvatarUrl: nil,
                            attachments: nil,
                            actions: nil,
                            botFeedback: nil
                        ),
                    ])
                }
                pendingMessages.removeAll { $0.id == pendingId }
            }
        } catch let error as APIError {
            updatePendingState(
                pendingId,
                state: .failed(error.isRateLimited ? Strings.rateLimited : Strings.errorGeneric)
            )
        } catch {
            updatePendingState(pendingId, state: .failed(Strings.errorGeneric))
        }
    }

    private func updatePendingState(_ id: UUID, state: PendingMessage.State) {
        guard let index = pendingMessages.firstIndex(where: { $0.id == id }) else { return }
        pendingMessages[index].state = state
    }

    private func merge(_ incoming: [Part]) {
        var bySeq = Dictionary(uniqueKeysWithValues: parts.map { ($0.seq, $0) })
        for part in incoming { bySeq[part.seq] = part }
        parts = bySeq.values.sorted { $0.seq < $1.seq }
    }

    /// Having the thread on screen is what "read" means for the end
    /// user: report the highest rendered seq.
    private func reportRead() async {
        guard let client = FeddyCore.shared.client else { return }
        let seq = maxSeq
        guard seq > reportedSeq else { return }
        if (try? await client.markRead(conversationId: conversationId, seenSeq: seq)) != nil {
            reportedSeq = seq
            FeddyCore.shared.refresh()
        }
    }
}

@MainActor
final class ComposeModel: ObservableObject {
    @Published var text = ""
    @Published var categoryCode: String?
    @Published var isSubmitting = false
    @Published var submitError: String?
    @Published var createdConversation: CreatedConversation?

    private var pendingIdempotencyKey: String?

    func submit(tray: AttachmentTrayModel? = nil) async {
        guard let client = FeddyCore.shared.client, !isSubmitting else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSubmitting = true
        submitError = nil
        defer { isSubmitting = false }
        let key = pendingIdempotencyKey ?? UUID().uuidString
        pendingIdempotencyKey = key
        do {
            let files = try await tray?.upload(using: client) ?? []
            let created = try await client.createConversation(
                body: trimmed, categoryCode: categoryCode, attachments: files, idempotencyKey: key
            )
            pendingIdempotencyKey = nil
            tray?.clear()
            createdConversation = created
        } catch let error as APIError {
            submitError = error.isRateLimited ? Strings.rateLimited : Strings.errorGeneric
        } catch {
            submitError = Strings.errorGeneric
        }
    }
}
#endif
