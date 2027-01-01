// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
    @State var hasStegoKey = false

    var body: some View {
        Group {
            SettingsSection(NSLocalizedString("生物识别保护", comment: "Settings section: Biometric Protection")) {
                SettingsToggleRow(
                    title: String(format: NSLocalizedString("启用 %@ 保护", comment: "Enable biometric protection"), SecurityService.shared.biometricType),
                    subtitle: biometricsAvailable ? NSLocalizedString("打开 Deck 前验证身份，并加密剪贴板历史", comment: "Use biometrics to verify") : NSLocalizedString("此 Mac 不支持生物识别，或尚未设置", comment: "Biometrics not available"),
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
                        subtitle: authEveryTime ? NSLocalizedString("每次打开面板都需要验证", comment: "Auth every time subtitle") : NSLocalizedString("验证后 5 分钟内不再要求", comment: "Auth timeout subtitle"),
                        isOn: $authEveryTime
                    )
                    .onChange(of: authEveryTime) { _, newValue in
                        DeckUserDefaults.authEveryTime = newValue
                    }

                    SettingsRow(
                        title: NSLocalizedString("剪贴板历史已加密", comment: "Data encrypted"),
                        subtitle: NSLocalizedString("使用 AES-256 加密", comment: "AES-256 encryption")
                    ) {
                        SettingsStatusLabel(state: .on, text: NSLocalizedString("已开启", comment: "Settings: permission granted state"))
                    }

                    SettingsButtonRow(
                        title: NSLocalizedString("删除加密密钥", comment: "Delete encryption key"),
                        subtitle: NSLocalizedString("解密剪贴板历史，并移除密钥", comment: "This will decrypt all data"),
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
                        ? NSLocalizedString("发送方和接收方需要使用相同的口令", comment: "Stego key set")
                        : NSLocalizedString("设置口令后，其他设备也能读取隐藏的文本", comment: "Stego key not set"),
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
        .task { hasStegoKey = await SecurityService.passphraseKey.hasKey() }
        .alert(NSLocalizedString("提示", comment: "Alert title"), isPresented: $showingAlert) {
            Button(NSLocalizedString("确定", comment: "OK"), role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
        .alert(NSLocalizedString("删除加密密钥？", comment: "Delete key alert title"), isPresented: $showDeleteKeyAlert) {
            Button(NSLocalizedString("取消", comment: "Cancel"), role: .cancel) {}
            Button(NSLocalizedString("删除", comment: "Delete"), role: .destructive) {
                handleDeleteKey()
            }
        } message: {
            Text(NSLocalizedString("剪贴板历史会保留，但不再加密。", comment: "Delete key warning"))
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
                let key = authenticated ? await SecurityService.requestKey(creating: true) : nil

                await MainActor.run {
                    if authenticated {
                        guard let key else {
                            restoreSecurityToggle(to: false)
                            alertMessage = NSLocalizedString("无法创建加密密钥", comment: "Failed to create encryption key")
                            showingAlert = true
                            return
                        }

                        // Block panel opening during encryption
                        MainWindowController.shared.setProcessingMode(true)
                        isProcessing = true
                        processingMessage = NSLocalizedString("正在加密…", comment: "Encrypting existing data...")

                        Task {
                            let success = await DeckDataStore.shared.resaveWithCurrentEncryption(encrypt: true, using: key)

                            await MainActor.run {
                                isProcessing = false
                                processingMessage = ""
                                MainWindowController.shared.setProcessingMode(false)

                                if success {
                                    alertMessage = NSLocalizedString("安全模式已启用，剪贴板历史已加密。", comment: "Security mode enabled, data encrypted")
                                } else {
                                    // Encryption failed; restore the toggle state
                                    restoreSecurityToggle(to: false)
                                    alertMessage = NSLocalizedString("无法加密剪贴板历史。请重试。", comment: "Encryption failed, please try later")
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
                // Nothing stops for the migration before the person has answered macOS.
                let key = authenticated ? await SecurityService.requestKey() : nil

                await MainActor.run {
                    if authenticated {
                        guard let key else {
                            restoreSecurityToggle(to: true)
                            alertMessage = NSLocalizedString("无法解密剪贴板历史。数据和密钥均已保留。请重试。", comment: "Decryption failed, data and key preserved, please try later")
                            showingAlert = true
                            return
                        }
                        // Block panel opening during decryption
                        MainWindowController.shared.setProcessingMode(true)
                        isProcessing = true
                        processingMessage = NSLocalizedString("正在解密…", comment: "Decrypting data...")

                        Task {
                            // Decrypt data first (while key is still available)
                            // resaveWithCurrentEncryption updates securityModeEnabled internally
                            let success = await DeckDataStore.shared.resaveWithCurrentEncryption(encrypt: false, using: key)
                            // Delete the key only if decryption succeeded
                            if success { _ = await SecurityService.shared.deleteEncryptionKey() }

                            await MainActor.run {
                                isProcessing = false
                                processingMessage = ""
                                MainWindowController.shared.setProcessingMode(false)

                                if success {
                                    alertMessage = NSLocalizedString("安全模式已关闭，剪贴板历史不再加密。", comment: "Security mode disabled, data decrypted")
                                } else {
                                    // Decryption failed; restore the toggle and keep the key
                                    restoreSecurityToggle(to: true)
                                    alertMessage = NSLocalizedString("无法解密剪贴板历史。数据和密钥均已保留。请重试。", comment: "Decryption failed, data and key preserved, please try later")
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
            let key = authenticated ? await SecurityService.requestKey() : nil

            await MainActor.run {
                if authenticated {
                    guard let key else {
                        alertMessage = NSLocalizedString("无法解密剪贴板历史。数据和密钥均已保留。请重试。", comment: "Decryption failed, data and key preserved, please try later")
                        showingAlert = true
                        return
                    }
                    isProcessing = true
                    processingMessage = NSLocalizedString("正在解密…", comment: "Decrypting data...")
                    MainWindowController.shared.setProcessingMode(true)

                    Task {
                        // IMPORTANT: Decrypt all data first while key is still available
                        // resaveWithCurrentEncryption updates securityModeEnabled internally
                        let success = await DeckDataStore.shared.resaveWithCurrentEncryption(encrypt: false, using: key)
                        // Delete the key only if decryption succeeded
                        let isKeyDeleted = success ? await SecurityService.shared.deleteEncryptionKey() : false

                        await MainActor.run {
                            isProcessing = false
                            processingMessage = ""
                            MainWindowController.shared.setProcessingMode(false)

                            if success {
                                restoreSecurityToggle(to: false)
                                alertMessage = isKeyDeleted
                                    ? NSLocalizedString("加密密钥已删除，剪贴板历史已保留。", comment: "Encryption key deleted, data decrypted and preserved")
                                    : NSLocalizedString(
                                        "剪贴板历史不再加密。macOS 不允许 Deck 删除旧版本创建的密钥。若要删除，请在“钥匙串访问”中移除所有名为“com.deck.encryption”的项目。",
                                        comment: "The history was decrypted, but the key of an older version is still in the keychain. Keychain Access is the app of macOS"
                                    )
                            } else {
                                // Decryption failed; keep the key and data
                                alertMessage = NSLocalizedString("无法解密剪贴板历史。数据和密钥均已保留。请重试。", comment: "Decryption failed, data and key preserved, please try later")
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
        stegoPassphrase = ""
        Task { hasStegoKey = await SteganographyKeyStore.shared.storePassphrase(trimmed) }
    }

    func clearStegoPassphrase() {
        stegoPassphrase = ""
        Task { hasStegoKey = await !SteganographyKeyStore.shared.clearSharedKey() }
    }
}
