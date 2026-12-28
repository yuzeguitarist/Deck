// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Chooses one of several files that were copied together. Their names reach to the edges of the preview and
/// scroll away below the buttons.
struct FileSwitcher: View {
    let paths: [String]
    let index: Int
    let onSelect: (Int) -> Void

    @State private var buttonsWidth: CGFloat = 0
    /// Where the glass is. It stays there while the selected name is out of sight, which the row then lets go.
    @State private var selection: CGRect?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height = PreviewChromeMetrics.infoBarHeight
    /// The same distance to both edges, so the buttons share the center of the window's corner.
    private static let inset = (height - PreviewChromeMetrics.actionHeight) / 2
    private nonisolated static let row = "files"

    /// Where the first name starts.
    private var start: CGFloat { buttonsWidth + Self.inset * 2 }

    var body: some View {
        ZStack(alignment: .leading) {
            names
            ProgressiveBlur(edge: .leading)
                .frame(width: start)
            buttons
                .padding(.leading, Self.inset)
        }
        .frame(height: Self.height)
        .background(ProgressiveBlur(edge: .top))
    }

    private var names: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: Const.space4) {
                    ForEach(paths.indices, id: \.self) { place in
                        FileSwitcherName(path: paths[place], isSelected: place == index) { onSelect(place) }
                            .onGeometryChange(for: CGRect?.self) { geometry in
                                place == index ? geometry.frame(in: .named(Self.row)) : nil
                            } action: { frame in
                                if let frame { selection = frame }
                            }
                    }
                }
                .frame(height: Self.height)
                .background(alignment: .topLeading) {
                    if let selection { SlidingSelection(frame: selection, isStill: reduceMotion) }
                }
                .coordinateSpace(name: Self.row)
            }
            .scrollIndicators(.never)
            .contentMargins(.leading, start, for: .scrollContent)
            .contentMargins(.trailing, Self.inset, for: .scrollContent)
            .onChange(of: index) { _, index in
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 0) {
            PreviewGlassButton(
                symbol: "chevron.left", label: String(localized: "上一个文件"), height: PreviewChromeMetrics.actionHeight, isEnabled: index > 0
            ) { onSelect(index - 1) }
            Text(verbatim: "\(index + 1)/\(paths.count)")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .fixedSize()
            PreviewGlassButton(
                symbol: "chevron.right", label: String(localized: "下一个文件"), height: PreviewChromeMetrics.actionHeight,
                isEnabled: index < paths.count - 1
            ) { onSelect(index + 1) }
        }
        .modifier(PreviewGlassCapsule())
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { buttonsWidth = $0 }
    }
}

private struct FileSwitcherName: View {
    let path: String
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Const.space6) {
                Image(nsImage: IconCache.shared.icon(forFile: path, size: NSSize(width: 14, height: 14)))
                    .resizable()
                    .frame(width: 14, height: 14)
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, PreviewChromeMetrics.actionHorizontalPadding)
            .frame(height: PreviewChromeMetrics.actionHeight)
            .background {
                Capsule()
                    .fill(PreviewChromeMetrics.actionHoverFill)
                    .opacity(!isSelected && isHovered ? 1 : 0)
            }
            // The whole capsule takes the click, not only the icon and the letters.
            .contentShape(Capsule())
        }
        .buttonStyle(TagPressStyle())
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
