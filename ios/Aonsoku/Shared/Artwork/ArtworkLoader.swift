import AonsokuKit
import Combine
import Foundation

/// Cover art and avatars for UIKit and AppKit image views, loaded as
/// `ArtworkReader` loads them for SwiftUI: from memory, the cover cache or
/// the server. Its memory cache is `ArtworkProvider`'s, shared with the
/// SwiftUI views, so a cover either toolkit has shown is there on the first
/// frame, and memory warnings purge both. Signed cover URLs stay in
/// AonsokuKit.
@MainActor
struct ArtworkLoader {
    let artwork: ArtworkProvider

    /// The cover in memory: `size` or larger, else the largest smaller size
    /// to show while `size` loads.
    func cachedImage(id: String, size: ArtworkSize) -> PlatformImage? {
        artwork.cachedImage(for: id, size: size) ?? artwork.previewImage(for: id, size: size)
    }

    /// The cover at `size`, downloading it when needed; nil when there is
    /// none or the calling task was cancelled.
    func image(id: String, size: ArtworkSize) async -> PlatformImage? {
        let image = await artwork.image(for: id, size: size)
        return Task.isCancelled ? nil : image
    }

    /// The user's avatar; nil when there is none or the calling task was
    /// cancelled.
    func avatar(username: String, size: ArtworkSize = .small) async -> PlatformImage? {
        let image = await artwork.avatar(username: username, size: size)
        return Task.isCancelled ? nil : image
    }

    /// Hands `deliver` the cover in memory at once (nil when there is none
    /// or `id` is nil), then the cover at `size` once it loads. A cover the
    /// cache stores later, after a load that found none, is delivered too.
    /// Nothing is delivered after the request is cancelled or released, so
    /// a reused cell replaces its request.
    func load(
        id: String?,
        size: ArtworkSize,
        deliver: @escaping @MainActor (PlatformImage?) -> Void
    ) -> ArtworkRequest {
        let request = ArtworkRequest(loader: self, id: id, size: size, deliver: deliver)
        request.start()
        return request
    }
}

/// A running `ArtworkLoader.load` call. Cancelling or releasing it stops
/// deliveries.
@MainActor
final class ArtworkRequest {
    let id: String?
    let size: ArtworkSize
    private let loader: ArtworkLoader
    private var deliver: (@MainActor (PlatformImage?) -> Void)?
    private var loading: AnyCancellable?
    private var cacheObservation: AnyCancellable?
    private var isComplete = false

    fileprivate init(
        loader: ArtworkLoader,
        id: String?,
        size: ArtworkSize,
        deliver: @escaping @MainActor (PlatformImage?) -> Void
    ) {
        self.loader = loader
        self.id = id
        self.size = size
        self.deliver = deliver
    }

    var isCancelled: Bool { deliver == nil }

    func cancel() {
        deliver = nil
        loading = nil
        cacheObservation = nil
    }

    fileprivate func start() {
        guard let id else {
            deliver?(nil)
            return
        }
        // `cachedImage(for:size:)` holds `size` or larger: nothing to load.
        if let image = loader.artwork.cachedImage(for: id, size: size) {
            isComplete = true
            deliver?(image)
            return
        }
        deliver?(loader.artwork.previewImage(for: id, size: size))
        let observer = NotificationCenter.default.addObserver(
            forName: .aonsokuCoverImageCached,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let cached = notification.userInfo?[ImageCacheNotification.coverArtIdKey] as? String
            MainActor.assumeIsolated {
                guard let self, cached == self.id else { return }
                self.fetch()
            }
        }
        cacheObservation = AnyCancellable {
            NotificationCenter.default.removeObserver(observer)
        }
        fetch()
    }

    private func fetch() {
        guard let id, !isComplete, !isCancelled else { return }
        let task = Task { [weak self, loader, size] in
            let image = await loader.image(id: id, size: size)
            guard let self, let image, !Task.isCancelled, !self.isComplete else { return }
            self.isComplete = true
            self.cacheObservation = nil
            self.deliver?(image)
        }
        loading = AnyCancellable { task.cancel() }
    }
}
