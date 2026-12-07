#if canImport(UIKit)
import SwiftUI

struct FeddyRootView: View {
    let startInCompose: Bool
    /// A thread to open on arrival, as when the reply popup is tapped.
    var initialConversationId: String?

    @StateObject private var model = ConversationListModel()
    @StateObject private var faqModel = FAQListModel()
    @State private var showCompose = false
    @State private var selectedConversationId: String?
    @State private var pendingOpen: (id: String, replyPending: Bool)?
    @State private var replyPendingConversationId: String?
    @Environment(\.presentationMode) private var presentationMode

    var body: some View {
        NavigationView {
            HomeView(
                model: model,
                faqModel: faqModel,
                selectedConversationId: $selectedConversationId,
                replyPendingConversationId: replyPendingConversationId,
                onNewMessage: { showCompose = true }
            )
            .safeAreaInset(edge: .bottom, spacing: 0) { poweredBy }
            // The greeting is the title; a bar title would say it twice.
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Strings.close)
                }
            }
        }
        .navigationViewStyle(.stack)
        .feddyLanguage()
        .sheet(isPresented: $showCompose, onDismiss: openPendingConversation) {
            NewConversationView { conversationId, replyPending in
                pendingOpen = (conversationId, replyPending)
                showCompose = false
            }
            .feddyLanguage()
        }
        .task {
            if startInCompose { showCompose = true }
            async let configTask: Void = FeddyCore.shared.loadConfig()
            async let faqTask: Void = faqModel.refresh()
            await configTask
            await model.load()
            await faqTask
            if let id = initialConversationId { selectedConversationId = id }
            await model.pollLoop()
        }
        .onChange(of: selectedConversationId) { id in
            if let id {
                // Clear the row's dot immediately; the detail view reports
                // the read to the server as soon as the thread is on screen.
                model.markReadLocally(id)
            } else {
                // Back from a thread: pick up read state and any new replies.
                replyPendingConversationId = nil
                Task { await model.load() }
            }
        }
        .onDisappear { FeddyCore.shared.refresh() }
    }

    /// The line the free and Pro plans carry; Business turns it off through
    /// the config. Re-evaluated on every render, so it disappears the
    /// moment the config lands.
    @ViewBuilder
    private var poweredBy: some View {
        if FeddyCore.shared.brandingEnabled {
            PoweredByFeddy()
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .background(Theme.groupedPage)
        }
    }

    /// Opening the new thread waits for the compose sheet to finish
    /// dismissing, so the push animates instead of being swallowed, and
    /// waits for the reload so the row the link binds to exists.
    @MainActor
    private func openPendingConversation() {
        guard let target = pendingOpen else { return }
        pendingOpen = nil
        replyPendingConversationId = target.replyPending ? target.id : nil
        Task {
            await model.load()
            selectedConversationId = target.id
        }
    }
}
#endif
