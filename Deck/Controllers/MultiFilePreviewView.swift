// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct MultiFilePreviewView: View {
    private let resolvedPaths: [String]

    @State private var selectedIndex: Int = 0

    init(paths: [String]) {
        self.resolvedPaths = paths
            .map(FilePreviewRules.resolvedPath)
            .filter { !$0.isEmpty }
    }

    private var selectedPath: String? {
        resolvedPaths[safe: selectedIndex]
    }

    var body: some View {
        VStack(spacing: 0) {
            if !resolvedPaths.isEmpty {
                fileSwitcher
                Divider().opacity(0.4)
            }

            Group {
                if let path = selectedPath {
                    SingleFilePreviewView(path: path)
                        .id(path)
                        .transition(.opacity)
                } else {
                    FileFallbackPreviewView(path: "", message: "无法读取文件")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if selectedIndex >= resolvedPaths.count {
                selectedIndex = 0
            }
        }
        .animation(.easeInOut(duration: 0.15), value: selectedIndex)
    }

    private var fileSwitcher: some View {
        HStack(spacing: Const.space8) {
            Button {
                moveSelection(-1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.plain)
            .disabled(selectedIndex <= 0)

            Button {
                moveSelection(1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .buttonStyle(.plain)
            .disabled(selectedIndex >= resolvedPaths.count - 1)

            Text("\(selectedIndex + 1)/\(resolvedPaths.count)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)

            Divider()
                .frame(height: 14)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(resolvedPaths.indices, id: \.self) { index in
                            FileSelectionChip(
                                path: resolvedPaths[index],
                                isSelected: index == selectedIndex
                            ) {
                                setSelection(index)
                            }
                            .id(index)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(height: 26)
                .onChange(of: selectedIndex) { _, newValue in
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, Const.space12)
        .padding(.vertical, Const.space6)
        .background(.ultraThinMaterial)
    }

    private func setSelection(_ index: Int) {
        guard index >= 0 && index < resolvedPaths.count else { return }
        guard index != selectedIndex else { return }
        selectedIndex = index
    }

    private func moveSelection(_ delta: Int) {
        setSelection(selectedIndex + delta)
    }
}
