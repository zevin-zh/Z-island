/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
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
import Defaults

/// Clipboard as a vertical list of full-width rows, each draggable out to other apps,
/// tap to copy, with always-visible pin/delete actions on the trailing edge.
/// Used both as the dedicated `.notchTab` view and in `.separateTab` split mode.
struct NotchClipboardView: View {
    @EnvironmentObject var vm: DynamicIslandViewModel
    @ObservedObject var clipboardManager = ClipboardManager.shared
    @State private var hoveredItemId: UUID?
    @State private var justCopiedId: UUID?
    @State private var suppressionToken = UUID()
    @State private var isSuppressing = false
    @State private var showClearHistoryAlert = false
    @State private var autoCloseToken = UUID()

    /// 搜索词只存在于当前面板会话里，不写进 Defaults。
    @State private var searchText: String = ""
    @FocusState private var isSearchFocused: Bool
    /// 标题行实测高度；列表靠它让开位置（空状态不用，它走 offset 对齐）。
    @State private var headerHeight: CGFloat = 40
    /// 分类筛选。写进 Defaults，岛收起再打开还停在原来的分类上。
    @Default(.clipboardCategory) private var category


    private var hasAnyItems: Bool {
        !clipboardManager.clipboardHistory.isEmpty || !clipboardManager.pinnedItems.isEmpty
    }

    /// 置顶条目永远可见；普通历史按分类和搜索词筛选。
    private var sections: ClipboardListFilter.Sections {
        ClipboardListFilter.sections(
            pinned: clipboardManager.pinnedItems,
            history: clipboardManager.clipboardHistory,
            query: searchText,
            category: category
        )
    }

    /// 空状态靠上下等分居中（不额外加 padding）：实测加 36pt 反而会把中心
    /// 往下顶 18pt，跟暂存架那条线错开。

    var body: some View {
        let sections = self.sections
        ZStack(alignment: .top) {
            Group {
                if !hasAnyItems {
                    emptyState
                } else if sections.isEmpty {
                    if !ClipboardListFilter.isSearching(searchText) {
                        filteredEmptyState
                    } else {
                        emptyStateContent(message: "No matching items")
                    }
                } else {
                    ScrollView {
                        listContent(for: sections)
                    }
                    // 列表得让开标题行，否则行会滑到 chip 下面。
                    .padding(.top, headerHeight)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            header
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
        }
        // alignment: .top 不能省：默认是居中，而两种状态的内容高度不一样（有 chip / 没 chip），
        // 整体会被上下居中，未尾就是标题跟着上下飘几 pt。
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onHover { updateSuppression(for: $0) }
        .onDisappear {
            updateSuppression(for: false)
            // Release the alert-driven suppression too: if the view is torn down while
            // the clear-history alert is open, onChange never fires false and it leaks.
            vm.setAutoCloseSuppression(false, token: autoCloseToken)
        }
        // 系统 .alert 会在整个面板上铺遮罩 —— 面板比岛大，会露出灰色矩形。
        // 改成岛内自绘确认卡，遮罩只落在卡片上。
        .overlay {
            if showClearHistoryAlert {
                clearHistoryConfirmCard
            }
        }
        .onChange(of: showClearHistoryAlert) { _, isShowing in
            vm.setAutoCloseSuppression(isShowing, token: autoCloseToken)
        }
        .onChange(of: hasAnyItems) { _, hasAnyItems in
            ClipboardSearchState.resetIfEmpty(
                hasAnyItems: hasAnyItems,
                searchText: &searchText,
                isSearchFocused: &isSearchFocused
            )
        }
        .onExitCommand {
            handleSearchEscape()
        }
        .onAppear {
            ClipboardSearchState.resetIfEmpty(
                hasAnyItems: hasAnyItems,
                searchText: &searchText,
                isSearchFocused: &isSearchFocused
            )
            if Defaults[.enableClipboardManager], !clipboardManager.isMonitoring {
                clipboardManager.startMonitoring()
            }
        }
    }

    private var clearHistoryConfirmCard: some View {
        VStack(spacing: 10) {
            Text("Clear Clipboard History?")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            Text("This removes every saved clipboard item from the notch tab.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    showClearHistoryAlert = false
                } label: {
                    Text("Cancel")
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(.white.opacity(0.12)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    clipboardManager.clearHistory()
                    showClearHistoryAlert = false
                } label: {
                    Text("Clear History")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.red.opacity(0.85)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .frame(maxWidth: 320)
        .background {
            // 不透明：半透明时后面的空状态/卡片会透上来，看着像字叠字。
            // 比岛底黑略亮一点，靠颜色差 + 描边把卡片从背景里拎出来。
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(white: 0.11))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
        .padding(12)
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }

    /// 标题、分类 chip、清空按钮共处一行。
    ///
    /// 以前 chip 另起一行，内容区被压低 ~36pt，空状态就跟暂存架页对不齐了
    /// （展开态整块只有 200pt）。并到一行以后内容区起点与暂存架一致。
    private var header: some View {
        let categoryCounts = ClipboardListFilter.categoryCounts(
            pinned: clipboardManager.pinnedItems,
            history: clipboardManager.clipboardHistory,
            query: searchText
        )
        return HStack(spacing: 10) {
            Text("Clipboard")
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .fixedSize()

            if !clipboardManager.clipboardHistory.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ClipboardCategory.allCases) { chip in
                            categoryChip(chip, count: categoryCounts[chip] ?? 0)
                        }
                    }
                }
                .frame(height: 24)
            }

            Spacer(minLength: 6)

            if hasAnyItems {
                searchField
            }

            if !clipboardManager.clipboardHistory.isEmpty {
                Button(action: { showClearHistoryAlert = true }) {
                    Image(systemName: "trash")
                        .font(.system(size: 14))
                        .foregroundStyle(.red)
                        .frame(width: 16, height: 16)
                        .padding(5)
                        .background(Color.white.opacity(0.1))
                        .clipShape(Circle())
                }
                .buttonStyle(PlainButtonStyle())
                .accessibilityLabel(Text("Clear History"))
            }
        }
        // 行高钉死：有 chip 时行高 26，没 chip 时只剩标题（~19），
        // 不钉的话标题会在空/非空两种状态之间上下飘 5pt。
        .frame(height: 26)
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }


    private var searchField: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))

            TextField("", text: $searchText, prompt: Text("Search clipboard..."))
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.white)
                .tint(.white)
                .focused($isSearchFocused)
                .accessibilityLabel(Text("Search clipboard..."))
                .help("Search clipboard...")
                .onKeyPress(.escape) {
                    handleSearchEscape()
                    return .handled
                }

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
                .help("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(width: 132)
        .background(Capsule().fill(Color.white.opacity(0.1)))
        .overlay {
            Capsule()
                .strokeBorder(Color.white.opacity(isSearchFocused ? 0.28 : 0), lineWidth: 1)
        }
        .animation(Motion.respected(.easeInOut(duration: 0.12)), value: isSearchFocused)
    }

    private func handleSearchEscape() {
        switch ClipboardSearchEscapeAction.forQuery(searchText) {
        case .clearQuery:
            searchText = ""
        case .closePanel:
            isSearchFocused = false
            vm.close()
        }
    }


    private func categoryChip(_ chip: ClipboardCategory, count: Int) -> some View {
        let isSelected = category == chip
        return Button {
            withAnimation(Motion.respected(.easeInOut(duration: 0.15))) {
                category = chip
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: chip.icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(chip.title)
                    .font(.system(size: 11, weight: .medium))
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold))
                        .opacity(0.65)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(isSelected ? Color.white.opacity(0.9) : Color.white.opacity(0.1)))
            .foregroundStyle(isSelected ? Color.black : Color.white.opacity(0.75))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(chip.title))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
    /// 该分类下没有内容（历史里其实是有的）。
    ///
    /// 不给 minHeight：展开态高度固定 184pt，头部 + 分类条占 40pt，
    /// 再要求 140pt 会把内容顶出窗口底部（上一个版本的「全部」按钮就被裁掉一半）。
    /// 回到「全部」不需要额外按钮 —— 上面那排 chip 就在旁边。
    private var filteredEmptyState: some View {
        emptyStateContent(message: "No items in this category")
    }

    private var emptyState: some View {
        emptyStateContent(message: "No copies yet")
    }

    /// 空状态的唯一实现：只一行字，不画图标。
    ///
    /// 位置：标题行占掉顶部一块，肉眼要求的「居中」是居中在标题行下方剩下的空间里
    /// （实测面板 0..210，标题内容到 85，目标中心 ~147）。
    /// SwiftUI 给这个视图的高度比可见面板大，直接 `maxHeight: .infinity` 居中的话
    /// 会落在 121 左右、贴着标题行，所以用 offset 补下去。
    private static let emptyStateVerticalOffset: CGFloat = 23

    private func emptyStateContent(message: LocalizedStringKey) -> some View {
        Text(message)
            .foregroundStyle(.gray)
            .font(.system(.title3, design: .rounded))
            .fontWeight(.medium)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(y: Self.emptyStateVerticalOffset)
    }

    private func listContent(for sections: ClipboardListFilter.Sections) -> some View {
        let pinned = sections.pinned
        let regular = sections.regular
        return LazyVStack(spacing: 0) {
            if !pinned.isEmpty {
                ForEach(Array(pinned.enumerated()), id: \.element.id) { index, item in
                    row(for: item, isPinned: true, isLast: index == pinned.count - 1 && regular.isEmpty)
                }
            }
            if !pinned.isEmpty && !regular.isEmpty {
                sectionDivider
            }
            if !regular.isEmpty {
                ForEach(Array(regular.enumerated()), id: \.element.id) { index, item in
                    row(for: item, isPinned: false, isLast: index == regular.count - 1)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var sectionDivider: some View {
        Color.white.opacity(0.12)
            .frame(height: 0.5)
            .padding(.vertical, 4)
            .padding(.leading, 46)
    }

    private var rowDivider: some View {
        Color.white.opacity(0.08)
            .frame(height: 0.5)
            .padding(.leading, 46)
    }


    @ViewBuilder
    private func row(for item: ClipboardItem, isPinned: Bool, isLast: Bool) -> some View {
        VStack(spacing: 0) {
            ClipboardListRow(
                item: item,
                isHovered: hoveredItemId == item.id,
                justCopied: justCopiedId == item.id,
                isPinned: isPinned,
                onCopy: { copy(item) },
                onTogglePin: { clipboardManager.togglePin(for: item) },
                onDelete: { clipboardManager.deleteItem(item) }
            )
            .contentShape(Rectangle())
            .clipboardDraggable(item)
            .onHover { hovering in
                // Only clear on exit if the id still refers to this row:
                // entering the next row can fire `true` before this row's
                // `false`, and an unconditional nil would wipe that entry.
                if hovering { hoveredItemId = item.id }
                else if hoveredItemId == item.id { hoveredItemId = nil }
            }
            .onTapGesture { copy(item) }
            .contextMenu {
                Button { copy(item) } label: { Text("Copy") }
                Button { clipboardManager.togglePin(for: item) } label: {
                    Text(isPinned ? LocalizedStringKey("Unpin item") : LocalizedStringKey("Pin item"))
                }
                Divider()
                Button(role: .destructive) { clipboardManager.deleteItem(item) } label: {
                    Text("Delete")
                }
            }
            if !isLast {
                rowDivider
            }
        }
    }


    private func copy(_ item: ClipboardItem) {
        clipboardManager.copyToClipboard(item)
        withAnimation { justCopiedId = item.id }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if justCopiedId == item.id {
                withAnimation { justCopiedId = nil }
            }
        }
    }

    private func updateSuppression(for hovering: Bool) {
        guard hovering != isSuppressing else { return }
        isSuppressing = hovering
        vm.setScrollGestureSuppression(hovering, token: suppressionToken)
    }
}

/// One clipboard entry as a full-width list row: thumbnail/type icon, preview, meta,
/// and always-visible pin/delete buttons in a dedicated trailing action column.
struct ClipboardListRow: View {
    let item: ClipboardItem
    let isHovered: Bool
    let justCopied: Bool
    let isPinned: Bool
    let onCopy: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    /// 112px 下采样上限足够覆盖 24pt 缩略图在 2x 屏及 `aspectRatio(contentMode: .fill)` 裁切下的需求。
    private static let thumbnailMaxPixelSize: CGFloat = 112

    // Decode the image once per item instead of on every render. `body` re-runs for hover
    // and copy-feedback changes, and decoding the on-disk PNG on the main thread each time
    // is wasteful; `.task(id:)` loads it once and refreshes only when the item changes.
    @State private var cachedImage: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                thumbnail
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.preview)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    metaLine
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("\(item.type.displayName): \(item.preview)"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onCopy() }

            HStack(spacing: 4) {
                ClipboardActionButton(
                    icon: isPinned ? "pin.fill" : "pin",
                    foreground: isPinned ? .yellow : Color.white.opacity(0.55),
                    hoverForeground: isPinned ? .yellow : Color.white.opacity(0.85),
                    helpText: pinActionTitle,
                    isSelected: isPinned,
                    action: onTogglePin
                )
                ClipboardActionButton(
                    icon: "xmark",
                    foreground: Color.white.opacity(0.55),
                    hoverForeground: Color.white.opacity(0.85),
                    helpText: "Delete",
                    action: onDelete
                )
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36, alignment: .center)
        .background(rowBackground)
        .task(id: item.id) {
            guard item.type == .image else {
                cachedImage = nil
                return
            }
            let item = self.item
            let decodeTask = Task.detached(priority: .userInitiated) { () -> NSImage? in
                guard let data = item.getImageData() else { return nil }
                guard !Task.isCancelled else { return nil }
                return NSImage.downsampled(data: data, maxPixelSize: Self.thumbnailMaxPixelSize)
            }
            let image = await withTaskCancellationHandler {
                await decodeTask.value
            } onCancel: {
                decodeTask.cancel()
            }
            guard !Task.isCancelled else { return }
            cachedImage = image
        }
    }

    @ViewBuilder
    private var metaLine: some View {
        HStack(spacing: 6) {
            Text(item.type.displayName)
                .font(.system(size: 10.5))
                .foregroundStyle(Color.white.opacity(0.5))
            Spacer(minLength: 4)
            Text(timeAgoString(from: item.timestamp))
                .font(.system(size: 10.5))
                .foregroundStyle(Color.white.opacity(0.4))
        }
    }

    @ViewBuilder
    private var rowBackground: some View {
        if justCopied {
            RoundedRectangle(cornerRadius: 6).fill(Color.green.opacity(0.10))
        } else if isHovered {
            RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.09))
        } else {
            Color.clear
        }
    }

    private var pinActionTitle: LocalizedStringKey {
        isPinned ? "Unpin item" : "Pin item"
    }

    @ViewBuilder
    private var thumbnail: some View {
        if item.type == .image, let nsImage = cachedImage {
            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.1), lineWidth: 0.5))
                .overlay {
                    if justCopied {
                        RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.5))
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.green)
                    }
                }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.white.opacity(0.08))
                Image(systemName: justCopied ? "checkmark.circle.fill" : item.type.icon)
                    .font(.system(size: 13))
                    .foregroundColor(justCopied ? .green : Color.white.opacity(0.85))
            }
            .frame(width: 24, height: 24)
        }
    }

    private func timeAgoString(from date: Date) -> String {
        let interval = Date().timeIntervalSince(date)
        if interval < 60 { return String(localized: "Just now") }
        if interval < 3600 { return String(localized: "\(Int(interval/60))m") }
        return String(localized: "\(Int(interval/3600))h")
    }
}


private struct ClipboardActionButton: View {
    let icon: String
    let foreground: Color
    let hoverForeground: Color
    let helpText: LocalizedStringKey
    let isSelected: Bool
    let action: () -> Void


    init(icon: String, foreground: Color, hoverForeground: Color, helpText: LocalizedStringKey, isSelected: Bool = false, action: @escaping () -> Void) {
        self.icon = icon
        self.foreground = foreground
        self.hoverForeground = hoverForeground
        self.helpText = helpText
        self.isSelected = isSelected
        self.action = action
    }

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isHovering ? hoverForeground : foreground)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.white.opacity(isHovering ? 0.10 : 0))
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(helpText)
        .accessibilityLabel(Text(helpText))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
