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

import AVFoundation
import Combine
import Defaults
import Foundation
import KeyboardShortcuts
import SwiftUI
import SwiftUIIntrospect
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

extension ContentView {
    /// 悬停微扩 / 撤回共用的弹簧曲线。
    var previewContainerSpring: Animation {
        .spring(response: 0.27, dampingFraction: 0.88)
    }

    /// 完全展开弹簧：与 ContentView 的展开动画一致，预览 -> 展开交接只用这一条曲线。
    var openContainerSpring: Animation {
        if useModernCloseAnimation {
            return .spring(response: 0.46, dampingFraction: 0.84, blendDuration: 0.2)
        }
        return .spring(response: 0.42, dampingFraction: 1.0, blendDuration: 0)
    }

    func openNotch() {
        // 取消待触发的悬停任务，但绝不在 withAnimation(nil) 里单独把预览尺寸抹成 nil。
        // vm.open() 会把 hoverPreviewSize = nil 与 notchState = .open 放在同一个事务里，
        // 外层容器尺寸因此从当前预览尺寸直接弹簧插值到展开尺寸，不会先塌回收起态再弹开。
        hoverTask?.cancel()
        hoverPreviewPolicy.cancel()
        // 展开后就要能点、能滚动，把关闭态的忽略鼠标状态退掉。
        vm.window?.ignoresMouseEvents = false
        withAnimation(Motion.respected(openContainerSpring)) {
            vm.open()
        }
    }

    func cancelHoverPreviewAndPendingOpen(animated: Bool = true) {
        hoverTask?.cancel()
        hoverPreviewPolicy.cancel()
        guard vm.hoverPreviewSize != nil else { return }
        if animated {
            withAnimation(Motion.respected(previewContainerSpring)) {
                vm.hoverPreviewSize = nil
            }
        } else {
            withAnimation(nil) {
                vm.hoverPreviewSize = nil
            }
        }
    }

    var canOpenFromHoverNow: Bool {
        vm.notchState == .closed
            && isHovering
            && Defaults[.openNotchOnHover]
            && !lockScreenManager.isLocked
            && !isSneakPeekVisibleOnCurrentScreen
            && !coordinator.isHoverOpenSuppressed
            && !NotchBridge.shared.isFileDragActive
    }

    /// Tight closed hit area unioned with the preview pill while it is visible,
    /// so a pointer resting on the stretched area does not cancel its own hover.
    func isMouseOverActiveClosedHoverArea(_ location: NSPoint = NSEvent.mouseLocation) -> Bool {
        if isMouseOverClosedNotchHitArea(location) { return true }
        guard let previewSize = vm.hoverPreviewSize,
              let screen = NSScreen.screens.first(where: { $0.localizedName == currentScreenName }) else {
            return false
        }
        let profile = DisplayGeometryProfile(screen: screen)
        let mode = ExternalDisplayLayout.renderingMode(
            hasPhysicalNotch: profile.hasPhysicalNotch,
            externalStyle: externalDisplayStyle
        )
        let closedRect = ExternalDisplayLayout.closedHitArea(
            profile: profile,
            closedNotchSize: vm.closedNotchSize,
            closedHeight: vm.effectiveClosedNotchHeight,
            mode: mode,
            clearanceOffset: menuBarClearanceOffset
        )
        let rect = HoverPreviewContainerGeometry.previewHitRect(
            closedRect: closedRect,
            previewSize: previewSize
        )
        return frameContainsPointIncludingTopEdge(rect, location)
    }

    func hiddenHoverActivationContainsMouse(_ location: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.localizedName == currentScreenName }) else {
            return false
        }

        // Follows the rendered content: when a live activity has stepped aside
        // from the menus, activating at the old centre would arm the notch where
        // nothing is drawn and refuse the pointer where it is.
        let activationRect = ExternalDisplayLayout.hiddenHoverActivationRect(
            profile: DisplayGeometryProfile(screen: screen),
            closedNotchSize: vm.closedNotchSize,
            zeroHeightHoverPadding: zeroHeightHoverPadding,
            clearanceOffset: menuBarClearanceOffset
        )

        return activationRect.contains(location)
    }

    // MARK: - Hover Management
    
    /// Handle hover state changes with debouncing
    func handleHover(_ hovering: Bool) {
        evaluateHoverHaptic(isFileDragActive: NotchBridge.shared.isFileDragActive)

        // 展开态里 SwiftUI 会在指针还停在面板上时误报 hover 离开（例如在
        // 剪贴板搜索框打字，每次改词都会重建清除按钮和结果网格）。只有指针
        // 真的离开展开面板所在窗口，才算一次真的悬停退出。
        if !hovering,
           NotchHoverExitPolicy.shouldIgnoreHoverExit(
               notchState: vm.notchState,
               pointerInsideNotchWindow: isPointInsideNotchWindow()
           ) {
            hoverExitRecheckTask?.cancel()
            hoverTask?.cancel()
            return
        }
        // Ignore false hover-exit when the cursor is parked on the screen's top pixel.
        if !hovering, shouldRetainHoverAtScreenTopEdge() {
            return
        }

        if !hovering, isMouseOverActiveClosedHoverArea() {
            // 指针其实还停在刘海上，只是内容形状在动画 —— 保留待触发的悬停任务。
            scheduleHoverExitRecheck()
            return
        }

        hoverExitRecheckTask?.cancel()
        hoverTask?.cancel()

        if hovering {
            startHoverClickMonitor()
        } else {
            stopHoverClickMonitor()
        }

        if hovering {
            withAnimation(Motion.respected(.bouncy.speed(1.2))) {
                isHovering = true
            }
            syncClosedWindowHitTesting()
            guard vm.notchState == .closed,
                !isSneakPeekVisibleOnCurrentScreen,
                !coordinator.isHoverOpenSuppressed,
                !lockScreenManager.isLocked,
                !NotchBridge.shared.isFileDragActive,
                Defaults[.openNotchOnHover] else { return }

            let schedule = hoverPreviewPolicy.beginHover(
                at: ProcessInfo.processInfo.systemUptime,
                closedSize: vm.closedNotchSize,
                maximumWidth: max(0, dynamicNotchSize.width - 32),
                previewEnabled: Defaults[.enableHoverPreviewExpansion],
                minimumHoverDuration: Defaults[.minimumHoverDuration],
                reducedMotion: Motion.isReduced
            )
            if let previewSize = schedule.previewSize {
                withAnimation(Motion.respected(previewContainerSpring)) {
                    vm.hoverPreviewSize = previewSize
                }
            }

            // 悬停触感已在进入瞬间响过一次，0.5s 后完全展开不再重复震。
            let token = schedule.token
            let delay = schedule.delay
            hoverTask = Task {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    let pointerInside = self.isMouseOverActiveClosedHoverArea()
                        || (self.shouldHideUntilHover && self.hiddenHoverActivationContainsMouse())
                    guard self.hoverPreviewPolicy.shouldOpen(
                        at: ProcessInfo.processInfo.systemUptime,
                        token: token,
                        pointerInsideHoverArea: pointerInside,
                        canOpen: self.canOpenFromHoverNow
                    ) else { return }

                    self.openNotch()
                }
            }
        } else {
            cancelHoverPreviewAndPendingOpen(animated: true)
            hoverTask = Task {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    if self.shouldRetainHoverAtScreenTopEdge() {
                        return
                    }
                    self.finishHoverExit()
                }
            }
        }
    }

    /// Uses the tight closed hit area so haptics only fire on the visible island.
    func isPointerInsideClosedIslandHoverRegion(_ location: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.localizedName == currentScreenName }) else {
            return false
        }
        let profile = DisplayGeometryProfile(screen: screen)
        let mode = ExternalDisplayLayout.renderingMode(
            hasPhysicalNotch: profile.hasPhysicalNotch,
            externalStyle: externalDisplayStyle
        )
        let rect = ExternalDisplayLayout.closedHitArea(
            profile: profile,
            closedNotchSize: vm.closedNotchSize,
            closedHeight: vm.effectiveClosedNotchHeight,
            mode: mode,
            clearanceOffset: menuBarClearanceOffset
        )
        return location.x >= rect.minX && location.x <= rect.maxX
            && location.y >= rect.minY && location.y <= rect.maxY
    }

    func evaluateHoverHaptic(isFileDragActive: Bool) {
        let shouldTrigger = hoverHapticPolicy.evaluate(
            pointerInsideRegion: isPointerInsideClosedIslandHoverRegion(),
            isIslandClosed: vm.notchState == .closed,
            isFileDragActive: isFileDragActive,
            isScreenLocked: lockScreenManager.isLocked,
            isEnabled: Defaults[.enableHaptics]
        )
        if shouldTrigger {
            HapticFeedbackService.shared.perform()
        }
    }

    /// 拖动文件靠近刘海时强制打开暂存架。
    /// 不依赖 `draggingEntered` 的先后顺序 —— 从面板边缘进入时 SwiftUI 会先接管，
    /// 那时页面已经被它按"上次的页面"打开了。
    /// 返回 true 表示当前处于文件拖拽会话，调用方应跳过常规悬停处理。
    func handleFileDragIfNeeded() -> Bool {
        // 没按着鼠标键就不可能是拖拽。先挡掉：指针事件现在按鼠标移动频率触发，
        // 每次移动都去开 `.drag` 粘贴板读类型太浪费了。
        guard NSEvent.pressedMouseButtons != 0 else {
            if NotchBridge.shared.isFileDragActive {
                NotchBridge.shared.isFileDragActive = false
            }
            return false
        }

        let dragBoard = NSPasteboard(name: .drag)
        // 拖拽结束后 .drag 粘贴板可能还留着类型，所以按着键也要再确认一次类型。
        let isFileDrag = (dragBoard.types ?? []).contains(.fileURL)

        guard isFileDrag else {
            if NotchBridge.shared.isFileDragActive {
                NotchBridge.shared.isFileDragActive = false
            }
            return false
        }

        guard isPointerNearNotchRegion() else { return true }

        NotchBridge.shared.isFileDragActive = true

        // 只在"岛还收着"时强制切暂存架 —— 岛已经展开时用户是在操作标签，
        // 这时切换会导致点其他标签先闪一下暂存架。
        guard vm.notchState == .closed else { return true }

        vm.open()
        if coordinator.currentView != .shelf {
            coordinator.currentView = .shelf
        }
        return true
    }

    /// 指针是否落在"看得见的岛"上：用收起态的刘海尺寸算，不用窗口边框
    /// （窗口带透明边距和阴影，比实际可见区域大一圈）。
    func isPointerNearNotchRegion() -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.localizedName == currentScreenName })
            ?? NSScreen.main
            ?? NSScreen.screens.first else {
            return false
        }
        let profile = DisplayGeometryProfile(screen: screen)
        let mode = ExternalDisplayLayout.renderingMode(
            hasPhysicalNotch: profile.hasPhysicalNotch,
            externalStyle: externalDisplayStyle
        )
        let rect = ExternalDisplayLayout.dragOpenRegion(
            profile: profile,
            closedNotchSize: vm.closedNotchSize,
            mode: mode,
            clearanceOffset: menuBarClearanceOffset
        )
        return rect.contains(NSEvent.mouseLocation)
    }

    func shouldRetainHoverAtScreenTopEdge(_ location: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.localizedName == currentScreenName }) else {
            return false
        }
        guard isHovering || vm.notchState == .open else { return false }
        guard location.y >= screen.frame.maxY - 1.5 else { return false }

        if vm.notchState == .open {
            return isPointInsideNotchWindow(location)
        }
        return isMouseOverClosedNotchHitArea(location)
    }

    func isMouseOverClosedNotchHitArea(_ location: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.localizedName == currentScreenName }) else {
            return false
        }

        let profile = DisplayGeometryProfile(screen: screen)
        let mode = ExternalDisplayLayout.renderingMode(
            hasPhysicalNotch: profile.hasPhysicalNotch,
            externalStyle: externalDisplayStyle
        )
        // Same shift and vertical placement as the content, so the hit area stays on it.
        let rect = ExternalDisplayLayout.closedHitArea(
            profile: profile,
            closedNotchSize: vm.closedNotchSize,
            closedHeight: vm.effectiveClosedNotchHeight,
            mode: mode,
            clearanceOffset: menuBarClearanceOffset
        )

        return location.x >= rect.minX && location.x <= rect.maxX
            && location.y >= rect.minY && location.y <= rect.maxY
    }

    func isPointInsideNotchWindow(_ point: CGPoint = NSEvent.mouseLocation) -> Bool {
        if let appDelegate = AppDelegate.shared {
            if Defaults[.showOnAllDisplays] {
                return appDelegate.windows.values.contains(where: { frameContainsPointIncludingTopEdge($0.frame, point) })
            }
            if let window = appDelegate.window {
                return frameContainsPointIncludingTopEdge(window.frame, point)
            }
        }

        return NSApp.windows.contains(where: { frameContainsPointIncludingTopEdge($0.frame, point) })
    }

    /// `CGRect.contains` is half-open on max edges; the top pixel needs inclusive maxY.
    func frameContainsPointIncludingTopEdge(_ frame: CGRect, _ point: CGPoint) -> Bool {
        point.x >= frame.minX && point.x <= frame.maxX
            && point.y >= frame.minY && point.y <= frame.maxY
    }
}
