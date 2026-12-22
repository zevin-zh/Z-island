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

import Foundation
import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

actor ThumbnailService {
    static let shared = ThumbnailService()

    /// 有上限的缩略图缓存。
    ///
    /// 以前是个 `[String: NSImage]`，只有手动 clear 才删，跑一整天就是一份没有
    /// 上界的位图仓库。每个缓存项按解码后的像素字节数计费，`NSCache` 在系统
    /// 内存吃紧时也会先丢掉它，比自己数条目靠谱。
    private let cache = NSCache<NSString, NSImage>()
    /// 记着最近写入的键，按写入顺序排；`NSCache` 淘汰时不回调，所以这里自己
    /// 按 2× 条目上限裁剪并同步移除对象，免得键集合比位图缓存活得更久。
    private var recentKeys: [String] = []
    private var recentKeySet: Set<String> = []
    private var pendingRequests: [String: Task<NSImage?, Never>] = [:]
    private let thumbnailGenerator = QLThumbnailGenerator.shared

    private static let cacheCountLimit = 120
    private static let keyTrackingLimit = 240
    private static let cacheTotalCostLimit = 24 * 1024 * 1024 // ~24 MB of bitmaps

    private init() {
        cache.countLimit = Self.cacheCountLimit
        cache.totalCostLimit = Self.cacheTotalCostLimit
    }
    
    func thumbnail(for url: URL, size: CGSize) async -> NSImage? {
        let cacheKey = "\(url.path)_\(size.width)x\(size.height)"
        
        if let cached = cache.object(forKey: cacheKey as NSString) {
            return cached
        }
        
        if let pending = pendingRequests[cacheKey] {
            return await pending.value
        }
        
        let task = Task<NSImage?, Never> {
            let (thumbnail, cost) = await generateQuickLookThumbnail(for: url, size: size)
            if let thumbnail = thumbnail {
                cache.setObject(thumbnail, forKey: cacheKey as NSString, cost: cost)
                recordKey(cacheKey)
            }
            pendingRequests[cacheKey] = nil
            return thumbnail
        }
        
        pendingRequests[cacheKey] = task
        return await task.value
    }
    
    func clearCache() {
        cache.removeAllObjects()
        recentKeys.removeAll()
        recentKeySet.removeAll()
    }
    
    func clearCache(for url: URL) {
        let prefix = url.path
        let staleKeys = recentKeys.filter { $0.hasPrefix(prefix) }
        for key in staleKeys {
            cache.removeObject(forKey: key as NSString)
        }
        recentKeys.removeAll { $0.hasPrefix(prefix) }
        recentKeySet.subtract(staleKeys)
    }

    /// 记录一个缓存键；超出条目上限时按写入顺序抬走最旧的。
    private func recordKey(_ key: String) {
        if recentKeySet.insert(key).inserted {
            recentKeys.append(key)
        }
        if recentKeys.count > Self.keyTrackingLimit {
            let overflow = recentKeys.count - Self.keyTrackingLimit
            for stale in recentKeys.prefix(overflow) {
                cache.removeObject(forKey: stale as NSString)
                recentKeySet.remove(stale)
            }
            recentKeys.removeFirst(overflow)
        }
    }
    
    // MARK: - Private Methods
    
    /// Returns the thumbnail and what it costs to keep decoded (4 bytes per pixel).
    private func generateQuickLookThumbnail(for url: URL, size: CGSize) async -> (NSImage?, Int) {
        let scale = await MainActor.run { NSScreen.main?.backingScaleFactor ?? 2.0 }
        
        let thumbnail: NSImage? = await url.accessSecurityScopedResource { scopedURL in
            let request = QLThumbnailGenerator.Request(
                fileAt: scopedURL,
                size: size,
                scale: scale,
                representationTypes: .all
            )
            request.iconMode = true

            return await withCheckedContinuation { (continuation: CheckedContinuation<NSImage?, Never>) in
                thumbnailGenerator.generateBestRepresentation(for: request) { representation, _ in
                    if let rep = representation {
                        continuation.resume(returning: rep.nsImage)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }

        let pixelCount = (size.width * scale) * (size.height * scale)
        let cost = Int(max(0, pixelCount)) * 4
        return (thumbnail, cost)
    }
}

// MARK: - Extensions

extension QLThumbnailRepresentation {
    var nsImage: NSImage {
        return NSImage(cgImage: self.cgImage, size: self.cgImage.size)
    }
}

extension CGImage {
    var size: NSSize {
        return NSSize(width: self.width, height: self.height)
    }
}
