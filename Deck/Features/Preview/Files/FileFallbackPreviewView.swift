// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FileFallbackPreviewView: View {
    let path: String
    let message: String

    var body: some View {
        let hasPath = !path.isEmpty
        let url = hasPath ? URL(fileURLWithPath: path) : nil
        let icon = hasPath
            ? IconCache.shared.icon(forFile: path)
            : NSWorkspace.shared.icon(for: .data)
        VStack(spacing: Const.space8) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 72, height: 72)

            Text(url?.lastPathComponent.isEmpty == false ? url?.lastPathComponent ?? "" : NSLocalizedString("未知文件", comment: "File preview: unknown file name"))
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)

            Text(LocalizedStringKey(message))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            if let url {
                Text(url.deletingLastPathComponent().path)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
