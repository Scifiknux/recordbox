import SwiftUI
import AVFoundation
import ImageIO

private actor ArtworkCache {
    static let shared = ArtworkCache()
    private var images: [URL: Data] = [:]
    private var order: [URL] = []

    func data(for url: URL) async -> Data? {
        if let data = images[url] { return data }
        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.commonMetadata),
              let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork).first,
              let data = try? await item.load(.dataValue), !data.isEmpty, data.count <= 10 * 1024 * 1024 else { return nil }
        // Only cache the compact thumbnail, never the full embedded cover.
        guard let thumbnail = Self.thumbnailData(data) else { return nil }
        if images[url] == nil { order.append(url) }
        images[url] = thumbnail
        while order.count > 48 { images.removeValue(forKey: order.removeFirst()) }
        return thumbnail
    }

    private static func thumbnailData(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 256,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

struct TrackArtwork: View {
    let url: URL?
    var size: CGFloat = 72
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size > 60 ? 14 : 10).fill(Theme.accent.opacity(0.12))
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "opticaldisc.fill")
                    .font(.system(size: size * 0.48)).foregroundStyle(Theme.accent)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size > 60 ? 14 : 10))
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            guard let url else { return }
            let data = await ArtworkCache.shared.data(for: url)
            guard !Task.isCancelled else { return }
            if let data { image = UIImage(data: data) }
        }
    }
}

struct TrackArtworkBackdrop: View {
    let url: URL?
    @State private var image: UIImage?
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Theme.bg
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height).blur(radius: 7)
                    Color.black.opacity(0.76)
                }
            }.clipped()
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: url) {
            image = nil
            guard let url else { return }
            let data = await ArtworkCache.shared.data(for: url)
            guard !Task.isCancelled else { return }
            if let data { image = UIImage(data: data) }
        }
    }
}
