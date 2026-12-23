import Observation
import SwiftUI
import UIKit

/// A photo the user chose on this device as the dashboard background.
@MainActor @Observable
final class WallpaperStore {
    private(set) var image: UIImage?

    nonisolated private static var file: URL {
        URL.applicationSupportDirectory.appending(path: "Wallpaper.jpg", directoryHint: .notDirectory)
    }

    init() {
        image = (try? Data(contentsOf: Self.file)).flatMap(UIImage.init(data:))
    }

    /// Saves a photo, scaled down so it stays small on disk and quick to blur.
    func set(_ data: Data) async throws {
        let scaled = try await Task.detached(priority: .userInitiated) { () throws -> Data in
            guard let original = UIImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
            let pixels = CGSize(width: original.size.width * original.scale, height: original.size.height * original.scale)
            let scale = min(1, 2400 / max(pixels.width, pixels.height, 1))
            let size = CGSize(width: (pixels.width * scale).rounded(), height: (pixels.height * scale).rounded())
            let image = original.preparingThumbnail(of: size) ?? original
            guard let jpeg = image.jpegData(compressionQuality: 0.85) else { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
            try jpeg.write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return jpeg
        }.value
        image = UIImage(data: scaled)
    }

    func remove() {
        try? FileManager.default.removeItem(at: Self.file)
        image = nil
    }
}

extension HomeModel {
    /// Loads a view's background image. Media source IDs resolve to signed URLs, which are cached by their ID.
    func loadBackground(_ background: LovelaceBackground) async -> UIImage? {
        if let loaded = viewBackgrounds[background] { return loaded }
        var path = background.image
        if background.isMediaSource {
            let id = background.image
            guard let resolved = try? await withClient({ client in
                try await client.withWebSocket { socket in
                    try await socket.request(ResolvedMedia.self, .init(type: "media_source/resolve_media", id: 1,
                                                                       mediaContentID: id))
                }
            }) else {
                // Offline, the cached copy still shows.
                let cached = await loadPicture("", maxPixelSize: 2400, cacheKey: id)
                if let cached { viewBackgrounds[background] = cached }
                return cached
            }
            path = resolved.url
        }
        let image = await loadPicture(path, maxPixelSize: 2400, cacheKey: background.image)
        if let image { viewBackgrounds[background] = image }
        return image
    }

    private struct ResolvedMedia: Decodable, Sendable { let url: String }
}

/// The dashboard background: a blurred photo, dimmed so white text and glass stay legible, or the default gradient.
struct DashboardBackdrop: View {
    let image: UIImage?
    var opacity: Double = 1
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            HomeWallpaper()
            if let image {
                Color.black
                // A flexible view takes the full, safe-area-ignoring size; the photo fills it.
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: reduceTransparency ? 30 : 8, opaque: true)
                            .opacity(opacity)
                    }
                    .clipped()
                LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0.15), .black.opacity(0.4)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension View {
    /// Over a photo, content and bars use white text, as on Apple Home's wallpapers.
    /// This never changes the view's identity, so scroll positions survive when a photo arrives.
    func onPhotoBackdrop(_ isPhoto: Bool) -> some View {
        modifier(PhotoBackdropStyle(isPhoto: isPhoto))
    }
}

private struct PhotoBackdropStyle: ViewModifier {
    let isPhoto: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, isPhoto ? .dark : colorScheme)
            .toolbarColorScheme(isPhoto ? .dark : nil, for: .navigationBar, .tabBar)
    }
}
