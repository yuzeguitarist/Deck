// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Compact row view for vertical mode. Layout: [thumbnail/icon 40pt] [content preview flex] [time + type 60pt]
struct ClipItemRowView: View {
    private struct AssetTaskID: Equatable {
        let item: ObjectIdentifier
        let imageMaxPixelSize: Int?
    }

    @Bindable var item: ClipboardItem
    let isSelected: Bool
    @Binding var showPreview: Bool
    /// Vertical-mode subtitle: same `• #n` layout as queue mode (see `rowSubtitle`); horizontal mode still uses the card badge.
    let quickPasteNumber: Int?
    var selectionNumber: Int?
    var onDelete: (() -> Void)?

    @State private var vm = DeckViewModel.shared
    @State private var pasteQueue = PasteQueueService.shared
    @State private var isHovered = false
    @State private var contextMenuID = UUID()
    @State private var isEditingTitle = false
    @State private var titleDraft = ""
    @State private var titleFieldFocused = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    @State private var imageThumbnail: (item: ObjectIdentifier, maxPixelSize: Int, image: CGImage)?
    @State private var completedThumbnailRequest: (id: AssetTaskID, dimensionsNotBefore: ContinuousClock.Instant)?
    @State private var imageDimensions: (item: ObjectIdentifier, text: String)?
    @State private var faviconImage: NSImage?

    private var isCompact: Bool { vm.usesCompactRows }
    private var iconSize: CGFloat { isCompact ? Const.verticalCompactRowIconSize : Const.verticalRowIconSize }
    private var iconCornerRadius: CGFloat { isCompact ? 4 : 6 }
    private var rowCornerRadius: CGFloat { isCompact ? 9 : 16 }

    init(
        item: ClipboardItem,
        isSelected: Bool,
        showPreview: Binding<Bool>,
        quickPasteNumber: Int? = nil,
        selectionNumber: Int? = nil,
        onDelete: (() -> Void)? = nil
    ) {
        self.item = item
        self.isSelected = isSelected
        self._showPreview = showPreview
        self.quickPasteNumber = quickPasteNumber
        self.selectionNumber = selectionNumber
        self.onDelete = onDelete
    }

    /// Whether the "Ask AI" context menu item should be shown.
    private func canAskAI(hasOCRText: Bool) -> Bool {
        switch item.itemType {
        case .text, .url, .code, .color:
            return true
        case .image:
            return hasOCRText
        default:
            return false
        }
    }

    var body: some View {
        let imageMaxPixelSize: Int? = item.itemType == .image
            ? Int((iconSize * displayScale * 2).rounded(.up))
            : nil
        let assetTaskID = AssetTaskID(item: ObjectIdentifier(item), imageMaxPixelSize: imageMaxPixelSize)

        return HStack(spacing: Const.space8) {
            leadingIcon
                .frame(width: iconSize, height: iconSize)

            VStack(alignment: .leading, spacing: 2) {
                if isEditingTitle {
                    titleEditor
                } else {
                    rowTitle(assetTaskID: assetTaskID)
                    if !isCompact {
                        rowSubtitle
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isCompact {
                // The marks take the place of the date, so the title keeps its width.
                if let selectionNumber {
                    SelectionBadgeView(number: selectionNumber, ring: .clear)
                } else if hasMarks {
                    HStack(spacing: 4) { rowMarks }
                } else {
                    rowDate
                }
            } else {
                trailingInfo
                    .frame(width: Const.verticalRowTrailingWidth)
            }
        }
        .padding(.horizontal, isCompact ? Const.space8 : Const.space12)
        .padding(.vertical, isCompact ? 0 : Const.space8)
        .frame(maxWidth: .infinity, minHeight: isCompact ? Const.verticalCompactRowHeight : Const.verticalRowHeight)
        .background {
            RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                .fill(rowBackground)
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: rowCornerRadius + 1, style: .continuous)
                    .strokeBorder(Const.selectionBorderColor, lineWidth: 2)
                    .padding(-1)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous))
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            if selectionNumber != nil {
                ClipItemSelectionMenu(item: item, onDelete: onDelete)
            } else {
                contextMenuContent(hasOCRText: item.hasOCRTextForImage)
            }
        }
        .id(contextMenuID)
        .onDrag { createDragItemProvider() }
        .onChange(of: item.searchTextVersion) { _, _ in
            contextMenuID = UUID()
        }
        .onChange(of: vm.titleEditingResetToken) { _, _ in
            if isEditingTitle {
                titleDraft = item.displayTitle ?? ""
                isEditingTitle = false
                titleFieldFocused = false
            }
            vm.isEditingItemTitle = false
        }
        .onDisappear {
            if completedThumbnailRequest != nil {
                completedThumbnailRequest = nil
            }
            if isEditingTitle {
                titleDraft = item.displayTitle ?? ""
                isEditingTitle = false
                titleFieldFocused = false
                vm.isEditingItemTitle = false
            }
        }
        .task(id: assetTaskID, priority: .utility) {
            if let imageMaxPixelSize {
                let dimensionsNotBefore = ContinuousClock.now + .milliseconds(150)
                await loadThumbnailIfNeeded(maxPixelSize: imageMaxPixelSize)
                guard !Task.isCancelled else { return }
                completedThumbnailRequest = (assetTaskID, dimensionsNotBefore)
            } else {
                await loadFaviconIfNeeded()
            }
        }
    }

    private var rowBackground: Color {
        if isSelected {
            return Const.selectionColor
        } else if isHovered {
            return Const.cardBackground
        }
        return .clear
    }

    // MARK: - Leading Icon

    @ViewBuilder
    private var leadingIcon: some View {
        Group {
            switch item.itemType {
            case .image:
                if let thumbnail = imageThumbnail, thumbnail.item == ObjectIdentifier(item) {
                    ZStack {
                        RoundedRectangle(cornerRadius: iconCornerRadius, style: .continuous)
                            .fill(Const.elementBackground)
                        imageThumbnailView(thumbnail.image)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: iconCornerRadius, style: .continuous))
                } else {
                    iconView("photo")
                }
            case .file:
                if let paths = item.filePaths, let first = paths.first {
                    HistoryFileIcon(path: first) { iconView("doc") }
                } else {
                    iconView("doc")
                }
            case .color:
                if let color = item.colorValue {
                    RoundedRectangle(cornerRadius: iconCornerRadius, style: .continuous)
                        .fill(Color(nsColor: color))
                } else {
                    iconView("paintpalette")
                }
            case .url:
                if let favicon = faviconImage {
                    Image(nsImage: favicon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: iconSize, height: iconSize)
                        .clipShape(RoundedRectangle(cornerRadius: iconCornerRadius, style: .continuous))
                } else if let sourceIconPath = item.sourceIconFilePath {
                    HistoryFileIcon(path: sourceIconPath) { iconView("link") }
                } else {
                    iconView("link")
                }
            case .code:
                iconView("chevron.left.forwardslash.chevron.right")
            default:
                if let sourceIconPath = item.sourceIconFilePath {
                    HistoryFileIcon(path: sourceIconPath) { iconView("doc.plaintext") }
                } else {
                    iconView("doc.plaintext")
                }
            }
        }
    }

    private func iconView(_ systemName: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: iconCornerRadius, style: .continuous)
                .fill(Const.elementBackground)
            Image(systemName: systemName)
                .font(.system(size: isCompact ? 11 : 16))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func imageThumbnailView(_ thumb: CGImage) -> some View {
        let aspectRatio = CGFloat(thumb.width) / CGFloat(max(1, thumb.height))
        let squareTolerance: CGFloat = 0.18

        if abs(aspectRatio - 1.0) <= squareTolerance {
            // Near-square: show in full, no cropping
            Image(decorative: thumb, scale: 1.0)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: iconSize, height: iconSize)
        } else if aspectRatio > 1.0 {
            // Unusually wide: align left, crop overflow on the right
            Image(decorative: thumb, scale: 1.0)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: iconSize, height: iconSize, alignment: .leading)
                .clipped()
        } else {
            // Unusually tall: align top, crop overflow at the bottom
            Image(decorative: thumb, scale: 1.0)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: iconSize, height: iconSize, alignment: .top)
                .clipped()
        }
    }

    // MARK: - Title & Subtitle

    @ViewBuilder
    private func rowTitle(assetTaskID: AssetTaskID) -> some View {
        if let title = item.displayTitle {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        } else {
            let isImage = assetTaskID.imageMaxPixelSize != nil
            let dimensionsNotBefore = isImage && completedThumbnailRequest?.id == assetTaskID
                ? completedThumbnailRequest?.dimensionsNotBefore : nil
            let title = Text(rowPrimaryText)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if isImage, item.cachedHistoryImageDimensions == nil, let dimensionsNotBefore {
                title.task(id: assetTaskID, priority: .utility) {
                    await loadImageDimensionsIfNeeded(notBefore: dimensionsNotBefore)
                }
            } else {
                title
            }
        }
    }

    @ViewBuilder
    private var rowSubtitle: some View {
        HStack(spacing: 4) {
            if !item.appName.isEmpty {
                Text(item.appName)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            rowMarks
        }
    }

    @ViewBuilder
    private var rowMarks: some View {
        if let queuePos = pasteQueue.queuePosition(of: item) {
            rowMarkSeparator
            Text("#\(queuePos + 1)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.orange)
        }

        if let quickPasteNumber {
            rowMarkSeparator
            Text("#\(quickPasteNumber)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Const.verticalQuickPasteSubtitleIndexColor)
        }

        if item.isTemporary {
            Image(systemName: "timer")
                .font(.system(size: 10))
                .foregroundStyle(.orange)
        }
    }

    private var hasMarks: Bool {
        pasteQueue.queuePosition(of: item) != nil || quickPasteNumber != nil || item.isTemporary
    }

    @ViewBuilder
    private var rowMarkSeparator: some View {
        if !isCompact {
            Text("•")
                .foregroundStyle(.secondary)
                .font(.system(size: 9))
        }
    }

    private var rowDate: some View {
        // A panel that stays open shows how long ago, as time goes on.
        TimelineView(.everyMinute) { _ in
            Text(item.timestamp.relativeDate())
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var rowPrimaryText: String {
        switch item.itemType {
        case .image where isCompact && hasMultipleImages:
            return verticalMultiImageCountText
        case .image:
            if let dimensions = imageDimensions, dimensions.item == ObjectIdentifier(item) {
                return dimensions.text
            }
            if let size = item.cachedHistoryImageDimensions {
                return "\(Int(size.width)) × \(Int(size.height))"
            }
            return NSLocalizedString("图片", comment: "Clipboard item description: image")
        case .file:
            if let paths = item.filePaths, let first = paths.first {
                return URL(fileURLWithPath: first).lastPathComponent
            }
            return item.displayDescription()
        case .color:
            return item.colorValue?.hexString ?? item.searchText
        case .url:
            return item.searchText
        case .code:
            let text = item.listText
            return String(text.prefix(200)).replacingOccurrences(of: "\n", with: " ")
        default:
            let text = item.listText
            return String(text.prefix(200)).replacingOccurrences(of: "\n", with: " ")
        }
    }

    private var imagePathCount: Int {
        guard item.itemType == .image, item.pasteboardType == .fileURL else { return 0 }
        return item.normalizedFilePaths.count
    }

    private var hasMultipleImages: Bool {
        imagePathCount > 1
    }

    private var verticalMultiImageCountText: String {
        String.localizedStringWithFormat(String(localized: "共 %lld 张"), Int64(imagePathCount))
    }

    private var trailingInfo: some View {
        VStack(alignment: .trailing, spacing: 2) {
            rowDate

            if hasMultipleImages {
                Text(verticalMultiImageCountText)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            if let selectionNumber {
                SelectionBadgeView(number: selectionNumber, ring: .clear)
            } else {
                Image(systemName: item.itemType.icon)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .snappy(duration: 0.18, extraBounce: 0), value: selectionNumber)
    }

    private var titleEditor: some View {
        InlineTitleEditorField(
            text: $titleDraft,
            isFocused: $titleFieldFocused,
            placeholder: String(localized: "输入标题"),
            fontSize: 13,
            alignment: .left,
            onSubmit: commitTitleEdit,
            onCancel: cancelTitleEdit
        )
        .onChange(of: titleDraft) { _, newValue in
            sanitizeTitleDraft(newValue)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Const.elementBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Const.adaptiveGray(0.35, darkOpacity: 0.5), lineWidth: 0.6)
        )
    }

    // MARK: - Async Loading

    @MainActor
    private func loadThumbnailIfNeeded(maxPixelSize: Int) async {
        let currentItem = item
        let identity = ObjectIdentifier(currentItem)
        if let imageThumbnail, imageThumbnail.item == identity,
           imageThumbnail.maxPixelSize >= maxPixelSize { return }

        let cacheKey: ClipItemCardCache.SavedPreviewKey?
        if let bytes = currentItem.previewData, let generation = currentItem.plaintextPreviewStorageGeneration,
           ClipItemCardCache.canReusePlaintextPreview(storageGeneration: generation) {
            let key = ClipItemCardCache.SavedPreviewKey(uniqueId: currentItem.uniqueId, storageGeneration: generation,
                                                        maxPixelSize: maxPixelSize, bytes: bytes)
            if let cached = ClipItemCardCache.thumbnailCache.object(forKey: key) {
                guard !Task.isCancelled else { return }
                imageThumbnail = (identity, maxPixelSize, cached)
                return
            }
            cacheKey = key
        } else {
            cacheKey = nil
        }

        let gate = ClipItemThumbnailDecodeGate.shared
        guard await gate.acquire() else { return }
        defer { Task { await gate.release() } }
        guard !Task.isCancelled else { return }

        // A running ImageIO decode must finish before the shared permit is released.
        let thumbnail = await currentItem.loadHistoryImageThumbnail(maxPixelSize: maxPixelSize)
        guard !Task.isCancelled, let thumbnail else { return }
        if let cacheKey, thumbnail.isPreferredSavedPreview,
           ClipItemCardCache.canReusePlaintextPreview(storageGeneration: cacheKey.storageGeneration) {
            let image = thumbnail.image
            ClipItemCardCache.thumbnailCache.setObject(image, forKey: cacheKey,
                                                        cost: image.bytesPerRow * image.height + cacheKey.bytes.count)
        }
        imageThumbnail = (identity, maxPixelSize, thumbnail.image)
    }

    private func loadImageDimensionsIfNeeded(notBefore deadline: ContinuousClock.Instant) async {
        let currentItem = item
        let identity = ObjectIdentifier(currentItem)
        guard !Task.isCancelled, imageDimensions?.item != identity else { return }
        if currentItem.cachedHistoryImageDimensions == nil {
            do {
                // Avoid pulling originals for rows that only pass briefly through the viewport.
                try await Task.sleep(until: deadline, clock: .continuous)
            } catch { return }

            if currentItem.cachedHistoryImageDimensions == nil {
                let gate = ClipItemThumbnailDecodeGate.shared
                guard await gate.acquire() else { return }
                defer { Task { await gate.release() } }
                guard !Task.isCancelled else { return }
                _ = await currentItem.loadHistoryImageDimensions()
            }
        }
        guard !Task.isCancelled, let size = currentItem.cachedHistoryImageDimensions else { return }
        imageDimensions = (identity, "\(Int(size.width)) × \(Int(size.height))")
    }

    private func loadFaviconIfNeeded() async {
        guard DeckUserDefaults.enableLinkPreview, item.itemType == .url, let url = item.url else { return }
        let metadata = await LinkMetadataService.shared.metadata(for: url, includeImage: false)
        if let favicon = metadata.favicon {
            faviconImage = favicon
        }
    }

    // MARK: - Title Editing (shared logic)

    private func startTitleEditing() {
        titleDraft = item.displayTitle ?? ""
        isEditingTitle = true
        vm.isEditingItemTitle = true
        DispatchQueue.main.async {
            titleFieldFocused = true
        }
    }

    private func commitTitleEdit() {
        let normalized = ClipboardItem.normalizedCustomTitle(titleDraft)
        titleDraft = normalized ?? ""
        isEditingTitle = false
        vm.isEditingItemTitle = false

        item.customTitle = normalized
        if let itemId = item.id {
            DeckDataStore.shared.updateItemCustomTitle(itemId: itemId, customTitle: normalized)
        }
    }

    private func cancelTitleEdit() {
        titleDraft = item.displayTitle ?? ""
        isEditingTitle = false
        vm.isEditingItemTitle = false
    }

    private func sanitizeTitleDraft(_ value: String) {
        let cleaned = value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        if cleaned != value {
            titleDraft = cleaned
        }
    }

    private func createDragItemProvider() -> NSItemProvider {
        MainWindowController.shared.beginClipItemDragWindowLevelRelaxation()
        // One item is dragged, so the selection becomes that item.
        if !vm.markedItemIDs.isEmpty { vm.markedItemIDs = [] }
        return item.dragItemProvider()
    }

    // MARK: - Context Menu (shared with ClipItemCardView)

    @ViewBuilder
    private func contextMenuContent(hasOCRText: Bool) -> some View {
        Button {
            vm.pasteSelection(around: item)
        } label: {
            Label(vm.pasteTitle, systemImage: "doc.on.clipboard")
        }

        if item.pasteboardType.isText() {
            Button {
                vm.pasteSelection(around: item, asPlainText: true)
            } label: {
                Label("以纯文本粘贴", systemImage: "text.alignleft")
            }
        }

        Button {
            vm.copySelection(around: item)
        } label: {
            Label("复制", systemImage: "doc.on.doc")
        }

        Button {
            startTitleEditing()
        } label: {
            Label(String(localized: "重命名"), systemImage: "pencil")
        }

        if hasOCRText {
            Button {
                vm.pasteItem(item, asPlainText: true)
            } label: {
                Label(ClipItemContextMenuText.pasteOCRText, systemImage: "text.insert")
            }

            Button {
                guard let ocrText = item.ocrTextForImage else { return }
                copyOCRTextToClipboard(ocrText)
            } label: {
                Label(String(localized: "复制图片OCR文本"), systemImage: "text.viewfinder")
            }
        }

        if let url = item.url {
            Button {
                openURLFromPanel(url)
            } label: {
                Label(String(localized: "在默认浏览器中打开"), systemImage: "safari")
            }

            if QRCodeViewModel.shouldOfferQRCode(for: url) {
                Button {
                    QRCodeWindowController.shared.show(url: url, relativeTo: MainWindowController.shared.window)
                } label: {
                    Label(String(localized: "显示二维码"), systemImage: "qrcode")
                }
            }
        }

        ClipItemEditActions(item: item)

        let isImportant = item.tagId == DeckTag.importantTagId
        Button {
            if let itemId = item.id {
                let targetTagId = isImportant ? -1 : DeckTag.importantTagId
                DeckDataStore.shared.updateItemTag(itemId: itemId, tagId: targetTagId)
            }
        } label: {
            Label(
                isImportant ? String(localized: "取消重要") : String(localized: "标记为重要"),
                systemImage: isImportant ? "pin.slash" : "pin.fill"
            )
        }

        let isTemporary = item.isTemporary
        Button {
            if let itemId = item.id {
                DeckDataStore.shared.updateItemTemporary(itemId: itemId, isTemporary: !isTemporary)
            }
        } label: {
            Label(
                isTemporary ? String(localized: "取消临时") : String(localized: "标记为临时"),
                systemImage: isTemporary ? "timer" : "timer"
            )
        }

        Divider()

        let userTags = vm.tags.filter { !$0.isSystem }
        if !userTags.isEmpty {
            Menu {
                ForEach(userTags) { tag in
                    Button {
                        if let itemId = item.id {
                            DeckDataStore.shared.updateItemTag(itemId: itemId, tagId: tag.id)
                        }
                    } label: {
                        HStack {
                            Circle()
                                .fill(tag.color)
                                .frame(width: 8, height: 8)
                            Text(tag.name)
                        }
                    }
                }

                Divider()

                Button {
                    if let itemId = item.id {
                        DeckDataStore.shared.updateItemTag(itemId: itemId, tagId: -1)
                    }
                } label: {
                    Label("移出分组", systemImage: "xmark")
                }
            } label: {
                Label("添加到分组", systemImage: "folder.badge.plus")
            }
        }

        let templateLibraries = TemplateLibraryService.libraryMenuSnapshot()
        if !templateLibraries.isEmpty {
            Menu {
                ForEach(templateLibraries) { library in
                    Button {
                        TemplateLibraryService.shared.addItem(item, to: library)
                    } label: {
                        HStack {
                            Circle()
                                .fill(library.color)
                                .frame(width: 8, height: 8)
                            Text(library.name)
                        }
                    }
                }
            } label: {
                Label(NSLocalizedString("添加到模版库", comment: "Add to Template Library"), systemImage: "tray.and.arrow.down")
            }
        }

        Divider()

        if item.pasteboardType.isText() {
            Menu {
                ForEach(TransformType.allCases) { transform in
                    Button {
                        pasteWithTransform(transform)
                    } label: {
                        Label(NSLocalizedString(transform.rawValue, comment: "Transform type"), systemImage: transform.icon)
                    }
                }

                let plugins = ScriptPluginService.shared.pluginsSnapshot()
                if !plugins.isEmpty {
                    Divider()
                    ForEach(plugins) { plugin in
                        Button {
                            pasteWithScriptPlugin(plugin)
                        } label: {
                            Label(plugin.displayName, systemImage: plugin.displayIcon)
                        }
                    }
                }
            } label: {
                Label("转换后粘贴", systemImage: "wand.and.stars")
            }
        }

        if item.itemType == .text || item.itemType == .code || item.itemType == .richText {
            Menu {
                Button {
                    stegoEncodeToImage()
                } label: {
                    Label(String(localized: "隐写到图片..."), systemImage: "photo")
                }
                Button {
                    stegoEncodeToText()
                } label: {
                    Label(String(localized: "隐写为文本"), systemImage: "text.badge.plus")
                }
            } label: {
                Label(String(localized: "隐写"), systemImage: "lock.doc")
            }
        }

        if item.itemType == .image || item.itemType == .text || item.itemType == .code || item.itemType == .richText {
            Button {
                stegoDecodeFromItem()
            } label: {
                Label(String(localized: "解密隐写"), systemImage: "lock.open")
            }
        }

        if DeckUserDefaults.lanSharingEnabled {
            let multipeerPeers = MultipeerService.shared.connectedPeersMenuSnapshot()
            let directPeers = DirectConnectService.shared.connectedManualPeersMenuSnapshot()
            let hasMultipeerPeers = !multipeerPeers.isEmpty
            let hasDirectPeers = !directPeers.isEmpty

            Divider()

            Menu {
                if hasMultipeerPeers {
                    ForEach(multipeerPeers) { peer in
                        Button {
                            Task { await MultipeerService.shared.sendItem(item, to: peer) }
                        } label: {
                            Label(peer.displayName, systemImage: peer.isSecurityModeEnabled ? "lock.desktopcomputer" : "desktopcomputer")
                        }
                    }
                }
                if hasDirectPeers {
                    if hasMultipeerPeers { Divider() }
                    ForEach(directPeers) { peer in
                        Button {
                            Task { _ = await DirectConnectService.shared.sendItem(item, to: peer) }
                        } label: {
                            Label(peer.displayName, systemImage: "network")
                        }
                    }
                }
                if !hasMultipeerPeers && !hasDirectPeers {
                    Text("暂无可用设备").foregroundStyle(.secondary)
                    Divider()
                    Button {
                        SettingsWindowController.shared.showWindow(selecting: .lanSharing)
                    } label: {
                        Label("前往设置添加设备", systemImage: "gear")
                    }
                }
            } label: {
                Label("发送给", systemImage: "paperplane")
            }
        }

        Menu {
            ForEach(Array(SystemSharingService.cachedServices.enumerated()), id: \.offset) { _, service in
                Button {
                    SystemSharingService.performShare(for: item, service: service)
                    MainWindowController.shared.dismissPanelAndRestoreFocus()
                } label: {
                    Label {
                        Text(service.title)
                    } icon: {
                        Image(nsImage: service.image)
                    }
                }
            }
        } label: {
            Label(String(localized: "系统分享"), systemImage: "square.and.arrow.up")
        }

        if canAskAI(hasOCRText: hasOCRText) {
            Divider()
            Button {
                AIChatWindowController.shared.showForClipboardItem(item)
            } label: {
                Label("询问 AI", systemImage: "sparkles")
            }
        }

        Divider()

        Button(role: .destructive) {
            onDelete?()
        } label: {
            Label("删除", systemImage: "trash")
        }

        Divider()

        Button {
            showPreview.toggle()
        } label: {
            Label("预览", systemImage: "eye")
        }
    }

    // MARK: - Actions (shared with ClipItemCardView)

    private func pasteWithTransform(_ type: TransformType) {
        guard let transformed = TextTransformer.shared.transform(item.searchText, type: type) else {
            vm.pasteItem(item)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(transformed, forType: .string)
        MainWindowController.shared.returnToPreviousApp {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                ClipboardService.shared.simulatePaste()
                vm.consumeTemporaryItemIfNeeded(item)
            }
        }
    }

    private func pasteWithScriptPlugin(_ plugin: ScriptPlugin) {
        let pluginId = plugin.id
        let input = item.searchText

        Task { @MainActor in
            let result = await ScriptPluginService.shared.executeTransformAsync(
                pluginId: pluginId,
                input: input
            )

            guard result.success, let output = result.output else {
                vm.pasteItem(item)
                return
            }

            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(output, forType: .string)
            MainWindowController.shared.returnToPreviousApp {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    ClipboardService.shared.simulatePaste()
                    vm.consumeTemporaryItemIfNeeded(item)
                }
            }
        }
    }

    private func openURLFromPanel(_ url: URL) {
        MainWindowController.shared.closeUnlessPinned {
            NSWorkspace.shared.open(url)
        }
    }

    private func copyOCRTextToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func stegoEncodeToImage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let imageData = try? Data(contentsOf: url) else {
            showStegoAlert(
                title: String(localized: "无法读取图片"),
                message: String(localized: "请选择可用的图片文件。")
            )
            return
        }

        guard let stegoData = SteganographyService.shared.encode(text: item.searchText, into: imageData) else {
            showStegoAlert(
                title: String(localized: "隐写失败"),
                message: String(localized: "图片容量不足或加密失败。")
            )
            return
        }

        let timestamp = Int64(Date().timeIntervalSince1970)
        let newItem = ClipboardItem(
            pasteboardType: .png,
            data: stegoData,
            previewData: nil,
            timestamp: timestamp,
            appPath: Bundle.main.bundlePath,
            appName: "Deck",
            searchText: "",
            contentLength: stegoData.count,
            tagId: -1
        )
        vm.storeAndCopy(newItem)
    }

    private func stegoEncodeToText() {
        guard let encoded = SteganographyService.shared.encode(text: item.searchText, asZeroWidthWithCover: nil) else {
            showStegoAlert(
                title: String(localized: "隐写失败"),
                message: String(localized: "加密失败或内容为空。")
            )
            return
        }
        let newItem = makeTextItem(from: encoded)
        vm.storeAndCopy(newItem)
    }

    private func stegoDecodeFromItem() {
        guard let decoded = SteganographyService.shared.decodeIfPossible(from: item) else {
            showStegoAlert(
                title: String(localized: "未检测到隐写内容"),
                message: String(localized: "请确认载体未被压缩或密钥一致。")
            )
            return
        }
        let newItem = makeTextItem(from: decoded)
        vm.storeAndCopy(newItem)
    }

    private func makeTextItem(from text: String) -> ClipboardItem {
        let attributed = NSAttributedString(string: text)
        let previewAttr = attributed.length > 250
            ? attributed.attributedSubstring(from: NSMakeRange(0, 250))
            : attributed
        let previewData = previewAttr.toData(with: .string)

        return ClipboardItem(
            pasteboardType: .string,
            data: text.data(using: .utf8) ?? Data(),
            previewData: previewData,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: Bundle.main.bundlePath,
            appName: "Deck",
            searchText: text,
            contentLength: attributed.length,
            tagId: -1
        )
    }

    private func showStegoAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "好"))
        alert.runModal()
    }
}
