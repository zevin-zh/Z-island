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

@MainActor
struct ContentView: View {
    @EnvironmentObject var vm: DynamicIslandViewModel

    @ObservedObject var coordinator = DynamicIslandViewCoordinator.shared
    @ObservedObject var lockScreenManager = LockScreenManager.shared
    @ObservedObject var menuBarLayout = MenuBarLayout.shared
    /// Width of the closed-notch content, measured so its left edge can be
    /// compared against the frontmost app's menus. Only the *size* is read --
    /// the offset that follows does not change it, so there is no feedback.
    @State var closedContentWidth: CGFloat = 0
    @ObservedObject var capsLockManager = CapsLockManager.shared
    @ObservedObject var localSendService = LocalSendService.shared
    @ObservedObject var shelfState = ShelfStateViewModel.shared
    
    @Default(.showCapsLockLabel) var showCapsLockLabel
    @Default(.capsLockIndicatorTintMode) var capsLockTintMode
    @Default(.enableCapsLockIndicator) var enableCapsLockIndicator
    @Default(.showStandardMediaControls) var showStandardMediaControls
    @Default(.externalDisplayStyle) var externalDisplayStyle
    @Default(.hideNonNotchUntilHover) var hideNonNotchUntilHover
    @Default(.minimumHoverDuration) var minimumHoverDuration
    @Default(.enableHoverPreviewExpansion) var enableHoverPreviewExpansion
    
    @Default(.showOnAllDisplays) var showOnAllDisplays
    
    @State var hoverTask: Task<Void, Never>?
    /// 形状动画期间 SwiftUI 会误报 hover 离开，这里延迟复核指针是否真的走了。
    @State var hoverExitRecheckTask: Task<Void, Never>?
    /// 位置轮询兜底：完全不依赖 SwiftUI 的 onHover 命中测试。
    ///
    /// 现在只在“收不到指针事件”时（没有辅助功能权限）才按高频率跑，
    /// 其余时间交给下面的 `pointerMonitor`，间隔降到 1s 纯做兜底。
    @State var hoverPollerTask: Task<Void, Never>?
    /// 指针事件监听：全局/本地 `mouseMoved` + `leftMouseDragged`。
    /// 装上之后就不再需要 100ms 的常开轮询——鼠标不动就没有回调。
    @State var pointerMonitor: Any?
    @State var pointerLocalMonitor: Any?
    /// 指针事件合并：是否已有一个待执行的 poll，以及上一次 poll 的时间戳。
    @State var hoverPollPending: Bool = false
    @State var lastPointerPollAt: CFTimeInterval = 0
    @State var isHovering: Bool = false
    @State var hoverHapticPolicy = HoverHapticTriggerPolicy()
    @State var hoverPreviewPolicy = HoverPreviewPolicy()
    /// 首次未设显式宽高时量到的收起态内容自然尺寸；之后所有阶段都用显式尺寸，杜绝 nil 跳变。
    @State var closedNaturalInnerSize: CGSize? = nil
    @State var hoverClickMonitor: Any?
    @State var hoverClickLocalMonitor: Any?
    @State var hiddenEdgeHoverPollingTask: Task<Void, Never>?

    @State var gestureProgress: CGFloat = .zero

    @Default(.showNotHumanFace) var showNotHumanFace
    @Default(.useModernCloseAnimation) var useModernCloseAnimation
    @Default(.enableMinimalisticUI) var enableMinimalisticUI


    private func runAfter(_ delay: TimeInterval, _ action: @escaping @Sendable @MainActor () -> Void) {
        guard delay >= 0 else { return }
        Task { @MainActor in
            let nanoseconds = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            action()
        }
    }


    
    let zeroHeightHoverPadding: CGFloat = 10
    private let notchAdditionalRowHeadroom: CGFloat = 132


    var body: some View {
        installRootLifecycleHandlers(on: rootBodyView)
    }

    private var mainLayoutBase: some View {
        NotchLayout()
            // 展开态高度钉死：剪贴板清空后内部内容会塌成 0 高，
            // 而 .background(.black) + .clipShape 跟着内容走，不钉住就会
            // 塌成直角矩形。高度来源必须和窗口一致（dynamicNotchSize，
            // 简约模式下是 minimalisticOpenNotchSize），用全局 openNotchSize
            // 会比窗口高出阴影边距，底部被窗口裁掉。
            .background {
                GeometryReader { geo in
                    Color.clear
                        .onAppear { recordClosedNaturalInnerSize(geo.size) }
                        .onChange(of: geo.size) { _, newSize in
                            recordClosedNaturalInnerSize(newSize)
                        }
                }
            }
            .frame(
                width: containerInnerFrameSize?.width,
                height: containerInnerFrameSize?.height,
                alignment: .top
            )
            .animation(containerFrameAnimation, value: containerInnerFrameSize)
            .frame(alignment: .top)
            .padding(.horizontal, notchHorizontalPadding)
            .padding([.horizontal, .bottom], vm.notchState == .open ? 12 : 0)
            .background(.black)
            .clipShape(resolvedClipShape)
            // Keep the anti-gap fill outside the clipped notch. The window sits
            // this far above screen.maxY, so placing the spacer after clipShape
            // leaves the notch's top corners anchored to the visible screen edge.
            .padding(.top, isIslandMode ? 0 : notchTopScreenBleedAmount)
            .overlay(alignment: .top) {
                if !isIslandMode {
                    Rectangle()
                        .fill(.black)
                        .frame(
                            height: HoverPreviewContainerGeometry.topBleedOverlayHeight(
                                bleed: notchTopScreenBleedAmount
                            )
                        )
                }
            }
            .compositingGroup()
            .shadow(
                color: ((vm.notchState == .open || isHovering) && Defaults[.enableShadow])
                    ? .black.opacity(0.6)
                    : .clear,
                radius: Defaults[.cornerRadiusScaling] ? 10 : 5
            )
            // Extra horizontal inset for Dynamic Island mode so the shadow
            // is not clipped by the outer frame constraint
            .padding(.horizontal, isIslandMode ? dynamicIslandShadowInset : 0)
            .padding(.bottom, isIslandMode ? dynamicIslandShadowInset : 0)
            .padding(.top, pillTopOffset)
            .accessibilityIdentifier("AtollNotch")
    }

    private var closedContainerHorizontalPadding: CGFloat {
        activeCornerRadiusInsets.closed.bottom
    }

    var openContainerHorizontalPadding: CGFloat {
        if Defaults[.cornerRadiusScaling] {
            return activeCornerRadiusInsets.opened.top - 5
        }
        return activeCornerRadiusInsets.opened.bottom - 5
    }

    /// 三阶段（收起 / 悬停微扩 / 完全展开）统一的显式内框尺寸。
    /// 只在启动首帧尚未测到自然尺寸时返回 nil（走原始自适应布局），之后绝不回到 nil。
    var containerInnerFrameSize: CGSize? {
        if vm.notchState == .open {
            return HoverPreviewContainerGeometry.openInnerSize(
                openSize: dynamicNotchSize,
                openHorizontalPadding: openContainerHorizontalPadding
            )
        }
        if let previewSize = vm.hoverPreviewSize {
            return HoverPreviewContainerGeometry.previewInnerSize(
                previewSize: previewSize,
                closedHorizontalPadding: closedContainerHorizontalPadding
            )
        }
        return closedNaturalInnerSize
    }

    private var containerFrameAnimation: Animation? {
        if vm.notchState == .open {
            return Motion.respected(openContainerSpring)
        }
        return Motion.respected(previewContainerSpring)
    }

    func recordClosedNaturalInnerSize(_ size: CGSize) {
        // 只在收起且无预览时记录自然尺寸：`.background` 在显式 `.frame` 内侧，
        // GeometryReader 拿到的是 `NotchLayout()` 自身上报的自然尺寸（第二轮也不会
        // 读回外层显式 frame 尺寸）。允许随收起内容变化更新，避免首帧恰逢内联 HUD
        // 或悬停时把非基准尺寸永久锁死。
        guard vm.notchState == .closed,
              vm.hoverPreviewSize == nil,
              !coordinator.firstLaunch,
              size.width > 0, size.height > 0 else { return }
        if closedNaturalInnerSize != size {
            closedNaturalInnerSize = size
        }
    }

    private var configuredMainLayout: some View {
        mainLayoutBase
            .conditionalModifier(!useModernCloseAnimation) { view in
                let hoverAnimation = Animation.bouncy.speed(1.2)
                let notchStateAnimation = Animation.spring(response: 0.42, dampingFraction: 1.0, blendDuration: 0)
                return view
                    .animation(Motion.respected(hoverAnimation), value: isHovering)
                    .animation(Motion.respected(.spring(response: 0.28, dampingFraction: 0.86)), value: vm.hoverPreviewSize)
                    .animation(Motion.respected(notchStateAnimation), value: vm.notchState)
                    .animation(Motion.respected(.smooth), value: gestureProgress)
                    .transition(.blurReplace.animation(Motion.respected(.interactiveSpring(dampingFraction: 1.2))))
            }
            .conditionalModifier(useModernCloseAnimation) { view in
                // 原来 open/close 都是 dampingFraction 1.0（完全不回弹），
                // 收放像被硬切；给一点回弹余量，手感更接近 iOS 灵动岛。
                let hoverAnimation = Animation.spring(response: 0.26, dampingFraction: 0.86)
                let openAnimation = Animation.spring(response: 0.46, dampingFraction: 0.84, blendDuration: 0.2)
                let closeAnimation = Animation.spring(response: 0.36, dampingFraction: 0.94, blendDuration: 0.1)
                let notchAnimation = vm.notchState == .open ? openAnimation : closeAnimation
                return view
                    .animation(Motion.respected(hoverAnimation), value: isHovering)
                    .animation(Motion.respected(.spring(response: 0.28, dampingFraction: 0.86)), value: vm.hoverPreviewSize)
                    .animation(Motion.respected(notchAnimation), value: vm.notchState)
                    .animation(Motion.respected(.smooth), value: gestureProgress)
            }
            .conditionalModifier(interactionsEnabled) { view in
                view
                    .contentShape(resolvedClipShape)
                    .onHover { hovering in
                        handleHover(hovering)
                    }
                    .onTapGesture {
                        if vm.notchState == .closed {
                            triggerHapticIfAllowed()
                        }
                        openNotch()
                    }
                    .conditionalModifier(Defaults[.enableGestures]) { view in
                        view
                            .panGesture(direction: .down) { translation, phase in
                                handleDownGesture(translation: translation, phase: phase)
                            }
                    }
            }
            .conditionalModifier((Defaults[.closeGestureEnabled] || Defaults[.reverseScrollGestures]) && Defaults[.enableGestures] && interactionsEnabled) { view in
                view
                    .panGesture(direction: .up) { translation, phase in
                        handleUpGesture(translation: translation, phase: phase)
                    }
            }
            // Shadow bottom padding and hide-until-hover offset applied AFTER
            // interaction modifiers so .contentShape / .onHover only covers
            // the actual notch content, not the shadow clearance below it.
            .padding(.bottom, notchBottomPadding)
            .offset(y: shouldHideUntilHover && !isHovering
                ? -(vm.closedNotchSize.height + pillTopOffset + currentShadowPadding + 10)
                : 0
            )
            .onAppear(perform: {
                startHoverPolling()
                if coordinator.firstLaunch {
                    // Single open during first launch; closeHello() handles the timed close.
                    runAfter(1) {
                        openNotch()
                    }
                }
            })
            .onChange(of: vm.notchState) { _, newState in
                if newState == .open {
                    // 只取消延迟任务，不要另开 withAnimation(nil) 清空预览尺寸——
                    // openNotch() 已在同一动画事务里把尺寸推向展开目标。
                    hoverTask?.cancel()
                    hoverPreviewPolicy.cancel()
                }
                // Reset hover state when notch state changes
                if newState == .closed && isHovering {
                    withAnimation {
                        isHovering = false
                    }
                }
            }
            .onChange(of: vm.isBatteryPopoverActive) { _, newPopoverState in
                runAfter(0.1) {
                    if !newPopoverState && !isHovering && vm.notchState == .open && !shouldPreventAutoClose() {
                        vm.close()
                    }
                }
            }
            .onChange(of: vm.shouldRecheckHover) { _, _ in
                // Recheck hover state when popovers are closed
                runAfter(0.1) {
                    if vm.notchState == .open && !shouldPreventAutoClose() && !isHovering {
                        vm.close()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .sharingDidFinish)) { _ in
                runAfter(0.1) {
                    if vm.notchState == .open && !isHovering && !shouldPreventAutoClose() {
                        vm.close()
                    }
                }
            }
            .onChange(of: coordinator.sneakPeek.show) { _, sneakPeekShowing in
                // When sneak peek finishes, check if user is still hovering and open notch if needed
                if !sneakPeekShowing {
                    runAfter(0.2) {
                        if isHovering && vm.notchState == .closed && !coordinator.isHoverOpenSuppressed {
                            openNotch()
                        }
                    }
                }
            }
    }

    private var rootBodyView: some View {
        ZStack(alignment: .top) {
            configuredMainLayout
        }
        .frame(
            maxWidth: (dynamicNotchSize.width + (vm.notchState == .open ? 24 : 0) + (isDynamicIslandMode ? dynamicIslandShadowInset * 2 : 0)).rounded(),
            maxHeight: (dynamicNotchSize.height + (vm.notchState == .open ? 12 : 0) + (isIslandMode ? 0 : notchTopScreenBleedAmount) + (isDynamicIslandMode ? dynamicIslandTopOffset + dynamicIslandShadowInset * 2 : currentShadowPadding)).rounded(),
            alignment: .top
        )
        .animation(nil, value: vm.notchState)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(dragDetector)
        .environmentObject(vm)
    }

    private func installRootLifecycleHandlers<Content: View>(on view: Content) -> some View {
        installPrimaryRootLifecycleHandlers(on: view)
    }

    private func installPrimaryRootLifecycleHandlers<Content: View>(on view: Content) -> some View {
        view
            .onAppear {
                startHiddenEdgeHoverPolling()
                syncClosedWindowHitTesting()
                // Deterministic teardown for borderless panels (`.onDisappear` is
                // unreliable); the window-cleanup path calls this before closing.
                vm.onViewTeardown = { performViewTeardown() }
            }
            .onAppear {
                if vm.notchState == .closed { menuBarLayout.startTracking() }
            }
            .onChange(of: vm.notchState) { _, state in
                // An open notch covers the menu bar wholesale and is the user's
                // own doing, so there is nothing to step around while it is up.
                if state == .closed {
                    menuBarLayout.startTracking()
                } else {
                    menuBarLayout.stopTracking()
                }
                syncClosedWindowHitTesting()
            }
            .onChange(of: hideNonNotchUntilHover) { _, _ in
                syncClosedWindowHitTesting()
            }
            .onChange(of: externalDisplayStyle) { _, _ in
                syncClosedWindowHitTesting()
            }
            .onReceive(vm.$hoverPreviewSize) { newSize in
                // External `vm.close()` / `vm.open()` clears the preview directly;
                // make sure the pending hover-open task and policy token die with it.
                if newSize == nil, hoverPreviewPolicy.isArmed {
                    cancelHoverPreviewAndPendingOpen(animated: false)
                }
            }
            .onChange(of: minimumHoverDuration) { _, _ in
                cancelHoverPreviewAndPendingOpen(animated: true)
            }
            .onChange(of: enableHoverPreviewExpansion) { _, _ in
                cancelHoverPreviewAndPendingOpen(animated: true)
            }
            .onChange(of: Defaults[.openNotchOnHover]) { _, _ in
                cancelHoverPreviewAndPendingOpen(animated: true)
            }
            .onChange(of: lockScreenManager.isLocked) { _, locked in
                if locked { cancelHoverPreviewAndPendingOpen(animated: false) }
            }
            .onDisappear {
                performViewTeardown()
            }
    }

}

struct FullScreenDropDelegate: DropDelegate {
    @Binding var isTargeted: Bool
    let onDrop: () -> Void

    func dropEntered(info _: DropInfo) {
        isTargeted = true
    }

    func dropExited(info _: DropInfo) {
        isTargeted = false
    }

    func performDrop(info _: DropInfo) -> Bool {
        isTargeted = false
        onDrop()
        return true
    }
}
