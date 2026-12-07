// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import SwiftUI

enum FeedbackDestination {
    case email
    case web
    case survey
}

@MainActor
final class FeedbackDestinationDialog: NSObject, NSWindowDelegate {
    private let panelContentSize = NSSize(width: 560, height: 360)
    private var selection: FeedbackDestination?
    private weak var window: NSWindow?

    func runModal() -> FeedbackDestination? {
        let panel = buildPanel()
        window = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.displayIfNeeded()
        centerPanelOnScreen(panel)
        let response = NSApp.runModal(for: panel)
        if response == .abort {
            return nil
        }
        return selection
    }

    func windowWillClose(_ notification: Notification) {
        if NSApp.modalWindow === window {
            NSApp.stopModal(withCode: .abort)
        }
    }

    private func choose(_ destination: FeedbackDestination) {
        selection = destination
        guard let window else { return }
        NSApp.stopModal(withCode: .OK)
        window.orderOut(nil)
    }

    private func cancel() {
        guard let window else { return }
        NSApp.stopModal(withCode: .abort)
        window.orderOut(nil)
    }

    private func buildPanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelContentSize),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .modalPanel
        panel.collectionBehavior = [.moveToActiveSpace]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.contentViewController = NSHostingController(
            rootView: FeedbackDestinationView(
                onChooseEmail: { [weak self] in self?.choose(.email) },
                onChooseWeb: { [weak self] in self?.choose(.web) },
                onChooseSurvey: { [weak self] in self?.choose(.survey) },
                onCancel: { [weak self] in self?.cancel() }
            )
        )
        panel.setContentSize(panelContentSize)
        panel.contentView?.layoutSubtreeIfNeeded()
        centerPanelOnScreen(panel)
        return panel
    }

    private func centerPanelOnScreen(_ panel: NSPanel) {
        let targetScreen = screenContainingMouseLocation()
            ?? NSApp.keyWindow?.screen
            ?? NSApp.mainWindow?.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen else { return }

        let visibleFrame = screen.frame
        let panelFrame = panel.frame
        let origin = NSPoint(
            x: visibleFrame.midX - panelFrame.width / 2,
            y: visibleFrame.midY - panelFrame.height / 2
        )
        panel.setFrameOrigin(origin)
    }

    private func screenContainingMouseLocation() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
    }
}

private struct FeedbackDestinationView: View {
    let onChooseEmail: () -> Void
    let onChooseWeb: () -> Void
    let onChooseSurvey: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "选择反馈方式"))
                    .font(.system(size: 20, weight: .semibold))
                Text(String(localized: "您可以继续使用邮件反馈，或打开网页反馈页并自动附带设备信息。"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 14) {
                optionButton(
                    title: String(localized: "使用邮件反馈"),
                    subtitle: String(localized: "通过默认邮件客户端联系 Deck 团队"),
                    systemImage: "envelope"
                ) {
                    onChooseEmail()
                }

                optionButton(
                    title: String(localized: "打开网页报告信息"),
                    subtitle: String(localized: "在浏览器中填写反馈，并自动附带设备信息"),
                    systemImage: "globe"
                ) {
                    onChooseWeb()
                }
            }

            surveyButton {
                onChooseSurvey()
            }

            HStack {
                Spacer()
                Button(String(localized: "取消")) {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func optionButton(title: String, subtitle: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.primary)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func surveyButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "questionmark.bubble")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "问卷调查"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(String(localized: "花 1 分钟告诉我们您的使用体验，帮助我们改进服务质量"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
