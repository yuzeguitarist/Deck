// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

// MARK: - Security

/// Biometric protection and the shared steganography passphrase; shown on the Privacy & Security page.
struct SecuritySettingsSections: View {
    @State var securityEnabled = DeckUserDefaults.securityModeEnabled
    @State var authEveryTime = DeckUserDefaults.authEveryTime
    @State var biometricsAvailable = SecurityService.shared.canUseBiometrics
    @State var showingAlert = false
    @State var alertMessage = ""
    @State var isProcessing = false
    @State var processingMessage = ""
    @State var showDeleteKeyAlert = false
    @State var isRestoringToggle = false
    @State var stegoPassphrase = ""
    @State var hasStegoKey = SteganographyKeyStore.shared.isSharedKeySaved

    var body: some View {
        Group {
            SettingsSection(NSLocalizedString("生物识别保护", comment: "Settings section: Biometric Protection")) {
                SettingsToggleRow(
                    title: String(format: NSLocalizedString("启用 %@ 保护", comment: "Enable biometric protection"), SecurityService.shared.biometricType),
                    subtitle: biometricsAvailable ? NSLocalizedString("使用生物识别验证身份", comment: "Use biometrics to verify") : NSLocalizedString("设备不支持生物识别或未设置", comment: "Biometrics not available"),
                    isOn: $securityEnabled,
                    showDivider: securityEnabled || isProcessing
                )
                .disabled(!biometricsAvailable || isProcessing)
                .onChange(of: securityEnabled) { _, newValue in
                    guard !isRestoringToggle else { return }
                    handleSecurityToggle(newValue)
                }

                if isProcessing {
                    SettingsRow(title: processingMessage, showDivider: false) {
                        ProgressView()
                            .controlSize(.small)
                    }
                } else if securityEnabled {
                    SettingsToggleRow(
                        title: NSLocalizedString("每次打开都需要验证", comment: "Require auth every time"),
                        subtitle: authEveryTime ? NSLocalizedString("每次打开面板都需要验证", comment: "Auth every time subtitle") : NSLocalizedString("验证后 5 分钟内无需重复验证", comment: "Auth timeout subtitle"),
                        isOn: $authEveryTime
                    )
                    .onChange(of: authEveryTime) { _, newValue in
                        DeckUserDefaults.authEveryTime = newValue
                    }

                    SettingsRow(
                        title: NSLocalizedString("数据已加密保护", comment: "Data encrypted"),
                        subtitle: NSLocalizedString("所有剪贴板历史已使用 AES-256 加密", comment: "AES-256 encryption")
                    ) {
                        SettingsStatusLabel(state: .on, text: NSLocalizedString("已开启", comment: "Settings: permission granted state"))
                    }

                    SettingsButtonRow(
                        title: NSLocalizedString("删除加密密钥", comment: "Delete encryption key"),
                        subtitle: NSLocalizedString("这将解密所有数据", comment: "This will decrypt all data"),
                        buttonTitle: NSLocalizedString("删除", comment: "Delete"),
                        role: .destructive,
                        showDivider: false
                    ) {
                        showDeleteKeyAlert = true
                    }
                }
            }

            SettingsSection(NSLocalizedString("隐写密钥", comment: "Settings section: Steganography key")) {
                SettingsRow(
                    title: NSLocalizedString("共享口令", comment: "Shared passphrase"),
                    subtitle: hasStegoKey
                        ? NSLocalizedString("已设置，用于文本隐写，发送方与接收方需一致", comment: "Stego key set")
                        : NSLocalizedString("用于文本隐写，未设置将使用本机密钥加密", comment: "Stego key not set"),
                    showDivider: false
                ) {
                    if hasStegoKey {
                        Button(NSLocalizedString("清除", comment: "Clear passphrase")) {
                            clearStegoPassphrase()
                        }
                        .buttonStyle(SettingsButtonStyle(role: .destructive))
                    } else {
                        HStack(spacing: 8) {
                            SettingsSecureField(
                                placeholder: NSLocalizedString("输入口令", comment: "Enter passphrase"),
                                text: $stegoPassphrase,
                                onSubmit: saveStegoPassphrase
                            )
                            .frame(width: 160)
                            Button(NSLocalizedString("保存", comment: "Save passphrase")) {
                                saveStegoPassphrase()
                            }
                            .buttonStyle(SettingsButtonStyle())
                            .disabled(!canSaveStegoPassphrase)
                        }
                    }
                }
            }
        }
        .alert(NSLocalizedString("提示", comment: "Alert title"), isPresented: $showingAlert) {
            Button(NSLocalizedString("确定", comment: "OK"), role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
        .alert(NSLocalizedString("删除加密密钥", comment: "Delete key alert title"), isPresented: $showDeleteKeyAlert) {
            Button(NSLocalizedString("取消", comment: "Cancel"), role: .cancel) {}
            Button(NSLocalizedString("删除", comment: "Delete"), role: .destructive) {
                handleDeleteKey()
            }
        } message: {
            Text(NSLocalizedString("删除加密密钥将清除所有剪贴板历史数据，此操作无法撤销。确定要继续吗？", comment: "Delete key warning"))
        }
    }
}


extension SecuritySettingsSections {
    private func restoreSecurityToggle(to value: Bool) {
        isRestoringToggle = true
        securityEnabled = value
        DispatchQueue.main.async {
            isRestoringToggle = false
        }
    }
    
    func handleSecurityToggle(_ enabled: Bool) {
        if enabled {
            Task {
                let authenticated = await SecurityService.shared.authenticate(reason: NSLocalizedString("验证身份以启用安全模式", comment: "Authenticate to enable security mode"))
                
                await MainActor.run {
                    if authenticated {
                        guard SecurityService.shared.getOrCreateEncryptionKey() != nil else {
                            restoreSecurityToggle(to: false)
                            alertMessage = NSLocalizedString("无法创建加密密钥", comment: "Failed to create encryption key")
                            showingAlert = true
                            return
                        }

                        // Block panel opening during encryption
                        MainWindowController.shared.setProcessingMode(true)
                        isProcessing = true
                        processingMessage = NSLocalizedString("正在加密现有数据...", comment: "Encrypting existing data...")

                        Task {
                            let success = await DeckDataStore.shared.resaveWithCurrentEncryption(encrypt: true)

                            await MainActor.run {
                                isProcessing = false
                                processingMessage = ""
                                MainWindowController.shared.setProcessingMode(false)

                                if success {
                                    alertMessage = NSLocalizedString("安全模式已启用，数据已加密存储", comment: "Security mode enabled, data encrypted")
                                } else {
                                    // Encryption failed; restore the toggle state
                                    restoreSecurityToggle(to: false)
                                    alertMessage = NSLocalizedString("加密失败，请稍后重试", comment: "Encryption failed, please try later")
                                }
                                showingAlert = true
                            }
                        }
                    } else {
                        // User canceled verification; restore the toggle state (without triggering onChange)
                        restoreSecurityToggle(to: false)
                    }
                }
            }
        } else {
            Task {
                let authenticated = await SecurityService.shared.authenticate(reason: NSLocalizedString("验证身份以关闭安全模式", comment: "Authenticate to disable security mode"))

                await MainActor.run {
                    if authenticated {
                        // Block panel opening during decryption
                        MainWindowController.shared.setProcessingMode(true)
                        isProcessing = true
                        processingMessage = NSLocalizedString("正在解密数据...", comment: "Decrypting data...")

                        Task {
                            // Decrypt data first (while key is still available)
                            // resaveWithCurrentEncryption updates securityModeEnabled internally
                            let success = await DeckDataStore.shared.resaveWithCurrentEncryption(encrypt: false)

                            await MainActor.run {
                                isProcessing = false
                                processingMessage = ""
                                MainWindowController.shared.setProcessingMode(false)

                                if success {
                                    // Delete the key only if decryption succeeded
                                    SecurityService.shared.deleteEncryptionKey()
                                    alertMessage = NSLocalizedString("安全模式已关闭，数据已解密", comment: "Security mode disabled, data decrypted")
                                } else {
                                    // Decryption failed; restore the toggle and keep the key
                                    restoreSecurityToggle(to: true)
                                    alertMessage = NSLocalizedString("解密失败，数据和密钥已保留，请稍后重试", comment: "Decryption failed, data and key preserved, please try later")
                                }
                                showingAlert = true
                            }
                        }
                    } else {
                        // User canceled verification; restore the toggle state (without triggering onChange)
                        restoreSecurityToggle(to: true)
                    }
                }
            }
        }
    }
    
    func handleDeleteKey() {
        Task {
            let authenticated = await SecurityService.shared.authenticate(reason: NSLocalizedString("验证身份以删除加密密钥", comment: "Authenticate to delete encryption key"))

            await MainActor.run {
                if authenticated {
                    isProcessing = true
                    processingMessage = NSLocalizedString("正在解密数据...", comment: "Decrypting data...")
                    MainWindowController.shared.setProcessingMode(true)

                    Task {
                        // IMPORTANT: Decrypt all data first while key is still available
                        // resaveWithCurrentEncryption updates securityModeEnabled internally
                        let success = await DeckDataStore.shared.resaveWithCurrentEncryption(encrypt: false)

                        await MainActor.run {
                            isProcessing = false
                            processingMessage = ""
                            MainWindowController.shared.setProcessingMode(false)

                            if success {
                                // Delete the key only if decryption succeeded
                                SecurityService.shared.deleteEncryptionKey()
                                restoreSecurityToggle(to: false)
                                alertMessage = NSLocalizedString("加密密钥已删除，数据已解密保留", comment: "Encryption key deleted, data decrypted and preserved")
                            } else {
                                // Decryption failed; keep the key and data
                                alertMessage = NSLocalizedString("解密失败，数据和密钥已保留，请稍后重试", comment: "Decryption failed, data and key preserved, please try later")
                            }
                            showingAlert = true
                        }
                    }
                } else {
                    alertMessage = NSLocalizedString("身份验证失败", comment: "Authentication failed")
                    showingAlert = true
                }
            }
        }
    }
}

extension SecuritySettingsSections {
    var canSaveStegoPassphrase: Bool {
        !stegoPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func saveStegoPassphrase() {
        let trimmed = stegoPassphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        hasStegoKey = SteganographyKeyStore.shared.storePassphrase(trimmed)
        stegoPassphrase = ""
    }

    func clearStegoPassphrase() {
        SteganographyKeyStore.shared.clearSharedKey()
        hasStegoKey = false
        stegoPassphrase = ""
    }
}
