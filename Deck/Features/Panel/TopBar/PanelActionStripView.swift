// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct PanelActionStripView: View {
    @State var vm = DeckViewModel.shared
    @State var updateService = UpdateService.shared
    @State var isPaused = ClipboardService.shared.isPaused
    @State var remainingTime: String = ""
    @State var isSettingsButtonHovering: Bool = false
    @State var isPinButtonHovering: Bool = false
    @State var isPauseButtonHovering: Bool = false
    @State var isQuitButtonHovering: Bool = false
    @State var isSupportButtonHovering: Bool = false
    @State var isFeedbackButtonHovering: Bool = false
    @State var isUpdateButtonHovering: Bool = false

    var controlHeight: CGFloat {
        vm.layoutMode == .horizontal ? Const.horizontalToolbarHeight : 28
    }

    var shouldCompactFeedbackButton: Bool {
        vm.layoutMode == .vertical && (updateService.availableUpdate != nil || !Self.feedbackLabelFits)
    }

    /// The vertical panel has room for the label in some languages only.
    private static let feedbackLabelFits: Bool = {
        let label = String(localized: "告诉我们您的想法") as NSString
        let width = label.size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]).width
        return width <= 140
    }()

    var tooltipPlacement: DeckPanelTooltipPlacement {
        .top
    }

    var body: some View {
        HStack(spacing: Const.space8) {
            Button {
                SettingsWindowController.shared.toggleWindow()
            } label: {
                ZStack {
                    Circle()
                        .fill(isSettingsButtonHovering ? controlButtonHoverFill : Color.clear)
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(width: controlHeight, height: controlHeight)
            }
            .buttonStyle(.plain)
            .contentShape(Circle())
            .onHover { hovering in
                isSettingsButtonHovering = hovering
            }
            .deckPanelTooltip(String(localized: "设置"), placement: tooltipPlacement)

            Button {
                MainWindowController.shared.setPinned(!vm.isPanelPinned)
            } label: {
                ZStack {
                    Circle()
                        .fill(isPinButtonHovering ? controlButtonHoverFill : Color.clear)
                    Image(systemName: vm.isPanelPinned ? "pin.fill" : "pin")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(vm.isPanelPinned ? .orange : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .animation(.easeOut(duration: 0.2), value: vm.isPanelPinned)
                }
                .frame(width: controlHeight, height: controlHeight)
            }
            .buttonStyle(.plain)
            .contentShape(Circle())
            .onHover { hovering in
                isPinButtonHovering = hovering
            }
            .accessibilityLabel(String(localized: "保持面板打开"))
            .accessibilityValue(vm.isPanelPinned ? String(localized: "已开启") : String(localized: "已关闭"))
            .accessibilityAddTraits(.isToggle)
            .deckPanelTooltip(String(localized: "保持面板打开") + "  ⌥P", placement: tooltipPlacement)

            Button {
                togglePause()
            } label: {
                HStack(spacing: Const.space6) {
                    Image(systemName: isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isPaused ? .orange : .secondary)

                    if isPaused {
                        Text(pauseLabel)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.orange)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, isPaused ? Const.space8 : 0)
                .frame(height: controlHeight)
                .frame(minWidth: controlHeight)
                .background {
                    Capsule()
                        .fill(isPauseButtonHovering ? controlButtonHoverFill : Color.clear)
                }
            }
            .buttonStyle(.plain)
            .contentShape(Capsule())
            .onHover { hovering in
                isPauseButtonHovering = hovering
            }
            .deckPanelTooltip(String(localized: isPaused ? "恢复记录" : "暂停记录"), placement: tooltipPlacement)
            .animation(.easeOut(duration: 0.2), value: isPaused)

            Button {
                quitApp()
            } label: {
                ZStack {
                    Circle()
                        .fill(isQuitButtonHovering ? controlButtonHoverFill : Color.clear)
                    Image(systemName: "power")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(width: controlHeight, height: controlHeight)
            }
            .buttonStyle(.plain)
            .contentShape(Circle())
            .onHover { hovering in
                isQuitButtonHovering = hovering
            }
            .deckPanelTooltip(String(localized: "退出 Deck"), placement: tooltipPlacement)

            Button {
                MainWindowController.shared.setPresented(false, animated: true) {
                    NSWorkspace.shared.open(DeckSupportLinks.localizedSupportDevelopmentURL)
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(isSupportButtonHovering ? controlButtonHoverFill : Color.clear)
                    Image(systemName: "heart.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(width: controlHeight, height: controlHeight)
            }
            .buttonStyle(.plain)
            .contentShape(Circle())
            .onHover { hovering in
                isSupportButtonHovering = hovering
            }
            .deckPanelTooltip(String(localized: "支持 Deck 开发"), placement: tooltipPlacement)

            Button {
                MainWindowController.shared.setPresented(false, animated: true) {
                    FeedbackEmailService.shared.composeFeedbackEmail(source: .clipboardPanel)
                }
            } label: {
                Group {
                    if shouldCompactFeedbackButton {
                        ZStack {
                            Circle()
                                .fill(isFeedbackButtonHovering ? controlButtonHoverFill : Color.clear)
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .frame(width: controlHeight, height: controlHeight)
                    } else {
                        HStack(spacing: Const.space6) {
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 12, weight: .medium))
                            Text(String(localized: "告诉我们您的想法"))
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, Const.space8)
                        .frame(height: controlHeight)
                        .background {
                            Capsule(style: .continuous)
                                .fill(isFeedbackButtonHovering ? controlButtonHoverFill : Color.clear)
                        }
                    }
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .onHover { hovering in
                isFeedbackButtonHovering = hovering
            }
            .deckPanelTooltip(String(localized: "提交反馈"), placement: tooltipPlacement)

            if vm.layoutMode == .vertical, let update = updateService.availableUpdate {
                Button {
                    MainWindowController.shared.setPresented(false, animated: true) {
                        UpdatePromptWindowController.shared.show(update: update)
                    }
                } label: {
                    HStack(spacing: Const.space6) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text("Deck \(update.tag) 发布啦！点此处安装更新")
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, Const.space8)
                    .frame(height: controlHeight)
                    .background {
                        Capsule()
                            .fill(isUpdateButtonHovering ? controlButtonHoverFill : Color.clear)
                    }
                }
                .buttonStyle(.plain)
                .contentShape(Capsule())
                .onHover { hovering in
                    isUpdateButtonHovering = hovering
                }
                .deckPanelTooltip(String(localized: "检查更新"), placement: tooltipPlacement)
                .transition(.opacity.combined(with: .scale))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .clipboardPauseStateChanged)) { _ in
            isPaused = ClipboardService.shared.isPaused
            updateRemainingTime()
        }
        .task(id: isPaused) {
            // Refresh every 1s only during a timed pause, to avoid pointless wakeups.
            guard isPaused else { return }
            guard ClipboardService.shared.pauseEndTime != nil else { return }

            while !Task.isCancelled, ClipboardService.shared.isPaused {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                updateRemainingTime()
                if ClipboardService.shared.pauseEndTime == nil { break }
            }
        }
        .onAppear {
            updateRemainingTime()
        }
    }

    var controlButtonHoverFill: Color {
        Const.adaptiveGray(0.08, darkOpacity: 0.15)
    }

    func quitApp() {
        // Graceful quit: hide the window first, then terminate the app
        MainWindowController.shared.setPresented(false, animated: true) {
            NSApplication.shared.terminate(nil)
        }
    }

    func togglePause() {
        if isPaused {
            ClipboardService.shared.resumeRecording()
        } else {
            ClipboardService.shared.pauseRecording()
        }
    }

    var pauseLabel: String {
        if remainingTime.isEmpty {
            return String(localized: "已暂停")
        }
        return "\(String(localized: "已暂停")) \(remainingTime)"
    }

    func updateRemainingTime() {
        guard isPaused, let endTime = ClipboardService.shared.pauseEndTime else {
            remainingTime = ""
            return
        }

        let interval = endTime.timeIntervalSinceNow
        if interval <= 0 {
            remainingTime = ""
            return
        }

        let minutes = Int(interval) / 60
        let seconds = Int(interval) % 60

        if minutes > 0 {
            remainingTime = "\(minutes):\(String(format: "%02d", seconds))"
        } else {
            remainingTime = "\(seconds)s"
        }
    }
}
