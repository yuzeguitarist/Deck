// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Something that unrolls below the line that opens it and rolls up again. The line stays where it was
/// clicked, what is below moves along, and nothing is drawn over anything else.
struct AIChatDisclosure<Content: View>: View {
    let isOpen: Bool
    @ViewBuilder let content: () -> Content

    static var duration: TimeInterval { 0.2 }

    /// Whether the content is in the hierarchy. Stays true during the closing animation.
    @State private var isThere = false
    @State private var share: CGFloat = 0
    @State private var changeNumber = 0
    @Environment(AIChatScroller.self) private var scroller: AIChatScroller?
    @Environment(AIChatLayout.self) private var layout: AIChatLayout?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if isThere {
                AIChatUnrolling(share: share, content: content())
                    .opacity(share)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { frame in
                        // Includes the header line.
                        if isOpen { scroller?.show(from: frame.minY - 30, to: frame.maxY, above: (layout?.bottomInset ?? 0) + 8) }
                    }
            }
        }
        .onChange(of: isOpen) { change() }
        .onAppear { if isOpen { (isThere, share) = (true, 1) } }
    }

    private func change() {
        scroller?.hold()
        changeNumber += 1
        let change = changeNumber
        let isOpening = isOpen
        isThere = true
        // The content needs a layout pass at zero height before its height can be animated.
        Task {
            guard change == changeNumber else { return }
            withAnimation(AIChatMotion.isReduced ? nil : .easeOut(duration: Self.duration)) {
                share = isOpening ? 1 : 0
            } completion: {
                guard change == changeNumber else { return }
                if !isOpening { isThere = false }
                scroller?.release()
            }
        }
    }
}

/// Clips the content to its upper part.
private struct AIChatUnrolling<Content: View>: View, Animatable {
    var share: CGFloat
    // The line may be a long command. Do not typeset it again on every animation frame.
    let content: Content

    var animatableData: CGFloat {
        get { share }
        set { share = newValue }
    }

    var body: some View {
        AIChatTopPart(share: share) { content }
            .clipped()
            .allowsHitTesting(share == 1)
    }
}

private struct AIChatTopPart: Layout {
    let share: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) else { return .zero }
        return CGSize(width: size.width, height: size.height * share)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        view.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
