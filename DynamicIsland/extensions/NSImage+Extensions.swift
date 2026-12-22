/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import SwiftUI
import AppKit
import Cocoa
import Foundation
import CoreGraphics
import ImageIO

extension NSImage {

    /// A copy whose declared point size fits inside a `side`x`side` square, aspect preserved.
    ///
    /// Needed wherever an icon sits in a menu-style `Picker`: rendering the selected row into
    /// the `NSPopUpButton` title drops SwiftUI's `.frame(width:height:)` but keeps
    /// `.resizable()`, so a resizable icon stretches to the button's full width (the AirDrop
    /// icon rendered as a flat wide smear). An image carrying its own size needs neither
    /// modifier and draws identically in the menu and in the button.
    func fitted(toSide side: CGFloat) -> NSImage {
        guard size.width > 0, size.height > 0, let copy = copy() as? NSImage else { return self }
        let scale = min(side / size.width, side / size.height)
        copy.size = NSSize(width: size.width * scale, height: size.height * scale)
        return copy
    }

    /// 把编码的图片数据直接解成不超过 `maxPixelSize` 像素的缩略图。
    ///
    /// `NSImage(data:)` 会按原始分辨率解码整张图；一张 4K 截图光位图就是几十 MB，
    /// 卡片里却只显示 28pt。这里让 ImageIO 在下采样阶段就丢掉用不上的像素，
    /// 解码后的内存和耗时都跟缩略图尺寸成正比，而不是跟原图尺寸成正比。
    static func downsampled(data: Data, maxPixelSize: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

extension Color {
    func ensureMinimumBrightness(factor: CGFloat) -> Color {
        guard factor >= 0 && factor <= 1 else {
            return self // Return original color if factor is out of bounds
        }
        
        let nsColor = NSColor(self)
        
        // Convert to RGB color space
        guard let rgbColor = nsColor.usingColorSpace(.sRGB) else {
            return self // Return original color if conversion fails
        }
        
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        
        rgbColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        
        // Calculate perceived brightness using the formula: (0.299*R + 0.587*G + 0.114*B)
        let perceivedBrightness = (0.2126 * red + 0.7152 * green + 0.0722 * blue)
        
        let scale = factor / perceivedBrightness
        red = min(red * scale, 1.0)
        green = min(green * scale, 1.0)
        blue = min(blue * scale, 1.0)
        
        
        return Color(red: Double(red), green: Double(green), blue: Double(blue), opacity: Double(alpha))
    }
}
