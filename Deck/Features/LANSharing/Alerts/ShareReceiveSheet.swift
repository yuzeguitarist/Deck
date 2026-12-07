// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Sheet for receiving shared clipboard items from LAN peers

import SwiftUI

struct ShareReceiveSheet: View {
    let item: ClipboardItem
    let fromPeer: PeerDevice
    let onAccept: () -> Void
    let onReject: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "paperplane.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.tint)

            VStack(spacing: 4) {
                Text("收到共享内容")
                    .font(.title2)
                    .fontWeight(.semibold)
                Text("来自 \(fromPeer.displayName)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: item.itemType.icon)
                            .foregroundStyle(.secondary)
                        Text(item.itemType.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }

                    if item.itemType == .image, let image = NSImage(data: item.data) {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxHeight: 100)
                            .cornerRadius(4)
                    } else {
                        Text(item.searchText.prefix(300))
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(4)
            }
            .frame(maxWidth: 320)

            HStack(spacing: 16) {
                Button("拒绝") {
                    onReject()
                    dismiss()
                }
                .keyboardShortcut(.escape, modifiers: [])

                Button("接受") {
                    onAccept()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
            }
        }
        .padding(24)
        .frame(width: 400)
    }
}

#Preview {
    ShareReceiveSheet(
        item: ClipboardItem(
            pasteboardType: .string,
            data: "这是一段测试文本内容，来自局域网共享。".data(using: .utf8)!,
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "",
            appName: "Deck Share",
            searchText: "这是一段测试文本内容，来自局域网共享。",
            contentLength: 20,
            tagId: -1
        ),
        fromPeer: PeerDevice(id: MCPeerID(displayName: "Jerry's Mac")),
        onAccept: {},
        onReject: {}
    )
}

import MultipeerConnectivity
