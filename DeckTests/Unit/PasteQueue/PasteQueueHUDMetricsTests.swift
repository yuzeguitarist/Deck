// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Testing

@Suite("PasteQueueHUDMetrics deterministic geometry")
struct PasteQueueHUDMetricsTests {
    @Test("Width, constant corner radius, and concentricity invariants")
    func concentricityInvariants() {
        #expect(PasteQueueHUDMetrics.width == 316)
        #expect(PasteQueueHUDMetrics.outerCornerRadius == 18)
        #expect(PasteQueueHUDMetrics.horizontalInset == 6)
        #expect(PasteQueueHUDMetrics.rowCornerRadius == 12)
        #expect(PasteQueueHUDMetrics.rowCornerRadius + PasteQueueHUDMetrics.horizontalInset == PasteQueueHUDMetrics.outerCornerRadius)
    }

    @Test("Empty Ready and Completed Done are symmetric at 40pt")
    func readyAndDoneSymmetry() {
        #expect(PasteQueueHUDMetrics.height(for: .emptyReady) == 40)
        #expect(PasteQueueHUDMetrics.height(for: .completedDone) == 40)
        #expect(PasteQueueHUDMetrics.height(for: .items(count: 0)) == 40)
        #expect(PasteQueueHUDMetrics.listHeight(for: 0) == 0)
        #expect(PasteQueueHUDMetrics.size(for: .emptyReady) == CGSize(width: 316, height: 40))
        #expect(PasteQueueHUDMetrics.size(for: .completedDone) == CGSize(width: 316, height: 40))
    }

    @Test("Exact list and total heights for 1..6 visible rows and overflow cap 7..50")
    func exactHeightsByItemCount() {
        #expect(PasteQueueHUDMetrics.overflowPeekHeight == 22)
        #expect(PasteQueueHUDMetrics.footerHeight == 34)

        let expected: [(count: Int, listHeight: CGFloat, totalHeight: CGFloat)] = [
            (1, 32, 102),
            (2, 66, 136),
            (3, 100, 170),
            (4, 134, 204),
            (5, 168, 238),
            (6, 202, 272),
            (7, 224, 294),
            (8, 224, 294),
            (9, 224, 294),
            (50, 224, 294)
        ]

        for entry in expected {
            #expect(PasteQueueHUDMetrics.listHeight(for: entry.count) == entry.listHeight)
            #expect(PasteQueueHUDMetrics.height(for: .items(count: entry.count)) == entry.totalHeight)
            #expect(PasteQueueHUDMetrics.size(for: .items(count: entry.count)) == CGSize(width: 316, height: entry.totalHeight))
        }
    }
}
