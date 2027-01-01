// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import PDFKit

/// Whether the pages below the bars are dark. They are most often white, whatever the look of the app. Nil
/// where the content has the look of the app.
struct PreviewBarLook: Equatable {
    var top: Bool?
    var bottom: Bool?
}

/// Follows what lies below the bars and the scroll bar of a PDF, from small pictures of its pages.
@MainActor
final class PDFPageLook {
    /// Enough to tell light from dark.
    private nonisolated static let pictureSize = CGSize(width: 96, height: 96)

    private var pictures: [ObjectIdentifier: CGImage] = [:]
    private var loading: Set<ObjectIdentifier> = []
    private var look = PreviewBarLook()
    private var isScrollerDark: Bool?
    private var observer: NSObjectProtocol?
    private var onChange: (PreviewBarLook) -> Void = { _ in }

    /// Reads the first page before it shows, so the bars have the right look from the start.
    nonisolated static func picture(of page: PDFPage) -> CGImage? {
        page.thumbnail(of: pictureSize, for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    func start(_ view: PDFView, firstPage: CGImage?, onChange: @escaping (PreviewBarLook) -> Void) {
        self.onChange = onChange
        if let firstPage, let page = view.document?.page(at: 0) { pictures[ObjectIdentifier(page)] = firstPage }
        guard let clip = view.documentView?.enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { [weak self, weak view] _ in
            MainActor.assumeIsolated {
                if let self, let view { self.update(view) }
            }
        }
        update(view)
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        pictures = [:]
    }

    private func update(_ view: PDFView) {
        let bounds = view.bounds
        guard bounds.width > 0, let scrollView = view.documentView?.enclosingScrollView else { return }
        var pages: [(image: CGImage, frame: CGRect)] = []
        for page in view.visiblePages {
            guard let image = pictures[ObjectIdentifier(page)] else {
                load(page, in: view)
                continue
            }
            let frame = view.convert(page.bounds(for: .cropBox), from: page)
            pages.append((image, CGRect(x: frame.minX, y: view.isFlipped ? frame.minY : bounds.height - frame.maxY, width: frame.width, height: frame.height)))
        }
        guard !pages.isEmpty else { return }

        let gap = view.backgroundColor.usingColorSpace(.genericGray)?.whiteComponent ?? 1
        func isDark(_ area: CGRect, now: Bool?) -> Bool? {
            guard let brightness = PictureBrightness.average(in: area, of: pages, over: gap) else { return nil }
            return BackdropAppearanceClassifier.resolveDark(mode: .system, currentDark: now, systemDark: false, luma: brightness)
        }
        let insets = scrollView.contentInsets
        let next = PreviewBarLook(
            top: isDark(CGRect(x: 0, y: 0, width: bounds.width, height: insets.top), now: look.top),
            bottom: isDark(CGRect(x: 0, y: bounds.height - insets.bottom, width: bounds.width, height: insets.bottom), now: look.bottom)
        )
        let thickness = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)
        isScrollerDark = isDark(CGRect(x: bounds.width - thickness, y: 0, width: thickness, height: bounds.height), now: isScrollerDark)
        if let isScrollerDark { scrollView.scrollerKnobStyle = isScrollerDark ? .light : .dark }
        if next != look {
            look = next
            // The view may be in the middle of an update.
            Task { onChange(next) }
        }
    }

    private func load(_ page: PDFPage, in view: PDFView) {
        let id = ObjectIdentifier(page)
        guard loading.insert(id).inserted else { return }
        let page = UncheckedSendable(page)
        Task { [weak self, weak view] in
            let picture = await Task.detached(priority: .userInitiated) { UncheckedSendable(Self.picture(of: page.value)) }.value.value
            guard let self, let view, self.observer != nil else { return }
            self.pictures[id] = picture
            self.loading.remove(id)
            if picture != nil { self.update(view) }
        }
    }
}
