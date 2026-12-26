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
    /// Cancels every long-lived task / event monitor this view owns. Called from
    /// `.onDisappear` and from `vm.onViewTeardown` on window close. Idempotent.
    func performViewTeardown() {
        menuBarLayout.stopTracking()
        cancelHoverPreviewAndPendingOpen(animated: false)
        // 这两个之前没拆：窗口关掉以后轮询和指针监听会一直活着。
        hoverPollerTask?.cancel()
        hoverPollerTask = nil
        stopPointerMonitor()
        stopHoverClickMonitor()
        stopHiddenEdgeHoverPolling()
    }

    func startHiddenEdgeHoverPolling() {
        guard hiddenEdgeHoverPollingTask == nil else { return }

        hiddenEdgeHoverPollingTask = Task { @MainActor in
            while !Task.isCancelled {
                if self.shouldUseHiddenEdgeHoverPolling {
                    let hovering = self.hiddenHoverActivationContainsMouse()
                    if hovering != self.isHovering {
                        self.handleHover(hovering)
                    }
                } else if self.isHovering && self.interactionsEnabled {
                    let stillInside = self.vm.notchState == .open
                        ? self.isPointInsideNotchWindow()
                        : self.isMouseOverActiveClosedHoverArea()
                    if !stillInside {
                        self.hoverTask?.cancel()
                        self.stopHoverClickMonitor()
                        self.finishHoverExit()
                    }
                }

                try? await Task.sleep(for: .milliseconds(self.hiddenEdgeHoverPollingIntervalMs()))
            }

            self.hiddenEdgeHoverPollingTask = nil
        }
    }

    func hiddenEdgeHoverPollingIntervalMs() -> Int {
        if shouldUseHiddenEdgeHoverPolling {
            return 50
        }
        if isHovering && interactionsEnabled {
            return 100
        }
        return 1_000
    }

    func stopHiddenEdgeHoverPolling() {
        hiddenEdgeHoverPollingTask?.cancel()
        hiddenEdgeHoverPollingTask = nil
    }

    func startHoverClickMonitor() {
        guard Defaults[.openNotchOnHover] else { return }
        guard hoverClickMonitor == nil else { return }

        let handleClick: @Sendable () -> Void = { [weak vm, weak lockScreenManager] in
            Task { @MainActor in
                guard let vm, let lockScreenManager else { return }
                guard !lockScreenManager.isLocked else { return }
                guard vm.notchState == .closed else { return }
                guard !self.coordinator.isHoverOpenSuppressed else { return }
                guard self.isHovering else { return }
                if Defaults[.enableHaptics] {
                    self.triggerHapticIfAllowed()
                }
                self.openNotch()
            }
        }

        // Global monitor catches clicks outside the app window (e.g. when
        // the cursor is at the very top screen edge and the click goes to
        // the system rather than our panel).
        hoverClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { _ in
            handleClick()
        }

        // Local monitor catches clicks that DO hit our window — at the
        // screen edge SwiftUI's .onTapGesture may not fire reliably, but
        // the NSEvent local monitor will.
        hoverClickLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { event in
            handleClick()
            return event
        }
    }

    func stopHoverClickMonitor() {
        if let hoverClickMonitor {
            NSEvent.removeMonitor(hoverClickMonitor)
            self.hoverClickMonitor = nil
        }
        if let hoverClickLocalMonitor {
            NSEvent.removeMonitor(hoverClickLocalMonitor)
            self.hoverClickLocalMonitor = nil
        }
    }

    /// 悬停检测的主驱动。
    ///
    /// 收起态的悬停以前靠一个 100ms 的 while 循环轮询鼠标坐标（见 git 历史），
    /// 等于每秒唤醒 10 次、每次还读一遍 `.drag` 粘贴板，空闲时也在跟 App Nap
    /// 抢 CPU。现在改成监听指针事件：鼠标不动就没有回调，空闲开销归零。
    ///
    /// 事件监听需要辅助功能权限，拿不到时（`pointerMonitor == nil`）
    /// 退回原来那档频率的轮询，行为不变。
    func startHoverPolling() {
        hoverPollerTask?.cancel()
        startPointerMonitor()

        hoverPollerTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(hoverFallbackIntervalMs))
                if Task.isCancelled { break }
                pollHover()
            }
        }
    }

    /// 事件监听在跑的话，轮询只做兜底（防某次事件漏掉把岛卡在展开态）；
    /// 没权限时收不到事件，只能维持高频轮询。
    var hoverFallbackIntervalMs: Int {
        pointerMonitor != nil ? 1_000 : 100
    }

    func startPointerMonitor() {
        guard pointerMonitor == nil, pointerLocalMonitor == nil else { return }

        // 全局：指针在别的 app 上移动 / 拖着别的 app 的文件经过刘海。
        pointerMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged]
        ) { _ in
            scheduleHoverPoll()
        }

        // 本地：指针落在我们自己的窗口上时全局监听收不到事件。
        pointerLocalMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged]
        ) { event in
            scheduleHoverPoll()
            return event
        }
    }

    /// 鼠标移动事件按硬件刷新率触发（ProMotion 屏上 120Hz）。以前每个事件都
    /// 起一个 Task 跳主线程、再从头读一遍拖拽粘贴板；现在合并成“最多一个
    /// 待执行的 poll”，再按 30Hz 上限截断，并且保证连发结束时最后一个事件
    /// 一定会被处理（尾部补一次），不会有事件被丢掉导致悬停不响应。
    func scheduleHoverPoll() {
        guard !hoverPollPending else { return }

        let elapsed = CACurrentMediaTime() - lastPointerPollAt
        let wait = max(0, Self.pointerPollMinimumInterval - elapsed)
        hoverPollPending = true

        Task { @MainActor in
            if wait > 0 {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
            hoverPollPending = false
            lastPointerPollAt = CACurrentMediaTime()
            pollHover()
        }
    }

    /// 30Hz 对悬停检测足够，再高也看不出差别。
    static let pointerPollMinimumInterval: CFTimeInterval = 1.0 / 30.0

    func stopPointerMonitor() {
        if let pointerMonitor {
            NSEvent.removeMonitor(pointerMonitor)
            self.pointerMonitor = nil
        }
        if let pointerLocalMonitor {
            NSEvent.removeMonitor(pointerLocalMonitor)
            self.pointerLocalMonitor = nil
        }
    }

    /// 关闭态的窗口要“只在刘海上接收鼠标事件”。
    ///
    /// 面板窗口是 420×196、层级主菜单+3 的透明 NSPanel，关闭时也一直戳在
    /// 屏幕顶部中间。整块区域都算这个窗口的话，菜单栏上落在 x∈[窗口左, 窗口右]
    /// 的图标会收不到鼠标事件 —— 表现就是 ⌘ 拖拽菜单栏图标拖一点就弹回原位，
    /// 菜单栏下面那圈空白也会吃掉点击。悬停展开靠的是全局鼠标监听，不依赖
    /// 窗口命中，所以关闭态直接让窗口忽略鼠标是安全的；指针真的回到刘海上时
    /// 再恢复，点击展开和拖文件进刘海都照旧。
    func syncClosedWindowHitTesting() {
        guard let window = vm.window else { return }
        // 关掉“悬停展开”时点击是唯一的展开方式，这时不能让窗口忽略鼠标。
        let hoverCanOpen = Defaults[.openNotchOnHover]
        let overNotch = isMouseOverActiveClosedHoverArea()
            || (shouldHideUntilHover && hiddenHoverActivationContainsMouse())
        let hiddenUntilHover = shouldHideUntilHover && !isHovering
        let shouldIgnore = vm.notchState == .closed
            && (hiddenUntilHover || (hoverCanOpen && !overNotch))
        guard window.ignoresMouseEvents != shouldIgnore else { return }
        window.ignoresMouseEvents = shouldIgnore
    }


    func pollHover() {
        syncClosedWindowHitTesting()

        // 先判文件拖拽：这里用 NSPasteboard(.drag) 全局检测，不依赖谁先收到
        // dragEntered。只要拖着文件靠近刘海，就把页面写死成暂存架。
        let isFileDrag = handleFileDragIfNeeded()
        // 触感悬停不依赖 openNotchOnHover，也必须在展开态继续追踪指针位置，
        // 这样关岛时指针还停在原处不会被误判成一次新的进入。
        evaluateHoverHaptic(isFileDragActive: isFileDrag || NotchBridge.shared.isFileDragActive)
        if isFileDrag {
            cancelHoverPreviewAndPendingOpen(animated: true)
            return
        }

        guard Defaults[.openNotchOnHover],
              !coordinator.isHoverOpenSuppressed,
              !lockScreenManager.isLocked,
              !isSneakPeekVisibleOnCurrentScreen,
              vm.notchState == .closed else { return }

        let inside = isMouseOverActiveClosedHoverArea()
        if inside, !isHovering {
            handleHover(true)
        } else if !inside, isHovering {
            finishHoverExit()
        }
    }

    /// 悬停离开的延迟复核：300ms 后指针仍不在刘海命中区，才真正退出。
    func scheduleHoverExitRecheck() {
        hoverExitRecheckTask?.cancel()
        hoverExitRecheckTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !self.isMouseOverActiveClosedHoverArea(),
                      !self.shouldRetainHoverAtScreenTopEdge(),
                      !NotchHoverExitPolicy.shouldIgnoreHoverExit(
                          notchState: self.vm.notchState,
                          pointerInsideNotchWindow: self.isPointInsideNotchWindow()
                      ) else { return }
                self.hoverTask?.cancel()
                self.finishHoverExit()
            }
        }
    }

    func finishHoverExit() {
        if NotchHoverExitPolicy.shouldIgnoreHoverExit(
            notchState: vm.notchState,
            pointerInsideNotchWindow: isPointInsideNotchWindow()
        ) {
            return
        }
        cancelHoverPreviewAndPendingOpen(animated: true)
        withAnimation(Motion.respected(.bouncy.speed(1.2))) {
            isHovering = false
        }

        if vm.notchState == .open && !shouldPreventAutoClose() {
            vm.close()
        }
        // 收起后立刻退回“只在刘海上接收鼠标”，不用等下一次鼠标移动。
        syncClosedWindowHitTesting()
    }
}
