// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

// MARK: - TOTP Display View (receiver shows the code)

struct TOTPDisplayView: View {
    @State private var multipeerService = MultipeerService.shared
    @State private var remainingTime: Int = 20
    @State private var timer: Timer?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield")
                .font(.system(size: 48))
                .foregroundStyle(.blue)

            Text("安全验证")
                .font(.headline)

            Text("请将以下验证码告知对方")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if let code = multipeerService.currentTOTPCode {
                Text(code)
                    .font(.system(size: 36, weight: .bold, design: .monospaced))
                    .tracking(8)
                    .padding(.vertical, 8)

                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.caption)
                    Text("\(remainingTime) 秒后刷新")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            } else {
                Text("等待验证...")
                    .foregroundStyle(.secondary)
            }

            Button("取消") {
                multipeerService.cancelVerification()
                LANSharingAlertController.shared.dismiss()
            }
            .buttonStyle(.bordered)
        }
        .padding(24)
        .frame(width: 280)
        .onAppear {
            startTimer()
        }
        .onDisappear {
            timer?.invalidate()
        }
    }

    private func startTimer() {
        remainingTime = 20
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                if remainingTime > 0 {
                    remainingTime -= 1
                } else {
                    remainingTime = 20
                }
            }
        }
        // Allow the system to coalesce wake-ups a bit.
        timer?.tolerance = 0.2
    }
}

// MARK: - TOTP Input View (sender enters the code)

struct TOTPInputView: View {
    let peerName: String
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var code = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield")
                .font(.system(size: 48))
                .foregroundStyle(.blue)

            Text("安全验证")
                .font(.headline)

            Text("请输入 \(peerName) 显示的验证码")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            TextField("000000", text: $code)
                .font(.system(size: 24, weight: .medium, design: .monospaced))
                .multilineTextAlignment(.center)
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
                .focused($isFocused)
                .onChange(of: code) { _, newValue in
                    // Digits only, at most 6
                    let filtered = newValue.filter { $0.isNumber }
                    if filtered.count <= 6 {
                        code = filtered
                    } else {
                        code = String(filtered.prefix(6))
                    }
                }
                .onSubmit {
                    if code.count == 6 {
                        onSubmit(code)
                    }
                }

            HStack(spacing: 12) {
                Button("取消") {
                    onCancel()
                }
                .buttonStyle(.bordered)

                Button("验证") {
                    onSubmit(code)
                }
                .buttonStyle(.borderedProminent)
                .disabled(code.count != 6)
            }
        }
        .padding(24)
        .frame(width: 300)
        .onAppear {
            isFocused = true
        }
    }
}

// MARK: - Invitation Confirmation View

struct InvitationConfirmationView: View {
    let peerName: String
    let onAccept: () -> Void
    let onReject: () -> Void

    @State private var remainingTime: Int = 30
    @State private var timer: Timer?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.badge.plus")
                .font(.system(size: 48))
                .foregroundStyle(.blue)

            Text("连接请求")
                .font(.headline)

            Text("\(peerName) 想要与你建立连接")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 4) {
                Image(systemName: "clock")
                    .font(.caption)
                Text("\(remainingTime) 秒后自动拒绝")
                    .font(.caption)
            }
            .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button("拒绝") {
                    timer?.invalidate()
                    onReject()
                }
                .buttonStyle(.bordered)

                Button("接受") {
                    timer?.invalidate()
                    onAccept()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 280)
        .onAppear {
            startTimer()
        }
        .onDisappear {
            timer?.invalidate()
        }
    }

    private func startTimer() {
        remainingTime = 30
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
            var shouldInvalidate = false
            MainActor.assumeIsolated {
                if remainingTime > 0 {
                    remainingTime -= 1
                } else {
                    shouldInvalidate = true
                    onReject()
                }
            }
            if shouldInvalidate {
                timer.invalidate()
            }
        }
        // Allow the system to coalesce wake-ups a bit.
        timer?.tolerance = 0.2
    }
}

// MARK: - Receive Confirmation View (like the AirDrop receive prompt)

struct ReceiveConfirmationView: View {
    let fromName: String
    let fromIP: String
    let preview: String
    let itemType: String  // Localized type label, e.g. text, image, file
    let onAccept: () -> Void
    let onReject: () -> Void

    @State private var remainingTime: Int = 30
    @State private var timer: Timer?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: iconName)
                .font(.system(size: 48))
                .foregroundStyle(.blue)

            Text("收到内容")
                .font(.headline)

            VStack(spacing: 4) {
                Text("来自 \(fromName)")
                    .font(.subheadline)
                Text(fromIP)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(itemType)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(preview)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(3)
                    .truncationMode(.tail)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.1))
                    .cornerRadius(6)
            }
            .frame(maxWidth: .infinity)

            HStack(spacing: 4) {
                Image(systemName: "clock")
                    .font(.caption)
                Text("\(remainingTime) 秒后自动拒绝")
                    .font(.caption)
            }
            .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button("拒绝") {
                    timer?.invalidate()
                    onReject()
                }
                .buttonStyle(.bordered)

                Button("接收") {
                    timer?.invalidate()
                    onAccept()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 320)
        .onAppear {
            startTimer()
        }
        .onDisappear {
            timer?.invalidate()
        }
    }

    private var iconName: String {
        switch itemType {
        case "图片":
            return "photo"
        case "文件":
            return "doc"
        case "链接":
            return "link"
        default:
            return "doc.text"
        }
    }

    private func startTimer() {
        remainingTime = 30
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
            var shouldInvalidate = false
            MainActor.assumeIsolated {
                if remainingTime > 0 {
                    remainingTime -= 1
                } else {
                    shouldInvalidate = true
                    onReject()
                }
            }
            if shouldInvalidate {
                timer.invalidate()
            }
        }
        // Allow the system to coalesce wake-ups a bit.
        timer?.tolerance = 0.2
    }
}

// MARK: - PSK Exchange View (for DirectConnect pairing)

struct PSKExchangeView: View {
    let myPSK: String
    let peerIP: String
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    @State private var peerPSK = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "key.horizontal")
                .font(.system(size: 48))
                .foregroundStyle(.blue)

            Text("设备配对")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                Text("你的配对密钥")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Text(myPSK)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(myPSK, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
                .background(Color.secondary.opacity(0.1))
                .cornerRadius(6)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("对方的配对密钥")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField("粘贴对方的密钥", text: $peerPSK)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .focused($isFocused)
            }

            Text("请与 \(peerIP) 的用户互换配对密钥")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                Button("取消") {
                    onCancel()
                }
                .buttonStyle(.bordered)

                Button("配对") {
                    onSubmit(peerPSK)
                }
                .buttonStyle(.borderedProminent)
                .disabled(peerPSK.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 320)
        .onAppear {
            isFocused = true
        }
    }
}

// MARK: - Alert Window Controller

@MainActor
final class LANSharingAlertController {
    static let shared = LANSharingAlertController()

    private var window: NSWindow?

    private init() {}

    func showTOTPDisplay() {
        showAlert(content: TOTPDisplayView())
    }

    func showTOTPInput(peerName: String, onSubmit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        showAlert(content: TOTPInputView(peerName: peerName, onSubmit: { code in
            onSubmit(code)
            self.dismiss()
        }, onCancel: {
            onCancel()
            self.dismiss()
        }))
    }

    func showInvitationConfirmation(peerName: String, onAccept: @escaping () -> Void, onReject: @escaping () -> Void) {
        showAlert(content: InvitationConfirmationView(peerName: peerName, onAccept: {
            onAccept()
            self.dismiss()
        }, onReject: {
            onReject()
            self.dismiss()
        }))
    }

    func showPSKExchange(myPSK: String, peerIP: String, onSubmit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        showAlert(content: PSKExchangeView(myPSK: myPSK, peerIP: peerIP, onSubmit: { psk in
            onSubmit(psk)
            self.dismiss()
        }, onCancel: {
            onCancel()
            self.dismiss()
        }))
    }

    func showReceiveConfirmation(pending: PendingReceive, onAccept: @escaping () -> Void, onReject: @escaping () -> Void) {
        let itemType: String
        switch pending.item.itemType {
        case .text:
            itemType = "文本"
        case .image:
            itemType = "图片"
        case .file:
            itemType = "文件"
        case .url:
            itemType = "链接"
        case .richText:
            itemType = "富文本"
        case .color:
            itemType = "颜色"
        case .code:
            itemType = "代码"
        }

        showAlert(content: ReceiveConfirmationView(
            fromName: pending.fromName,
            fromIP: pending.fromIP,
            preview: pending.preview,
            itemType: itemType,
            onAccept: {
                onAccept()
                self.dismiss()
            },
            onReject: {
                onReject()
                self.dismiss()
            }
        ))
    }

    func dismiss() {
        window?.close()
        window = nil
    }

    private func showAlert<Content: View>(content: Content) {
        dismiss()

        let hostingView = NSHostingView(rootView: content)
        hostingView.setFrameSize(hostingView.fittingSize)

        let window = NSPanel(
            contentRect: NSRect(origin: .zero, size: hostingView.fittingSize),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        window.contentView = hostingView
        window.isFloatingPanel = true
        window.level = .floating
        window.center()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = .windowBackgroundColor

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.window = window
    }
}
