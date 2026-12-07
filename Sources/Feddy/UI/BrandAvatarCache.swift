#if canImport(UIKit)
import SwiftUI
import UIKit

/// Lightweight in-memory image cache for brand logos and support avatars so
/// scrolling a conversation or re-rendering a bubble does not flicker back to
/// a placeholder on every layout pass.
@MainActor
final class AvatarImageCache {
    static let shared = AvatarImageCache()

    private let cache: NSCache<NSString, UIImage> = {
        let store = NSCache<NSString, UIImage>()
        store.countLimit = 40
        return store
    }()
    private var inflight: [String: Task<UIImage?, Never>] = [:]

    private init() {}

    func image(for urlString: String) -> UIImage? {
        cache.object(forKey: urlString as NSString)
    }

    func load(_ urlString: String) async -> UIImage? {
        if let hit = image(for: urlString) { return hit }
        if let existing = inflight[urlString] { return await existing.value }
        guard let url = URL(string: urlString) else { return nil }
        let task = Task<UIImage?, Never> {
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  let status = (response as? HTTPURLResponse)?.statusCode,
                  (200..<300).contains(status)
            else { return nil }
            return await Task.detached(priority: .utility) {
                UIImage(data: data)
            }.value
        }
        inflight[urlString] = task
        let loaded = await task.value
        inflight[urlString] = nil
        if let loaded {
            cache.setObject(loaded, forKey: urlString as NSString)
        }
        return loaded
    }
}

/// Renders a cached remote image, falling back to the supplied view while
/// loading or when the URL cannot be fetched.
struct CachedRemoteImage<Fallback: View>: View {
    let urlString: String?
    @ViewBuilder let fallback: () -> Fallback

    @State private var loaded: UIImage?

    var body: some View {
        Group {
            if let uiImage = currentImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                fallback()
            }
        }
        .task(id: urlString) {
            guard let urlString else {
                loaded = nil
                return
            }
            if let hit = AvatarImageCache.shared.image(for: urlString) {
                loaded = hit
                return
            }
            loaded = await AvatarImageCache.shared.load(urlString)
        }
    }

    private var currentImage: UIImage? {
        if let loaded { return loaded }
        guard let urlString else { return nil }
        return AvatarImageCache.shared.image(for: urlString)
    }
}
#endif
