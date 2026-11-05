#if canImport(UIKit)
import PhotosUI
import SwiftUI
import UIKit

/// Images picked but not yet sent, shared by the compose screen and the
/// reply composer.
///
/// The bytes are held rather than uploaded on pick: someone who changes
/// their mind should not have already spent their data, and the upload has
/// to finish before the message is written anyway — a message pointing at an
/// object still in flight renders as a broken image.
@available(iOS 15.0, macOS 12.0, *)
@MainActor
final class AttachmentTrayModel: ObservableObject {
    struct Item: Identifiable {
        let id = UUID()
        let data: Data
        let filename: String
        let image: Image
    }

    @Published private(set) var items: [Item] = []
    @Published var error: String?

    /// Names are handed out here rather than taken from the picker.
    /// `PhotosPickerItem.itemIdentifier` is nil for every item the
    /// out-of-process picker returns — no photo library access, no
    /// identifier — so the old fallback ran every time and every attachment
    /// anyone ever sent was called `image.jpg`. Counts up rather than using
    /// the current item count so that removing one and picking another
    /// cannot reuse a name.
    private var nextIndex = 1

    var isFull: Bool { items.count >= AttachmentLimits.maxPerMessage }

    /// How many more the picker should let someone choose.
    var remaining: Int { max(0, AttachmentLimits.maxPerMessage - items.count) }

    func add(_ data: Data) {
        guard !isFull else {
            error = Strings.attachCountError
            return
        }
        guard data.count <= AttachmentLimits.maxBytes else {
            error = Strings.attachSizeError
            return
        }
        #if canImport(UIKit)
        guard let uiImage = UIImage(data: data) else {
            error = Strings.attachTypeError
            return
        }
        let preview = Image(uiImage: uiImage)
        #else
        let preview = Image(systemName: "photo")
        #endif
        error = nil
        items.append(Item(data: data, filename: "image-\(nextIndex).jpg", image: preview))
        nextIndex += 1
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    func clear() {
        items = []
        error = nil
        nextIndex = 1
    }

    /// Uploads in order and returns the descriptors the message write needs.
    /// Throws on the first failure: a half-attached message is worse than a
    /// send that can be retried with everything still in the tray.
    func upload(using client: APIClient) async throws -> [UploadedAttachment] {
        var out: [UploadedAttachment] = []
        for item in items {
            out.append(try await AttachmentUpload.send(item.data, filename: item.filename, api: client))
        }
        return out
    }
}

/// The image area: what has been picked, plus the tile that picks more.
///
/// Deliberately an area rather than a paperclip tucked in beside Send. A
/// paperclip is the icon for "file", and this only ever takes pictures; more
/// to the point, an icon crowded in with the buttons is not where anyone
/// looks for it — on the compose screen it was in the keyboard toolbar,
/// which meant it did not exist until the keyboard was already up.
@available(iOS 15.0, macOS 12.0, *)
struct AttachmentArea: View {
    @ObservedObject var model: AttachmentTrayModel
    var disabled: Bool

    var body: some View {
        // `PhotosPicker` is iOS 16. On 15 there is no way to attach a
        // picture at all — the only alternative, `UIImagePickerController`,
        // would make every host app declare photo library access — so the
        // strip has to go too. It used to keep its 66pt height with nothing
        // inside it, which reads as something that failed to load.
        if #available(iOS 16.0, macOS 13.0, *) {
            AttachmentStrip(model: model, disabled: disabled)
        }
    }
}

@available(iOS 16.0, macOS 13.0, *)
private struct AttachmentStrip: View {
    @ObservedObject var model: AttachmentTrayModel
    var disabled: Bool

    private let side: CGFloat = 64

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.items) { item in
                        thumbnail(item)
                    }
                    // Stays put when full rather than disappearing — a
                    // control that vanishes explains nothing.
                    addTile
                }
                .padding(.vertical, 1)
            }
            .frame(height: side + 2)
            if let error = model.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private var addTile: some View {
        AttachmentPicker(model: model, disabled: disabled) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    Color(.separator),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
                .frame(width: side, height: side)
                .overlay {
                    VStack(spacing: 2) {
                        Image(systemName: "photo")
                            .font(.system(size: 18))
                        // Digits only: "2/5" needs no translation, and
                        // it is the answer to "how many more?" right
                        // where that question gets asked.
                        Text("\(model.items.count)/\(AttachmentLimits.maxPerMessage)")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Color(.secondaryLabel))
                    .opacity(model.isFull ? 0.45 : 1)
                }
        }
        .accessibilityLabel(Strings.attach)
    }

    private func thumbnail(_ item: AttachmentTrayModel.Item) -> some View {
        item.image
            .resizable()
            .scaledToFill()
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Button {
                    model.remove(item.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.55))
                        .padding(2)
                        // 44 would cover half of a 64pt thumbnail.
                        .frame(width: 32, height: 32, alignment: .topTrailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(disabled)
            }
    }
}

/// Wraps `PhotosPicker` so the caller decides what the control looks like —
/// the compose screen wants a tile, and nothing else should have to know
/// that the picker is what sits underneath.
@available(iOS 16.0, macOS 13.0, *)
struct AttachmentPicker<Label: View>: View {
    @ObservedObject var model: AttachmentTrayModel
    var disabled: Bool
    @ViewBuilder var label: () -> Label
    @State private var selection: [PhotosPickerItem] = []

    var body: some View {
        PhotosPicker(
            // What is left, not the ceiling. Offering five when three are
            // already in the tray let someone pick five, then silently
            // dropped three of them behind a "five at most" message that
            // arrived after the choice was made.
            selection: $selection,
            // Never 0: PhotosUI reads a zero selection limit as "no limit".
            // The control is disabled once the tray is full anyway.
            maxSelectionCount: max(1, model.remaining),
            matching: .images
        ) {
            label()
        }
        .buttonStyle(.plain)
        .disabled(disabled || model.isFull)
        .onChange(of: selection) { picked in
            guard !picked.isEmpty else { return }
            selection = []
            Task {
                for item in picked {
                    guard let data = try? await item.loadTransferable(type: Data.self) else {
                        model.error = Strings.attachTypeError
                        continue
                    }
                    model.add(data)
                }
            }
        }
    }
}
#endif
