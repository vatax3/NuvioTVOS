import XCTest
import UIKit
@testable import Nuvio

/// Backlog release 1.0.76: images decoded at the size they are drawn, port of upstream's
/// "decode posters at card size" (1.2.0-beta.5, 0845ea3b7), where a portrait poster on a card was
/// decoded at several times its displayed size.
final class BacklogImageDownsamplingTests: XCTestCase {
    private func target(_ width: CGFloat, _ height: CGFloat, fills: Bool = true) -> ImageLoader.Target {
        ImageLoader.Target(pixels: CGSize(width: width, height: height), fills: fills)
    }

    func testAPosterIsDecodedAtItsCardsPixelsNotItsOwn() {
        // A 1000×1500 poster on a 200×300 pt card on a 2× screen needs 400×600 pixels.
        XCTAssertEqual(ImageLoader.maxPixel(source: CGSize(width: 1000, height: 1500), target: target(400, 600)), 608)
    }

    func testFillCoversTheFrameAndFitStaysInsideIt() {
        let wide = CGSize(width: 1000, height: 500)
        XCTAssertEqual(ImageLoader.maxPixel(source: wide, target: target(400, 400, fills: true)), 800)
        XCTAssertEqual(ImageLoader.maxPixel(source: wide, target: target(400, 400, fills: false)), 416)
    }

    func testAnImageIsNeverDecodedLargerThanItIs() {
        let small = CGSize(width: 300, height: 450)
        XCTAssertEqual(ImageLoader.maxPixel(source: small, target: target(1920, 1080)), 450)
        XCTAssertEqual(ImageLoader.maxPixel(source: small, target: nil), 450)
    }

    func testSizesAreRoundedUpSoAOnePointMoveDoesNotDecodeAgain() {
        let poster = CGSize(width: 1000, height: 1500)
        XCTAssertEqual(ImageLoader.maxPixel(source: poster, target: target(400, 600)),
                       ImageLoader.maxPixel(source: poster, target: target(402, 603)))
    }

    func testTheDecodedImageHasTheRequestedPixels() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let poster = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 1500), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1000, height: 1500))
        }
        let data = try XCTUnwrap(poster.pngData())

        let decoded = try XCTUnwrap(ImageLoader.decode(data, target: target(400, 600)))
        let cgImage = try XCTUnwrap(decoded.image.cgImage)
        XCTAssertEqual(cgImage.height, 608)
        XCTAssertEqual(cgImage.width, 405)
        XCTAssertEqual(decoded.sourceSize, CGSize(width: 1000, height: 1500))

        let full = try XCTUnwrap(ImageLoader.decode(data, target: nil)?.image.cgImage)
        XCTAssertEqual(full.height, 1500)
    }
}
