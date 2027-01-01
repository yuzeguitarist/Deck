// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Pure viewport-fill and automatic-paging policy shared by horizontal and vertical history strips.
/// Guarantees that compact rows on tall displays never stall with an unscrollable under-filled page.
enum HistoryViewportPagingPolicy {
    /// The page beyond an end of the list is read when fewer items than this are left before it.
    static let prefetchMargin = 5

    /// The origins that show the whole item are between its end minus a viewport and its start.
    /// Clamp to that interval, preferring the leading edge for an oversized item.
    static func origin(revealing item: ClosedRange<CGFloat>, in viewport: ClosedRange<CGFloat>) -> CGFloat {
        let extent = viewport.upperBound - viewport.lowerBound
        return min(item.lowerBound, max(viewport.lowerBound, item.upperBound - extent))
    }

    /// A list opens at its start. When the start is not loaded, or the item is beyond the viewport there, the item is
    /// shown in the middle, with what is before and after it. That is a whole point, which no screen has to round.
    static func origin(openingAt item: ClosedRange<CGFloat>, in extent: CGFloat, of content: CGFloat, hasNewer: Bool) -> CGFloat {
        !hasNewer && item.upperBound <= extent ? 0 : min((item.lowerBound + item.upperBound - extent) / 2, content - extent).rounded(.down)
    }

    struct InitialPageMetrics: Equatable, Sendable {
        let viewportExtent: Double
        let itemPitch: Double
        let insetOverhead: Double
        let minPageSize: Int
        let maxPageSize: Int
        let overscanItems: Int
        let prefetchMargin: Int

        init(
            viewportExtent: Double,
            itemPitch: Double,
            insetOverhead: Double,
            minPageSize: Int = 24,
            maxPageSize: Int = 96,
            overscanItems: Int = 6,
            prefetchMargin: Int = HistoryViewportPagingPolicy.prefetchMargin
        ) {
            self.viewportExtent = viewportExtent
            self.itemPitch = itemPitch
            self.insetOverhead = insetOverhead
            self.minPageSize = minPageSize
            self.maxPageSize = maxPageSize
            self.overscanItems = overscanItems
            self.prefetchMargin = prefetchMargin
        }
    }

    struct PagingSnapshot: Equatable, Sendable {
        let isPanelActive: Bool
        let isLoading: Bool
        let hasMoreData: Bool
        let publication: UInt64
        let pagingReadyPublication: UInt64?
        let itemCount: Int
        let visibleRange: ClosedRange<Int>?
        let contentExtent: Double
        let viewportExtent: Double
        let prefetchMargin: Int

        init(
            isPanelActive: Bool,
            isLoading: Bool,
            hasMoreData: Bool,
            publication: UInt64,
            pagingReadyPublication: UInt64?,
            itemCount: Int,
            visibleRange: ClosedRange<Int>?,
            contentExtent: Double,
            viewportExtent: Double,
            prefetchMargin: Int = HistoryViewportPagingPolicy.prefetchMargin
        ) {
            self.isPanelActive = isPanelActive
            self.isLoading = isLoading
            self.hasMoreData = hasMoreData
            self.publication = publication
            self.pagingReadyPublication = pagingReadyPublication
            self.itemCount = itemCount
            self.visibleRange = visibleRange
            self.contentExtent = contentExtent
            self.viewportExtent = viewportExtent
            self.prefetchMargin = prefetchMargin
        }
    }

    enum Decision: Equatable, Sendable {
        case none
        case deferUntilActiveOrIdle(publication: UInt64)
        case loadNextPage
    }

    /// Computes how many items to load on initial presentation so the viewport is filled and scrollable.
    static func adaptiveInitialPageSize(for metrics: InitialPageMetrics) -> Int {
        let lowerBound = max(1, metrics.minPageSize)
        let upperBound = max(lowerBound, metrics.maxPageSize)
        guard metrics.itemPitch > 0, metrics.viewportExtent > metrics.insetOverhead else {
            return lowerBound
        }
        let usableExtent = metrics.viewportExtent - metrics.insetOverhead
        let visibleSlots = Int(ceil(usableExtent / metrics.itemPitch))
        let desired = visibleSlots + max(1, metrics.overscanItems) + max(0, metrics.prefetchMargin)
        return min(upperBound, max(lowerBound, desired))
    }

    /// Whether the currently laid-out content fails to strictly overflow the viewport (preventing scroll).
    static func isViewportUnderfilled(contentExtent: Double, viewportExtent: Double) -> Bool {
        viewportExtent > 0 && contentExtent <= viewportExtent
    }

    /// Whether an item at `index` is within the automatic prefetch window near the list tail.
    static func shouldLoadMore(at index: Int, itemCount: Int, hasMoreData: Bool, prefetchMargin: Int = HistoryViewportPagingPolicy.prefetchMargin) -> Bool {
        guard hasMoreData, index >= 0, index < itemCount else {
            return false
        }
        let margin = max(1, prefetchMargin)
        return index >= itemCount - margin
    }

    /// Whether the first viewport observation unlocks automatic paging for the active search publication.
    static func shouldUnlockPaging(
        visibleRange: ClosedRange<Int>?,
        opening: Int = 0,
        itemCount: Int,
        contentExtent: Double,
        viewportExtent: Double
    ) -> Bool {
        guard itemCount > 0 else { return false }
        if visibleRange?.contains(opening) == true {
            return true
        }
        return isViewportUnderfilled(contentExtent: contentExtent, viewportExtent: viewportExtent)
    }

    /// Decides whether to trigger or defer `loadNextPage()` from the current viewport and store state.
    static func evaluateAutomaticPaging(_ snapshot: PagingSnapshot) -> Decision {
        guard snapshot.hasMoreData,
              snapshot.itemCount > 0,
              snapshot.pagingReadyPublication == snapshot.publication else {
            return .none
        }
        let underfilled = isViewportUnderfilled(
            contentExtent: snapshot.contentExtent,
            viewportExtent: snapshot.viewportExtent
        )
        let nearEnd: Bool
        if let range = snapshot.visibleRange {
            nearEnd = shouldLoadMore(
                at: range.upperBound,
                itemCount: snapshot.itemCount,
                hasMoreData: true,
                prefetchMargin: snapshot.prefetchMargin
            )
        } else {
            nearEnd = false
        }
        guard underfilled || nearEnd else {
            return .none
        }
        if !snapshot.isPanelActive || snapshot.isLoading {
            return .deferUntilActiveOrIdle(publication: snapshot.publication)
        }
        return .loadNextPage
    }

    /// Whether a strip layout or data update must re-deliver visibility even if the index range did not change.
    static func shouldDeliverVisibilityUpdate(
        appearedCount: Int,
        visibleRangeChanged: Bool,
        itemCountChanged: Bool,
        contentExtent: Double,
        viewportExtent: Double
    ) -> Bool {
        if appearedCount > 0 || visibleRangeChanged || itemCountChanged {
            return true
        }
        return isViewportUnderfilled(contentExtent: contentExtent, viewportExtent: viewportExtent)
    }
}
