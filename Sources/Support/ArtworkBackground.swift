import CoreGraphics
import SwiftUI
import UIKit

/// Dominant colour extraction and tone clamping for `BackgroundMode` (`home_background_mode` /
/// `detail_background_mode`, upstream 1.2.0-beta.11 `ArtworkPaletteRenderer.kt`).
///
/// The dominant blend uses upstream's exact linear-sRGB mix (`DOMINANT_BLEND = 0.42`) and
/// luminance ceiling (`MAX_DOMINANT_LUMINANCE = 0.06`), so a bright poster never washes out
/// white text on Home or Details.
enum ArtworkDominantColor {
    static let dominantBlend: Double = 0.42
    static let maxDominantLuminance: Double = 0.06

    struct RGB: Equatable, Hashable, Sendable {
        var red: Double
        var green: Double
        var blue: Double

        var color: Color { Color(red: red, green: green, blue: blue) }
    }

    static func rgb(from color: Color) -> RGB {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return RGB(
            red: min(1, max(0, Double(r))),
            green: min(1, max(0, Double(g))),
            blue: min(1, max(0, Double(b)))
        )
    }

    /// Port of `ArtworkPaletteRenderer.blendDominant`: blends in sRGB, converts to linear light,
    /// and scales down if the BT.709 luminance exceeds `maxDominantLuminance`.
    static func blendDominant(_ dominant: RGB, over background: RGB) -> RGB {
        let r = toLinear(lerp(background.red, dominant.red, dominantBlend))
        let g = toLinear(lerp(background.green, dominant.green, dominantBlend))
        let b = toLinear(lerp(background.blue, dominant.blue, dominantBlend))
        let lum = luminance(red: r, green: g, blue: b)
        let gain = lum > 0 ? min(1.0, maxDominantLuminance / lum) : 1.0
        return RGB(
            red: toSrgb(r * gain),
            green: toSrgb(g * gain),
            blue: toSrgb(b * gain)
        )
    }

    /// Extracts a dominant colour from `cgImage` by downsampling to a compact 32×18 grid and
    /// picking the strongest quantized hue bucket (weighted toward saturated pixels so dark
    /// letterbox edges and neutral shadows do not dominate).
    static func extract(from cgImage: CGImage) -> RGB? {
        let width = 32
        let height = 18
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        // 8×8×8 RGB buckets (512 bins).
        let bucketCount = 512
        var weightSum = [Double](repeating: 0, count: bucketCount)
        var redSum = [Double](repeating: 0, count: bucketCount)
        var greenSum = [Double](repeating: 0, count: bucketCount)
        var blueSum = [Double](repeating: 0, count: bucketCount)

        var totalR = 0.0
        var totalG = 0.0
        var totalB = 0.0
        var totalPixels = 0.0

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = pixels[i + 3]
            guard a >= 128 else { continue }
            let r = Double(pixels[i]) / 255.0
            let g = Double(pixels[i + 1]) / 255.0
            let b = Double(pixels[i + 2]) / 255.0

            totalR += r
            totalG += g
            totalB += b
            totalPixels += 1

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0
            // Down-weight near-black and near-white pixels so vibrant artwork tones win.
            var weight = 0.25 + sat * 2.0
            if maxC < 0.07 || minC > 0.92 { weight *= 0.15 }

            let bin = ((Int(pixels[i]) >> 5) << 6) | ((Int(pixels[i + 1]) >> 5) << 3) | (Int(pixels[i + 2]) >> 5)
            weightSum[bin] += weight
            redSum[bin] += r * weight
            greenSum[bin] += g * weight
            blueSum[bin] += b * weight
        }

        guard totalPixels > 0 else { return nil }

        var bestBin = -1
        var bestWeight = 0.0
        for bin in 0..<bucketCount where weightSum[bin] > bestWeight {
            bestWeight = weightSum[bin]
            bestBin = bin
        }

        if bestBin >= 0, bestWeight > 0 {
            return RGB(
                red: redSum[bestBin] / bestWeight,
                green: greenSum[bestBin] / bestWeight,
                blue: blueSum[bestBin] / bestWeight
            )
        }
        return RGB(
            red: totalR / totalPixels,
            green: totalG / totalPixels,
            blue: totalB / totalPixels
        )
    }

    // MARK: Colour space math

    static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    static func toLinear(_ srgb: Double) -> Double {
        let clamped = min(1, max(0, srgb))
        return clamped <= 0.04045 ? clamped / 12.92 : pow((clamped + 0.055) / 1.055, 2.4)
    }

    static func toSrgb(_ linear: Double) -> Double {
        let clamped = min(1, max(0, linear))
        return clamped <= 0.0031308 ? clamped * 12.92 : 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
    }

    static func luminance(red: Double, green: Double, blue: Double) -> Double {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }
}

/// Caches dominant colours per artwork URL so revisiting a card or screen paints the tint on
/// the first frame without waiting for decoding.
final class ArtworkColorCache: @unchecked Sendable {
    static let shared = ArtworkColorCache()

    private final class Box: NSObject {
        let rgb: ArtworkDominantColor.RGB
        init(_ rgb: ArtworkDominantColor.RGB) { self.rgb = rgb }
    }

    private let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 128
        return c
    }()

    func cached(for urlString: String) -> ArtworkDominantColor.RGB? {
        cache.object(forKey: urlString as NSString)?.rgb
    }

    func dominantColor(for urlString: String) async -> ArtworkDominantColor.RGB? {
        if let hit = cached(for: urlString) { return hit }
        guard let url = URL(string: urlString) else { return nil }
        let target = ImageLoader.Target(pixels: CGSize(width: 160, height: 90), fills: true)
        guard let image = await ImageLoader.shared.image(for: url, target: target),
              let cgImage = image.cgImage else { return nil }
        let extracted = await Task.detached(priority: .utility) {
            ArtworkDominantColor.extract(from: cgImage)
        }.value
        if let extracted {
            cache.setObject(Box(extracted), forKey: urlString as NSString)
        }
        return extracted
    }
}

/// Shared backdrop layer supporting `BackgroundMode` (`NORMAL`, `CINEMATIC`, `DOMINANT_COLOR`)
/// for Modern Home and Details, bleeding under the sidebar and overscan margin.
struct ArtworkBackdropView: View {
    let url: String?
    let mode: BackgroundMode
    let fullScreen: Bool
    let size: CGSize
    let bleed: CGFloat
    let background: Color
    var animationKey: String? = nil

    @State private var dominantRGB: ArtworkDominantColor.RGB?

    private var activeBackground: Color {
        guard mode == .dominantColor, let rgb = dominantRGB else { return background }
        return ArtworkDominantColor.blendDominant(rgb, over: ArtworkDominantColor.rgb(from: background)).color
    }

    var body: some View {
        let width = size.width + max(0, bleed)
        let artworkHeight = fullScreen ? size.height : size.height * 0.82

        ZStack(alignment: .topLeading) {
            // Base fill: standard background, blended dominant tint, or soft blurred cinematic wash.
            if mode == .cinematic {
                cinematicBase(width: width, height: size.height)
            } else {
                activeBackground
                    .frame(width: width, height: size.height)
            }

            // Crisp hero artwork blended into the page background.
            if mode == .cinematic {
                cinematicHeroArtwork(width: width, height: artworkHeight)
            } else {
                RemoteImage(url: url, contentMode: .fill) {
                    activeBackground
                }
                .frame(width: width, height: artworkHeight, alignment: .top)
                .clipped()

                ModernHeroGradient(background: activeBackground, fullScreen: fullScreen)
                    .frame(width: width, height: artworkHeight)
            }
        }
        .frame(width: width, height: size.height, alignment: .top)
        .animation(NuvioMotion.slowTween, value: animationKey ?? url)
        .animation(NuvioMotion.slowTween, value: dominantRGB)
        .bleedingLeading(by: bleed)
        .task(id: "\(mode.rawValue)|\(url ?? "")") {
            guard mode == .dominantColor, let url = url?.nilIfBlank else {
                dominantRGB = nil
                return
            }
            if let hit = ArtworkColorCache.shared.cached(for: url) {
                dominantRGB = hit
                return
            }
            let extracted = await ArtworkColorCache.shared.dominantColor(for: url)
            guard !Task.isCancelled else { return }
            dominantRGB = extracted
        }
    }

    @ViewBuilder
    private func cinematicBase(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            background
            RemoteImage(url: url, contentMode: .fill) {
                Color.clear
            }
            .frame(width: width, height: height)
            .scaleEffect(1.12)
            .saturation(1.35)
            .blur(radius: dp(54))
            .clipped()
            .overlay(background.opacity(0.66))
        }
        .frame(width: width, height: height)
        .clipped()
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func cinematicHeroArtwork(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            RemoteImage(url: url, contentMode: .fill) {
                Color.clear
            }
            .frame(width: width, height: height, alignment: .top)
            .clipped()
            .mask {
                ZStack {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .white.opacity(0.32), location: fullScreen ? 0.30 : 0.22),
                            .init(color: .white, location: fullScreen ? 0.68 : 0.50)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0),
                            .init(color: .white, location: fullScreen ? 0.60 : 0.68),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }

            // Soft readability scrim over the text and rail bands while letting the blurred glow
            // read across the page.
            ModernHeroGradient(background: background.opacity(0.55), fullScreen: fullScreen)
                .frame(width: width, height: height)
        }
        .allowsHitTesting(false)
    }
}
