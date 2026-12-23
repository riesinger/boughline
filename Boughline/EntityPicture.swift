import CryptoKit
import SwiftUI
import UIKit

extension Entity {
    /// The `entity_picture` attribute: a path on the Home Assistant server, such as a person's uploaded photo, or a URL.
    var picturePath: String? {
        attributes.string("entity_picture").flatMap { $0.isEmpty ? nil : $0 }
    }
}

extension HomeModel {
    /// Resolves an `entity_picture` against the address in use. Only HTTP(S) URLs are loaded.
    func pictureURL(for path: String) -> URL? {
        if path.hasPrefix("/") {
            guard let base = endpoint ?? server, !path.hasPrefix("//") else { return nil }
            var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
            let basePath = components?.path.hasSuffix("/") == true ? String(components!.path.dropLast()) : components?.path ?? ""
            let parts = path.split(separator: "?", maxSplits: 1)
            components?.path = basePath + parts[0]
            components?.percentEncodedQuery = parts.count > 1 ? String(parts[1]) : nil
            return components?.url
        }
        guard let url = URL(string: path), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    /// Whether a URL is on the Home Assistant server, so it may receive the access token.
    func isHomeAssistantOrigin(_ url: URL) -> Bool {
        let bases: [URL] = [endpoint, server, remoteAccess?.url].compactMap { $0 }
        return bases.contains { Self.origin(of: $0) == Self.origin(of: url) }
    }

    private static func origin(of url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let port: Int = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(url.host?.lowercased() ?? ""):\(port)"
    }

    /// Loads a picture, scaled down to `maxPixelSize`. `cacheKey` identifies pictures whose URL changes, such as signed media URLs.
    /// `reload` fetches a fresh copy, for pictures that change under the same key, such as vacuum maps.
    func loadPicture(_ path: String, maxPixelSize: CGFloat = 256, cacheKey: String? = nil, reload: Bool = false) async -> UIImage? {
        // Pictures are keyed by their path, so they stay available when switching between home and remote addresses.
        let identity = cacheKey ?? path
        let key = (server.map { "\($0.absoluteString)|\(identity)" } ?? identity) + (maxPixelSize == 256 ? "" : "|\(Int(maxPixelSize))")
        if !reload, let cached = await PictureCache.shared.image(for: key) { return cached }
        guard let url = pictureURL(for: path) else { return nil }
        var request = URLRequest(url: url)
        let data: Data
        do {
            if isHomeAssistantOrigin(url) {
                // Some pictures, such as camera snapshots, need the session. Never follow redirects with the token.
                request.setValue("Bearer \(try await webAccessToken(force: false).token)", forHTTPHeaderField: "Authorization")
                let (body, status) = try await HomeAssistantHTTP.send(request)
                try HomeAssistantHTTP.check(status)
                data = body
            } else {
                let (body, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) == true else { return nil }
                data = body
            }
        } catch {
            return nil
        }
        guard let original = UIImage(data: data) else { return nil }
        let scale = min(1, maxPixelSize / max(original.size.width * original.scale, original.size.height * original.scale, 1))
        let size = CGSize(width: (original.size.width * original.scale * scale).rounded(),
                          height: (original.size.height * original.scale * scale).rounded())
        let image = original.preparingThumbnail(of: size) ?? original
        // Backgrounds are photos: keep a smaller copy on disk than the original.
        let stored = maxPixelSize > 256 ? image.jpegData(compressionQuality: 0.85) ?? data : data
        await PictureCache.shared.store(image, data: stored, for: key)
        return image
    }
}

/// Entity pictures in memory and on disk, so tiles look the same at the next launch, even offline.
actor PictureCache {
    static let shared = PictureCache()
    private var memory: [String: UIImage] = [:]

    private static var directory: URL {
        URL.cachesDirectory.appending(path: "Pictures", directoryHint: .isDirectory)
    }

    private static func file(for key: String) -> URL {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: name, directoryHint: .notDirectory)
    }

    func image(for key: String) -> UIImage? {
        if let image = memory[key] { return image }
        guard let data = try? Data(contentsOf: Self.file(for: key)), let image = UIImage(data: data) else { return nil }
        memory[key] = image
        return image
    }

    func store(_ image: UIImage, data: Data, for key: String) {
        memory[key] = image
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        try? data.write(to: Self.file(for: key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func removeAll() {
        memory = [:]
        try? FileManager.default.removeItem(at: Self.directory)
    }
}

/// A round entity picture. Shows the fallback until the picture has loaded, or if it can't.
struct EntityPicture<Fallback: View>: View {
    let model: HomeModel
    let path: String?
    var size: Double = 44
    @ViewBuilder let fallback: () -> Fallback
    @State private var image: UIImage?
    @State private var loadedPath: String?

    var body: some View {
        Group {
            if let image, loadedPath == path {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(.circle)
            } else {
                fallback()
            }
        }
        .accessibilityHidden(true)
        .task(id: PictureKey(path: path, session: model.sessionID, online: model.isOnline)) {
            guard let path else {
                image = nil
                return
            }
            if let loaded = await model.loadPicture(path), !Task.isCancelled {
                image = loaded
                loadedPath = path
            }
        }
    }

    private struct PictureKey: Equatable {
        let path: String?
        let session: UUID
        let online: Bool
    }
}
