// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("HistoryViewportPagingPolicy Unit & Property Tests")
struct HistoryViewportPagingTests {
    /// Enumerate every pair of nonempty intervals on a half-point grid, including negative origins.
    static func checkReveals(radius: Int) -> Int {
        let intervals = (-radius..<radius).flatMap { lo in
            ((lo + 1)...radius).map { hi in CGFloat(lo) / 2 ... CGFloat(hi) / 2 }
        }
        for item in intervals {
            for viewport in intervals {
                let old = viewport.lowerBound
                let extent = viewport.upperBound - old
                let start = HistoryViewportPagingPolicy.origin(revealing: item, in: viewport)
                // Fit the whole item if possible, otherwise show its leading end.
                // Every nonzero move must be necessary, with one edge exactly touching.
                let end = min(item.upperBound, item.lowerBound + extent)
                guard start <= item.lowerBound, start + extent >= end,
                      start >= old || start == item.lowerBound, start <= old || start + extent == end else {
                    Issue.record("Revealing \(item) in \(viewport) moved the viewport to \(start)")
                    return 0
                }
            }
        }
        return intervals.count * intervals.count
    }

    @Test("An edit reveals the focused slot with the smallest possible scroll")
    func minimalReveal() {
        #expect(Self.checkReveals(radius: 24) == 1_382_976)
    }

    private struct SeededRNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
        mutating func int(in range: ClosedRange<Int>) -> Int {
            let span = UInt64(range.upperBound - range.lowerBound + 1)
            return range.lowerBound + Int(next() % span)
        }
        mutating func bool() -> Bool { (next() & 1) == 1 }
    }

    // MARK: - Split Unit Tests: Adaptive Initial Page Size

    /// Reproduces the user's exact sidebar compact-mode bug: a 1200pt tall sidebar with 35pt compact
    /// rows (34pt height + 1pt spacing) and 150pt top/bottom insets needs 30 visible rows, so a
    /// hardcoded 24-row initial page leaves empty space at the bottom and cannot scroll.
    @Test func compactSidebarAdaptivePageSizeStrictlyOverflowsTallViewport() {
        let metrics = HistoryViewportPagingPolicy.InitialPageMetrics(
            viewportExtent: 1200,
            itemPitch: 35,
            insetOverhead: 150,
            minPageSize: 24,
            maxPageSize: 96,
            overscanItems: 6,
            prefetchMargin: 5
        )
        let pageSize = HistoryViewportPagingPolicy.adaptiveInitialPageSize(for: metrics)
        // ceil((1200 - 150) / 35) = 30; + 6 overscan + 5 prefetch = 41
        #expect(pageSize == 41)
        #expect(Double(pageSize) * metrics.itemPitch + metrics.insetOverhead > metrics.viewportExtent)
    }

    @Test func adaptiveInitialPageSizeRespectsLowerAndUpperBoundsAndInvalidMetrics() {
        // Non-positive pitch falls back to clamped lowerBound.
        #expect(
            HistoryViewportPagingPolicy.adaptiveInitialPageSize(
                for: .init(viewportExtent: 1200, itemPitch: 0, insetOverhead: 100, minPageSize: 24, maxPageSize: 96)
            ) == 24
        )
        #expect(
            HistoryViewportPagingPolicy.adaptiveInitialPageSize(
                for: .init(viewportExtent: 1200, itemPitch: -10, insetOverhead: 100, minPageSize: 24, maxPageSize: 96)
            ) == 24
        )
        // Viewport <= insetOverhead falls back to lowerBound (even when equal and lowerBound < overscan + margin).
        #expect(
            HistoryViewportPagingPolicy.adaptiveInitialPageSize(
                for: .init(
                    viewportExtent: 150,
                    itemPitch: 35,
                    insetOverhead: 150,
                    minPageSize: 2,
                    maxPageSize: 96,
                    overscanItems: 6,
                    prefetchMargin: 5
                )
            ) == 2
        )
        // Non-positive minPageSize clamps to at least 1, and maxPageSize < minPageSize clamps to lowerBound.
        #expect(
            HistoryViewportPagingPolicy.adaptiveInitialPageSize(
                for: .init(viewportExtent: 50, itemPitch: 35, insetOverhead: 100, minPageSize: 0, maxPageSize: 0)
            ) == 1
        )
        #expect(
            HistoryViewportPagingPolicy.adaptiveInitialPageSize(
                for: .init(viewportExtent: 5000, itemPitch: 10, insetOverhead: 0, minPageSize: 30, maxPageSize: 20)
            ) == 30
        )
        // Ultra-tall 8K display clamps to maxPageSize to keep initial RAM/SQLite cost bounded.
        #expect(
            HistoryViewportPagingPolicy.adaptiveInitialPageSize(
                for: .init(viewportExtent: 6000, itemPitch: 35, insetOverhead: 100, minPageSize: 24, maxPageSize: 96)
            ) == 96
        )
        // Negative/zero overscan clamps overscan to 1 and negative prefetchMargin clamps to 0.
        #expect(
            HistoryViewportPagingPolicy.adaptiveInitialPageSize(
                for: .init(
                    viewportExtent: 400,
                    itemPitch: 20,
                    insetOverhead: 0,
                    minPageSize: 10,
                    maxPageSize: 100,
                    overscanItems: 0,
                    prefetchMargin: -3
                )
            ) == 21
        )
        // Non-integer quotient uses ceiling so partial bottom row still counts.
        #expect(
            HistoryViewportPagingPolicy.adaptiveInitialPageSize(
                for: .init(
                    viewportExtent: 401,
                    itemPitch: 20,
                    insetOverhead: 0,
                    minPageSize: 10,
                    maxPageSize: 100,
                    overscanItems: 1,
                    prefetchMargin: 0
                )
            ) == 22
        )
    }

    // MARK: - Split Unit Tests: Viewport Underfill, Prefetch, and Unlock Boundaries

    @Test func viewportUnderfillBoundaryConditions() {
        #expect(HistoryViewportPagingPolicy.isViewportUnderfilled(contentExtent: 900, viewportExtent: 1000) == true)
        #expect(HistoryViewportPagingPolicy.isViewportUnderfilled(contentExtent: 1000, viewportExtent: 1000) == true)
        #expect(HistoryViewportPagingPolicy.isViewportUnderfilled(contentExtent: 1001, viewportExtent: 1000) == false)
        #expect(HistoryViewportPagingPolicy.isViewportUnderfilled(contentExtent: 0, viewportExtent: 0) == false)
        #expect(HistoryViewportPagingPolicy.isViewportUnderfilled(contentExtent: -10, viewportExtent: -1) == false)
    }

    @Test func shouldLoadMoreExactBoundaryChecks() {
        #expect(HistoryViewportPagingPolicy.shouldLoadMore(at: 0, itemCount: 1, hasMoreData: true, prefetchMargin: 5) == true)
        #expect(HistoryViewportPagingPolicy.shouldLoadMore(at: 19, itemCount: 24, hasMoreData: true, prefetchMargin: 5) == true)
        #expect(HistoryViewportPagingPolicy.shouldLoadMore(at: 18, itemCount: 24, hasMoreData: true, prefetchMargin: 5) == false)
        #expect(HistoryViewportPagingPolicy.shouldLoadMore(at: 23, itemCount: 24, hasMoreData: true, prefetchMargin: 0) == true)
        #expect(HistoryViewportPagingPolicy.shouldLoadMore(at: 22, itemCount: 24, hasMoreData: true, prefetchMargin: 0) == false)
        #expect(HistoryViewportPagingPolicy.shouldLoadMore(at: 24, itemCount: 24, hasMoreData: true, prefetchMargin: 5) == false)
        #expect(HistoryViewportPagingPolicy.shouldLoadMore(at: -1, itemCount: 24, hasMoreData: true, prefetchMargin: 5) == false)
        #expect(HistoryViewportPagingPolicy.shouldLoadMore(at: 0, itemCount: 0, hasMoreData: true, prefetchMargin: 5) == false)
        #expect(HistoryViewportPagingPolicy.shouldLoadMore(at: 23, itemCount: 24, hasMoreData: false, prefetchMargin: 5) == false)
    }

    /// The list stays at its start as long as the newest item is in sight there. Otherwise that item is in the middle.
    @Test func opensAtItsStartOrWithTheNewestItemInTheMiddle() {
        #expect(HistoryViewportPagingPolicy.origin(openingAt: 0...200, in: 1000, of: 9000, hasNewer: false) == 0)
        #expect(HistoryViewportPagingPolicy.origin(openingAt: 800...1000, in: 1000, of: 9000, hasNewer: false) == 0)
        #expect(HistoryViewportPagingPolicy.origin(openingAt: 801...1001, in: 1000, of: 9000, hasNewer: false) == 401)
        #expect(HistoryViewportPagingPolicy.origin(openingAt: 5000...5200, in: 1000, of: 9000, hasNewer: false) == 4600)
        #expect(HistoryViewportPagingPolicy.origin(openingAt: 5000...5200, in: 1000, of: 5300, hasNewer: false) == 4300)
        // Nobody knows the start yet, so the item does not move when the page before is there.
        #expect(HistoryViewportPagingPolicy.origin(openingAt: 800...1000, in: 1000, of: 9000, hasNewer: true) == 400)
    }

    @Test func opensAtAWholePointWithTheNewestItemInSight() {
        // In the middle at 1933.5 and 4506.1, and at the end of the list at 1586.5 and 1869.
        let lists: [(place: CGFloat, pitch: CGFloat, extent: CGFloat, behind: CGFloat, wanted: CGFloat)] = [
            (30, 76, 769, 9, 1933), (24, 213.3, 1439.5, 3, 4506), (30, 76, 769.5, 0, 1586), (80, 35, 1001, 1, 1869),
        ]
        for (place, pitch, extent, behind, wanted) in lists {
            let item = place * pitch...(place + 1) * pitch, content = (place + 1 + behind) * pitch
            let origin = HistoryViewportPagingPolicy.origin(openingAt: item, in: extent, of: content, hasNewer: false)
            #expect(origin == wanted)
            #expect(origin <= item.lowerBound && item.upperBound < origin + extent + 1)
        }
    }

    @Test func pagingUnlocksWhereTheListOpens() {
        #expect(HistoryViewportPagingPolicy.shouldUnlockPaging(visibleRange: 0...6, opening: 24, itemCount: 48, contentExtent: 5000, viewportExtent: 800) == false)
        #expect(HistoryViewportPagingPolicy.shouldUnlockPaging(visibleRange: 21...27, opening: 24, itemCount: 48, contentExtent: 5000, viewportExtent: 800) == true)
    }

    @Test func shouldUnlockPagingHandlesFirstItemOrUnderfilledViewport() {
        #expect(HistoryViewportPagingPolicy.shouldUnlockPaging(visibleRange: 0...10, itemCount: 24, contentExtent: 2000, viewportExtent: 800) == true)
        #expect(HistoryViewportPagingPolicy.shouldUnlockPaging(visibleRange: 5...15, itemCount: 24, contentExtent: 2000, viewportExtent: 800) == false)
        #expect(HistoryViewportPagingPolicy.shouldUnlockPaging(visibleRange: nil, itemCount: 24, contentExtent: 700, viewportExtent: 1000) == true)
        #expect(HistoryViewportPagingPolicy.shouldUnlockPaging(visibleRange: nil, itemCount: 24, contentExtent: 1200, viewportExtent: 1000) == false)
        #expect(HistoryViewportPagingPolicy.shouldUnlockPaging(visibleRange: 0...0, itemCount: 0, contentExtent: 0, viewportExtent: 1000) == false)
    }

    // MARK: - Split Unit Tests: Presentation Deadlock & Compact Toggle Recovery

    /// Reproduces the exact presentation-animation deadlock:
    /// 1) During slide-in (`isPanelActive == false`), initial 24 compact rows under-fill the viewport -> `.deferUntilActiveOrIdle`.
    /// 2) The moment slide-in ends (`isPanelActive == true`), re-evaluation IMMEDIATELY returns `.loadNextPage`
    ///    even though `visibleRange` never changed from `0...23`!
    @Test func presentationAnimationDeferralWakesImmediatelyWhenPanelBecomesActive() {
        let duringAnimation = HistoryViewportPagingPolicy.PagingSnapshot(
            isPanelActive: false,
            isLoading: false,
            hasMoreData: true,
            publication: 7,
            pagingReadyPublication: 7,
            itemCount: 24,
            visibleRange: 0...23,
            contentExtent: 990,
            viewportExtent: 1200
        )
        #expect(HistoryViewportPagingPolicy.evaluateAutomaticPaging(duringAnimation) == .deferUntilActiveOrIdle(publication: 7))

        let afterAnimation = HistoryViewportPagingPolicy.PagingSnapshot(
            isPanelActive: true,
            isLoading: false,
            hasMoreData: true,
            publication: 7,
            pagingReadyPublication: 7,
            itemCount: 24,
            visibleRange: 0...23,
            contentExtent: 990,
            viewportExtent: 1200
        )
        #expect(HistoryViewportPagingPolicy.evaluateAutomaticPaging(afterAnimation) == .loadNextPage)
    }

    /// Reproduces sparse filter / ultra-tall viewport where finishing page 2 (`isLoading: true -> false`)
    /// still leaves the viewport under-filled: re-evaluation immediately requests page 3.
    @Test func loadingCompletionReevaluatesWhenViewportStillUnderfilled() {
        let whileLoading = HistoryViewportPagingPolicy.PagingSnapshot(
            isPanelActive: true,
            isLoading: true,
            hasMoreData: true,
            publication: 3,
            pagingReadyPublication: 3,
            itemCount: 28,
            visibleRange: nil,
            contentExtent: 1130,
            viewportExtent: 1400
        )
        #expect(HistoryViewportPagingPolicy.evaluateAutomaticPaging(whileLoading) == .deferUntilActiveOrIdle(publication: 3))

        let afterLoading = HistoryViewportPagingPolicy.PagingSnapshot(
            isPanelActive: true,
            isLoading: false,
            hasMoreData: true,
            publication: 3,
            pagingReadyPublication: 3,
            itemCount: 28,
            visibleRange: nil,
            contentExtent: 1130,
            viewportExtent: 1400
        )
        #expect(HistoryViewportPagingPolicy.evaluateAutomaticPaging(afterLoading) == .loadNextPage)
    }

    @Test func evaluateAutomaticPagingGatesStalePublicationEmptyListExhaustedAndNonNearEnd() {
        let base = HistoryViewportPagingPolicy.PagingSnapshot(
            isPanelActive: true,
            isLoading: false,
            hasMoreData: true,
            publication: 5,
            pagingReadyPublication: 5,
            itemCount: 50,
            visibleRange: 0...15,
            contentExtent: 2000,
            viewportExtent: 900,
            prefetchMargin: 5
        )
        // Filled viewport and far from tail -> none.
        #expect(HistoryViewportPagingPolicy.evaluateAutomaticPaging(base) == .none)

        // Near tail on filled viewport -> loadNextPage.
        let nearEnd = HistoryViewportPagingPolicy.PagingSnapshot(
            isPanelActive: true,
            isLoading: false,
            hasMoreData: true,
            publication: 5,
            pagingReadyPublication: 5,
            itemCount: 50,
            visibleRange: 30...45,
            contentExtent: 2000,
            viewportExtent: 900,
            prefetchMargin: 5
        )
        #expect(HistoryViewportPagingPolicy.evaluateAutomaticPaging(nearEnd) == .loadNextPage)

        // Mismatched publication -> none even when underfilled.
        let stalePub = HistoryViewportPagingPolicy.PagingSnapshot(
            isPanelActive: true,
            isLoading: false,
            hasMoreData: true,
            publication: 6,
            pagingReadyPublication: 5,
            itemCount: 10,
            visibleRange: 0...9,
            contentExtent: 350,
            viewportExtent: 1200
        )
        #expect(HistoryViewportPagingPolicy.evaluateAutomaticPaging(stalePub) == .none)

        // Empty list -> none.
        let empty = HistoryViewportPagingPolicy.PagingSnapshot(
            isPanelActive: true,
            isLoading: false,
            hasMoreData: true,
            publication: 5,
            pagingReadyPublication: 5,
            itemCount: 0,
            visibleRange: nil,
            contentExtent: 0,
            viewportExtent: 1200
        )
        #expect(HistoryViewportPagingPolicy.evaluateAutomaticPaging(empty) == .none)

        // Exhausted data -> none.
        let exhausted = HistoryViewportPagingPolicy.PagingSnapshot(
            isPanelActive: true,
            isLoading: false,
            hasMoreData: false,
            publication: 5,
            pagingReadyPublication: 5,
            itemCount: 10,
            visibleRange: 0...9,
            contentExtent: 350,
            viewportExtent: 1200
        )
        #expect(HistoryViewportPagingPolicy.evaluateAutomaticPaging(exhausted) == .none)
    }

    @Test func visibilityDeliveryNotSuppressedOnUnderfillOrCountChange() {
        #expect(
            HistoryViewportPagingPolicy.shouldDeliverVisibilityUpdate(
                appearedCount: 0,
                visibleRangeChanged: false,
                itemCountChanged: false,
                contentExtent: 900,
                viewportExtent: 1200
            ) == true
        )
        #expect(
            HistoryViewportPagingPolicy.shouldDeliverVisibilityUpdate(
                appearedCount: 0,
                visibleRangeChanged: false,
                itemCountChanged: true,
                contentExtent: 2000,
                viewportExtent: 1200
            ) == true
        )
        #expect(
            HistoryViewportPagingPolicy.shouldDeliverVisibilityUpdate(
                appearedCount: 1,
                visibleRangeChanged: false,
                itemCountChanged: false,
                contentExtent: 2000,
                viewportExtent: 1200
            ) == true
        )
        #expect(
            HistoryViewportPagingPolicy.shouldDeliverVisibilityUpdate(
                appearedCount: 0,
                visibleRangeChanged: true,
                itemCountChanged: false,
                contentExtent: 2000,
                viewportExtent: 1200
            ) == true
        )
        #expect(
            HistoryViewportPagingPolicy.shouldDeliverVisibilityUpdate(
                appearedCount: 0,
                visibleRangeChanged: false,
                itemCountChanged: false,
                contentExtent: 2000,
                viewportExtent: 1200
            ) == false
        )
    }

    // MARK: - Property-Based Tests (2,000+ Randomized Trials)

    @Test func propertyAdaptiveInitialPageSizeFillsViewportAndIsMonotonic() {
        var rng = SeededRNG(state: 0x51DE_BA11_CAFE_0001)
        for _ in 0..<2_000 {
            let viewport = Double(rng.int(in: 200...3200))
            let pitch = Double(rng.int(in: 20...180))
            let insets = Double(rng.int(in: 0...220))
            let minPage = rng.int(in: 8...32)
            let maxPage = rng.int(in: minPage...128)
            let overscan = rng.int(in: 1...12)
            let margin = rng.int(in: 1...10)

            let metrics = HistoryViewportPagingPolicy.InitialPageMetrics(
                viewportExtent: viewport,
                itemPitch: pitch,
                insetOverhead: insets,
                minPageSize: minPage,
                maxPageSize: maxPage,
                overscanItems: overscan,
                prefetchMargin: margin
            )
            let size = HistoryViewportPagingPolicy.adaptiveInitialPageSize(for: metrics)
            #expect(size >= minPage && size <= maxPage)

            // Whenever the viewport demand fits inside maxPage, the initial page strictly overflows viewport!
            if Double(maxPage) * pitch + insets > viewport {
                #expect(Double(size) * pitch + insets > viewport)
            }

            // Monotonicity in viewport height: taller viewport never requests fewer initial items.
            let tallerMetrics = HistoryViewportPagingPolicy.InitialPageMetrics(
                viewportExtent: viewport + 150,
                itemPitch: pitch,
                insetOverhead: insets,
                minPageSize: minPage,
                maxPageSize: maxPage,
                overscanItems: overscan,
                prefetchMargin: margin
            )
            let tallerSize = HistoryViewportPagingPolicy.adaptiveInitialPageSize(for: tallerMetrics)
            #expect(tallerSize >= size)

            // Anti-monotonicity in row pitch: compact rows (smaller pitch) never request fewer items than tall rows.
            let tallerPitchMetrics = HistoryViewportPagingPolicy.InitialPageMetrics(
                viewportExtent: viewport,
                itemPitch: pitch + 30,
                insetOverhead: insets,
                minPageSize: minPage,
                maxPageSize: maxPage,
                overscanItems: overscan,
                prefetchMargin: margin
            )
            let fewerRowsSize = HistoryViewportPagingPolicy.adaptiveInitialPageSize(for: tallerPitchMetrics)
            #expect(size >= fewerRowsSize)
        }
    }

    @Test func propertyStatefulPagingLoopAlwaysFillsViewportOrExhaustsDatabase() {
        var rng = SeededRNG(state: 0xDEAD_BEEF_9988_7766)
        for trial in 0..<1_000 {
            let dbTotal = rng.int(in: 1...300)
            let viewport = Double(rng.int(in: 400...2400))
            let insets = 150.0
            var isCompact = rng.bool()
            var pitch: Double { isCompact ? 35.0 : 88.0 }
            let publication = UInt64(trial + 1)

            // Deliberately start with small or adaptive initial load, inactive during slide-in animation.
            let initialCount = min(dbTotal, rng.bool() ? 24 : HistoryViewportPagingPolicy.adaptiveInitialPageSize(
                for: .init(viewportExtent: viewport, itemPitch: pitch, insetOverhead: insets)
            ))
            var loadedCount = initialCount
            var hasMore = loadedCount < dbTotal
            var isPanelActive = false
            var isLoading = false
            var pagingReadyPub: UInt64?

            func contentExtent() -> Double {
                Double(loadedCount) * pitch + insets
            }

            func visibleRange() -> ClosedRange<Int>? {
                guard loadedCount > 0 else { return nil }
                let usable = max(0, viewport - insets)
                let lastVisible = min(loadedCount - 1, max(0, Int(floor(usable / pitch))))
                return 0...lastVisible
            }

            // Step 1: First render while panel slide-in animation is running (onVisibleChange before onAppear).
            if HistoryViewportPagingPolicy.shouldUnlockPaging(
                visibleRange: visibleRange(),
                itemCount: loadedCount,
                contentExtent: contentExtent(),
                viewportExtent: viewport
            ) {
                pagingReadyPub = publication
            }
            let preActiveDecision = HistoryViewportPagingPolicy.evaluateAutomaticPaging(
                .init(
                    isPanelActive: isPanelActive,
                    isLoading: isLoading,
                    hasMoreData: hasMore,
                    publication: publication,
                    pagingReadyPublication: pagingReadyPub,
                    itemCount: loadedCount,
                    visibleRange: visibleRange(),
                    contentExtent: contentExtent(),
                    viewportExtent: viewport
                )
            )
            // Safety: must NEVER trigger load while panel is inactive.
            #expect(preActiveDecision != .loadNextPage)

            // Step 2: Panel animation finishes -> active; randomly toggle compact mode midway.
            isPanelActive = true
            var steps = 0
            while steps < 40 {
                steps += 1
                if steps == 2 && !isCompact {
                    isCompact = true
                }
                let decision = HistoryViewportPagingPolicy.evaluateAutomaticPaging(
                    .init(
                        isPanelActive: isPanelActive,
                        isLoading: isLoading,
                        hasMoreData: hasMore,
                        publication: publication,
                        pagingReadyPublication: pagingReadyPub,
                        itemCount: loadedCount,
                        visibleRange: visibleRange(),
                        contentExtent: contentExtent(),
                        viewportExtent: viewport
                    )
                )
                if decision == .loadNextPage {
                    isLoading = true
                    // While loading, re-evaluating must defer, never double-fire.
                    let reentrant = HistoryViewportPagingPolicy.evaluateAutomaticPaging(
                        .init(
                            isPanelActive: isPanelActive,
                            isLoading: isLoading,
                            hasMoreData: hasMore,
                            publication: publication,
                            pagingReadyPublication: pagingReadyPub,
                            itemCount: loadedCount,
                            visibleRange: visibleRange(),
                            contentExtent: contentExtent(),
                            viewportExtent: viewport
                        )
                    )
                    #expect(reentrant == .deferUntilActiveOrIdle(publication: publication))

                    // Simulate sparse filter page (between 1 and 50 rows returned).
                    let pageYield = rng.int(in: 1...50)
                    loadedCount = min(dbTotal, loadedCount + pageYield)
                    hasMore = loadedCount < dbTotal
                    isLoading = false
                } else {
                    break
                }
            }

            // Liveness invariant: loop MUST terminate with either viewport strictly overflowed OR all DB items loaded.
            #expect(!hasMore || contentExtent() > viewport)
        }
    }
}
