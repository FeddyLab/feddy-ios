#if canImport(UIKit)
import SwiftUI

/// Compose form (body + optional category), followed by the post-submit
/// optional email ask. Email is never a required field before submitting.
struct NewConversationView: View {
    let onOpenConversation: (String, Bool) -> Void

    @StateObject private var model = ComposeModel()
    @StateObject private var tray = AttachmentTrayModel()
    @FocusState private var editorFocused: Bool
    @Environment(\.presentationMode) private var presentationMode

    private var accent: Color { Theme.accent(FeddyCore.shared.config) }
    /// Never empty: a topic is required, so a failed config fetch falls
    /// back to the seeded set rather than leaving nothing to pick.
    private var categories: [FeddyConfig.Category] {
        let configured = FeddyCore.shared.config?.categories ?? []
        return configured.isEmpty ? FeddyConfig.fallbackCategories : configured
    }

    private var hasText: Bool {
        !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Something is written and the topic is the only thing left in the way,
    /// which is the one moment a disabled send button needs explaining.
    private var topicIsBlocking: Bool { hasText && model.categoryCode == nil }

    var body: some View {
        NavigationView {
            Group {
                if let created = model.createdConversation {
                    // Someone who declined the ask once is not asked again
                    // on the next submit — without the dismissed check this
                    // screen reappeared after every message they sent. A
                    // project that cannot email replies never asks at all.
                    if !FeddyCore.shared.emailCaptureEnabled
                        || FeddyCore.shared.emailKnown
                        || FeddyCore.shared.emailAskDismissed {
                        Color.clear.onAppear {
                            onOpenConversation(created.id, created.isReplyPending)
                        }
                    } else {
                        SubmittedView(accent: accent) {
                            onOpenConversation(created.id, created.isReplyPending)
                        }
                    }
                } else {
                    composeForm
                }
            }
            .navigationTitle(Strings.newMessage)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    // A form sheet cancels; only the root panel closes.
                    Button {
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Strings.cancel)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if editorFocused {
                        Button { editorFocused = false } label: {
                            Image(systemName: "keyboard.chevron.compact.down")
                        }
                        .accessibilityLabel(Strings.done)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var composeForm: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                if !categories.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        // The label doubles as the empty-state prompt: a row of
                        // unselected chips has nowhere to put a placeholder, and
                        // "Topic" alone never says a topic is required.
                        Text(
                            model.categoryCode == nil
                                ? Strings.categoryChoose
                                : Strings.categoryHint
                        )
                        .font(.footnote)
                        // Speak up only once the topic is the one thing left
                        // holding up a send; picking one silences it again.
                        .foregroundStyle(topicIsBlocking ? accent : Color.secondary)
                        categoryField
                    }
                }
                editor
                if FeddyCore.shared.attachmentsEnabled {
                    AttachmentArea(model: tray, disabled: model.isSubmitting)
                }
                if let error = model.submitError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(
                Theme.page
                    .onTapGesture { editorFocused = false }
            )
            sendBar
        }
        .background(Theme.page)
        .task {
            // Delay focus briefly so the sheet presentation finishes cleanly
            // while keeping the topic chips visible above the editor.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, model.createdConversation == nil else { return }
            editorFocused = true
        }
    }

    /// One tap, always one line: a dropdown that wrapped onto two lines
    /// read as a form field nobody wanted to fill in.
    private var categoryField: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories, id: \.code) { category in
                    let isSelected = model.categoryCode == category.code
                    Button {
                        editorFocused = false
                        model.categoryCode = category.code
                    } label: {
                        Text(category.displayLabel)
                            .font(.subheadline)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(isSelected ? accent : Theme.surface)
                            .foregroundStyle(
                                isSelected
                                    ? Theme.onAccent(FeddyCore.shared.config)
                                    : Color.primary
                            )
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $model.text)
                .focused($editorFocused)
                .transparentScrollBackground()
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
                .frame(maxHeight: .infinity)
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            if model.text.isEmpty {
                Text(Strings.composePlaceholder)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 16)
                    .allowsHitTesting(false)
            }
        }
    }

    private var sendBar: some View {
        Button {
            Task { await model.submit(tray: tray) }
        } label: {
            ZStack {
                // Kept in place, merely hidden: the label is what gives the
                // button its height, so swapping it out makes the bar jump.
                Text(Strings.send)
                    .opacity(model.isSubmitting ? 0 : 1)
                if model.isSubmitting {
                    ProgressView()
                        // `controlSize(.large)` sizes the button, but it also
                        // reaches the label and blows the spinner up.
                        .controlSize(.regular)
                        .tint(Theme.onAccent(FeddyCore.shared.config))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(accent)
        // Submitting keeps the filled look so the spinner stays legible; the
        // model already refuses a second submit while one is in flight.
        .disabled(model.categoryCode == nil || !hasText)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(alignment: .top) {
            // Same ground as the page, parted by a hairline: `.bar` reads as
            // a second panel bolted to the bottom of the form.
            ZStack(alignment: .top) {
                Theme.page
                Theme.hairline.frame(height: 0.5)
            }
            .ignoresSafeArea()
        }
    }
}

private extension View {
    /// `TextEditor` paints its own opaque background, which sits on top of
    /// the surface fill and reads as a box inside a box. Hiding it is iOS 16+;
    /// on iOS 15 the editor keeps the system fill, which is legible on its own.
    @ViewBuilder
    func transparentScrollBackground() -> some View {
        if #available(iOS 16.0, *) {
            scrollContentBackground(.hidden)
        } else {
            self
        }
    }
}

/// Post-submit confirmation with the optional email ask (spec flow:
/// confirm first, then offer email notifications, always skippable).
private struct SubmittedView: View {
    let accent: Color
    let onContinue: () -> Void

    @State private var email = ""
    @State private var error: String?
    @State private var isSaving = false

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(accent)
            Text(FeddyCore.shared.config?.replySlaText ?? Strings.submittedFallback)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(Strings.emailPromptTitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            TextField(Strings.emailPlaceholder, text: $email)
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Button(Strings.emailSave) { save() }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .disabled(isSaving || email.trimmingCharacters(in: .whitespaces).isEmpty)
            Button(Strings.emailSkip) {
                FeddyCore.shared.markEmailAskDismissed()
                onContinue()
            }
            .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page)
    }

    private func save() {
        isSaving = true
        Task {
            defer { isSaving = false }
            let message = await EmailCapture.save(email)
            guard message == nil else {
                error = message
                return
            }
            error = nil
            onContinue()
        }
    }
}
#endif
