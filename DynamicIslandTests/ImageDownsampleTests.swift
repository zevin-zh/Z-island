import XCTest
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import Z_island

/// 剪贴板卡片缩略图解码的行为测试。
///
/// 只测纯函数 `NSImage.downsampled(data:maxPixelSize:)`：卡片只显示 28pt，
/// 以前按原分辨率解码一张 4K 截图就是几十 MB 位图。
final class ImageDownsampleTests: XCTestCase {

    private func makePNGData(width: Int, height: Int) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = context.makeImage()!

        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(
            output, UTType.png.identifier as CFString, 1, nil
        )!
        CGImageDestinationAddImage(destination, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func pixelSize(of image: NSImage) -> (width: Int, height: Int) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return (0, 0)
        }
        return (cgImage.width, cgImage.height)
    }

    func testDownsampleCapsMaxPixelSize() {
        let data = makePNGData(width: 2000, height: 1500)
        let image = NSImage.downsampled(data: data, maxPixelSize: 112)

        XCTAssertNotNil(image)
        let size = pixelSize(of: image!)
        XCTAssertLessThanOrEqual(max(size.width, size.height), 112)
        XCTAssertGreaterThan(max(size.width, size.height), 0)
    }

    func testDownsamplePreservesAspectRatio() {
        let data = makePNGData(width: 1000, height: 500)
        let image = NSImage.downsampled(data: data, maxPixelSize: 100)

        XCTAssertNotNil(image)
        let size = pixelSize(of: image!)
        XCTAssertEqual(max(size.width, size.height), 100)
        // 宽 2:1，缩完也该是 2:1
        XCTAssertEqual(Double(size.width) / Double(size.height), 2.0, accuracy: 0.05)
    }

    func testDownsampleRejectsGarbage() {
        let data = Data("not an image".utf8)
        XCTAssertNil(NSImage.downsampled(data: data, maxPixelSize: 112))
    }

    func testDownsampleDoesNotUpscaleSmallImage() {
        let data = makePNGData(width: 40, height: 40)
        let image = NSImage.downsampled(data: data, maxPixelSize: 112)

        XCTAssertNotNil(image)
        XCTAssertEqual(pixelSize(of: image!).width, 40)
    }
}
