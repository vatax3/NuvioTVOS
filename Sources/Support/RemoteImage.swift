import SwiftUI
import UIKit
import ImageIO
import os

// MARK: - Loader

/// Coil stands in for this on Android. Here: a small two-tier cache (RAM + URLCache-backed
/// disk) with request coalescing, sized for the handful of rails visible on a TV screen.
///
/// Images are decoded here, off the main thread, at the size they are drawn: port of upstream's
/// "decode posters at card size" (1.2.0-beta.5, 0845ea3b7), where Coil decodes at the size each
/// card requests. Adaptation: Coil is told a size; here the view reports the size it was laid out
/// at, and the decode is keyed on the pixels that size needs, so a poster drawn at two sizes is
/// decoded twice and one drawn twice at the same size once.
actor ImageLoader {
    static let shared = ImageLoader()

    /// Decoded sizes are rounded up to this many pixels, so a frame that moves by a point does not
    /// decode the same image again.
    static let pixelStep = 32

    private let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 192 * 1024 * 1024
        return cache
    }()

    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    /// Each source's pixel size, read from its header, so a cache key can be worked out before
    /// anything is decoded.
    private var sourceSizes: [URL: CGSize] = [:]
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 512 * 1024 * 1024,
            diskPath: "nuvio-images"
        )
        session = URLSession(configuration: config)
    }

    /// What an image is drawn into: a size in pixels and how the image fills it. `nil` decodes the
    /// whole image.
    struct Target: Hashable, Sendable {
        var pixels: CGSize
        var fills: Bool
    }

    func cached(_ url: URL, target: Target? = nil) -> UIImage? {
        guard let key = cacheKey(url, target: target) else { return nil }
        return memory.object(forKey: key as NSString)
    }

    func image(for url: URL, target: Target? = nil) async -> UIImage? {
        if let key = cacheKey(url, target: target), let hit = memory.object(forKey: key as NSString) {
            return hit
        }
        let flightKey = "\(url.absoluteString)#\(target.map { "\($0.pixels.width)x\($0.pixels.height)\($0.fills)" } ?? "full")"
        if let existing = inFlight[flightKey] { return await existing.value }

        let task = Task<UIImage?, Never> { [session] in
            guard let (data, response) = try? await session.data(from: url) else { return nil }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return nil
            }
            // Decoded beside the actor, so a large backdrop does not hold up every poster behind it.
            let decoded = await Task.detached(priority: .userInitiated) {
                Self.decode(data, target: target)
            }.value
            guard let decoded else { return nil }
            if let size = decoded.sourceSize { self.sourceSizes[url] = size }
            let key = Self.key(url, maxPixel: decoded.maxPixel)
            if let hit = self.memory.object(forKey: key as NSString) { return hit }
            self.memory.setObject(decoded.image, forKey: key as NSString, cost: decoded.image.estimatedCost)
            return decoded.image
        }
        inFlight[flightKey] = task
        let image = await task.value
        inFlight[flightKey] = nil
        return image
    }

    struct Decoded: @unchecked Sendable {
        var image: UIImage
        var sourceSize: CGSize?
        var maxPixel: Int
    }

    /// Decodes `data` at `maxPixel(source:target:)`, applying the file's orientation.
    nonisolated static func decode(_ data: Data, target: Target?) -> Decoded? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let size = pixelSize(of: source) else {
            return UIImage(data: data).map { Decoded(image: $0, sourceSize: nil, maxPixel: 0) }
        }
        let maxPixel = maxPixel(source: size, target: target)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data).map { Decoded(image: $0, sourceSize: nil, maxPixel: 0) }
        }
        return Decoded(image: UIImage(cgImage: cgImage), sourceSize: size, maxPixel: maxPixel)
    }

    private func cacheKey(_ url: URL, target: Target?) -> String? {
        guard let size = sourceSizes[url] else { return nil }
        return Self.key(url, maxPixel: Self.maxPixel(source: size, target: target))
    }

    nonisolated private static func key(_ url: URL, maxPixel: Int) -> String { "\(url.absoluteString)@\(maxPixel)" }

    nonisolated private static func pixelSize(of source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let rotated = (properties[kCGImagePropertyOrientation] as? Int).map { (5...8).contains($0) } ?? false
        return rotated ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// The longest side to decode a `source`-sized image at so it covers (`fills`) or fits in the
    /// target, rounded up to `pixelStep`, and never larger than the image itself.
    nonisolated static func maxPixel(source: CGSize, target: Target?) -> Int {
        let full = Int(max(source.width, source.height).rounded(.up))
        guard let target, target.pixels.width > 0, target.pixels.height > 0 else { return full }
        let widthScale = target.pixels.width / source.width
        let heightScale = target.pixels.height / source.height
        let scale = target.fills ? max(widthScale, heightScale) : min(widthScale, heightScale)
        guard scale < 1 else { return full }
        let needed = Int((max(source.width, source.height) * scale).rounded(.up))
        let stepped = (needed + pixelStep - 1) / pixelStep * pixelStep
        return min(full, max(pixelStep, stepped))
    }

    /// Warms the disk cache for artwork about to scroll into view; it is decoded once its size is
    /// known.
    func prefetch(_ urls: [URL]) {
        for url in urls {
            Task { [session] in _ = try? await session.data(from: url) }
        }
    }
}

private extension UIImage {
    var estimatedCost: Int {
        guard let cg = cgImage else { return 1 }
        return cg.bytesPerRow * cg.height
    }
}

// MARK: - View

/// Drop-in for Coil's `AsyncImage`: placeholder while loading, cross-fade on arrival,
/// and a `failed` signal so heroes can fall back from a logo to a text title.
struct RemoteImage<Placeholder: View>: View {
    let url: String?
    /// Loaded instead when `url` fails, and only then.
    ///
    /// Stands in for upstream's Coil interceptor, which retries a failed request against the
    /// original poster held in the request's cache-key extras. The custom poster URL is what makes
    /// this necessary: those services answer for a subset of titles and 404 for the rest, so
    /// without a fallback a viewer who sets a pattern gets placeholder cards wherever the service
    /// has no artwork — worse than the posters they replaced.
    var fallbackURL: String? = nil
    var contentMode: ContentMode = .fill
    var transition: Bool = true
    var onFailure: (() -> Void)?
    @ViewBuilder var placeholder: () -> Placeholder

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var didFail = false
    @State private var loadedURL: URL?
    /// The request last shown: the URL, and the size it was decoded for.
    @State private var loadedRequest: Request?
    /// The size this view was laid out at; `nil` until the first layout.
    @State private var laidOutSize: CGSize?

    struct Request: Equatable {
        var url: URL
        var target: ImageLoader.Target?
    }

    /// Decoded at the pixels this view is drawn at. With `.fill` the drawn size overflows the
    /// frame, and that overflow is what the image is scaled to, so measuring it gives the same
    /// decode. A view with no size of its own yet (an empty placeholder) decodes the whole image
    /// once, then at its drawn size.
    private var request: Request? {
        guard let resolvedURL, let laidOutSize else { return nil }
        guard laidOutSize.width > 0, laidOutSize.height > 0 else { return Request(url: resolvedURL, target: nil) }
        let pixels = CGSize(width: laidOutSize.width * displayScale, height: laidOutSize.height * displayScale)
        return Request(url: resolvedURL, target: ImageLoader.Target(pixels: pixels, fills: contentMode == .fill))
    }

    private var resolvedURL: URL? {
        guard let url, let trimmed = url.nilIfBlank else { return nil }
        return URL(string: trimmed)
    }

    /// Never the same request twice: a pattern that resolved to the poster it was replacing would
    /// otherwise be fetched, fail, and be fetched again.
    private var resolvedFallbackURL: URL? {
        guard let fallbackURL, let trimmed = fallbackURL.nilIfBlank,
              trimmed != url, let candidate = URL(string: trimmed), candidate != resolvedURL
        else { return nil }
        return candidate
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(transition ? .opacity : .identity)
            } else {
                placeholder()
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { laidOutSize = $0 }
        .task(id: request) { await load() }
    }

    private func load() async {
        guard let resolvedURL else {
            image = nil
            loadedURL = nil
            loadedRequest = nil
            return
        }
        // Waiting for the first layout, which says what size to decode at.
        guard let request, loadedRequest != request else { return }
        // The same image at a new size stays on screen until the new decode replaces it.
        let sameImage = loadedURL == resolvedURL

        // Show a cache hit synchronously so scrolling rails do not flash their placeholder.
        if let hit = await ImageLoader.shared.cached(resolvedURL, target: request.target) {
            image = hit
            loadedURL = resolvedURL
            loadedRequest = request
            didFail = false
            return
        }

        if !sameImage { image = nil }
        didFail = false
        let loaded = await ImageLoader.shared.image(for: resolvedURL, target: request.target)
        guard !Task.isCancelled, request == self.request else { return }
        if let loaded {
            if sameImage { image = loaded } else { withAnimation(NuvioMotion.quickTween) { image = loaded } }
            loadedURL = resolvedURL
            loadedRequest = request
            return
        }

        if let fallback = resolvedFallbackURL,
           let recovered = await ImageLoader.shared.image(for: fallback, target: request.target) {
            guard !Task.isCancelled, request == self.request else { return }
            if sameImage { image = recovered } else { withAnimation(NuvioMotion.quickTween) { image = recovered } }
            // Keyed on the URL that was *asked* for, so the recovery is not repeated on every
            // redraw — and so a later change of `url` still re-runs.
            loadedURL = resolvedURL
            loadedRequest = request
            return
        }

        didFail = true
        onFailure?()
    }
}

extension RemoteImage where Placeholder == AnyView {
    /// Convenience initialiser using the standard poster placeholder surface.
    init(url: String?, fallbackURL: String? = nil, contentMode: ContentMode = .fill, background: Color) {
        self.init(
            url: url, fallbackURL: fallbackURL, contentMode: contentMode,
            transition: true, onFailure: nil
        ) {
            AnyView(background)
        }
    }
}

// MARK: - Placeholder surface

/// Port of `MonochromePosterPlaceholder` — a flat card surface with a muted glyph.
struct PosterPlaceholder: View {
    @Environment(\.nuvioColors) private var colors
    var iconFraction: CGFloat = NuvioTheme.media.posterFallbackIconFraction
    var systemImage: String = "film"

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                colors.posterFallback
                Image(systemName: systemImage)
                    .font(.system(size: min(proxy.size.width, proxy.size.height) * iconFraction))
                    .foregroundStyle(colors.textTertiary.opacity(0.55))
            }
        }
    }
}

// MARK: - Shimmer

/// Port of `PlaceholderShimmer` — used by the skeleton rails during first load.
struct ShimmerView: View {
    @Environment(\.nuvioColors) private var colors
    @State private var phase: CGFloat = -1

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            LinearGradient(
                stops: [
                    .init(color: colors.surfaceVariant.opacity(NuvioTheme.effects.shimmerLowAlpha), location: 0),
                    .init(color: colors.surfaceVariant.opacity(NuvioTheme.effects.shimmerHighAlpha), location: 0.5),
                    .init(color: colors.surfaceVariant.opacity(NuvioTheme.effects.shimmerLowAlpha), location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .background(colors.backgroundCard)
            .offset(x: phase * width)
            .onAppear {
                withAnimation(.linear(duration: NuvioMotion.durations.shimmer).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
        }
        .clipped()
    }
}
