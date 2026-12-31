// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

enum PrefKey: String {
    case historyRetentionDays
    case launchAtLogin
    case staysActiveInBackground
    case soundEnabled
    case showInMenuBar
    case pasteDirectly
    case customStoragePath
    case useCustomStorage
    case storageBookmark
    case databaseAutoBackupEnabled
    case userTags
    case tagDisplayOrder
    case tagIdentities
    case appColorCache
    case globalHotKeys
    case appearance
    case ignoreSensitiveContent
    case securityModeEnabled
    case encryptionKey
    case authEveryTime
    case hasLaunchedBefore
    case ignoredApps
    case enableLinkPreview
    case showDuringScreenShare
    case hideDockWhenPanelActive
    case keepPanelAboveOtherApps
    case usesCompactRows
    case deleteConfirmation
    // Smart URL Cleaner
    case cleanTrackingParams
    // Instant Calculation
    case instantCalculation
    // Smart Line Break Removal
    case smartLineBreakRemoval
    // Smart Pure Paste
    case smartPurePaste
    // Focus Mode / Pause
    case isPaused
    case universalClipboardPausedUntil
    case pauseEndTime
    // Smart Window Title Detection
    case smartWindowTitleDetection
    // Context Aware
    case userAppTypePreferences
    // Vim Navigation
    case vimNavigationEnabled
    case vimStartInInsertMode
    case vimVerticalDirection
    // Script Safety
    case scriptTimeout
    case scriptMaxInputLength
    case authorizedNetworkPluginHashes  // Script hash bound to each network-authorized plugin
    case authorizedClipboardWritePluginHashes
    // OCR
    case ocrUsesLanguageCorrection
    case ocrRecognitionLanguages
    case ocrMaxTextLength
    case ocrBacklogNextID  // Where the recognition of older images goes on, 0 when it is done
    case ocrBacklogReadsAgain  // Whether it reads images again whose text is known
    // LAN Sharing
    case lanSharingEnabled
    case lanSharingDeviceName
    case lanSharingDeviceIdentifier
    case lanSharingRememberedPeers
    case directConnectPortHints
    // Sync
    case cloudSyncEnabled
    case nearbySyncEnabled
    case remoteAIEnabled
    case remoteAIWhenLocked
    // Cursor Assistant
    case cursorAssistantEnabled
    case cursorAssistantTriggers
    case cursorAssistantTriggerKey  // Trigger key: shift / option / control / command
    case cursorAssistantCustomShortcut  // Custom trigger shortcut
    // AI Assistant
    case aiProviderType
    case aiOpenAIBaseURL
    case aiOpenAIModel
    case aiAnthropicBaseURL
    case aiAnthropicModel
    case aiOllamaBaseURL
    case aiOllamaModel
    case aiLocalAIClient
    case aiModelCatalogVersion
    case aiChatGPTModel
    case aiChatGPTEffort
    case aiClaudeModel
    case aiClaudeEffort
    case aiCursorModel
    case aiGeminiModel
    case aiAnthropicEffort
    case aiGeminiEffort
    case aiOpenRouterModel
    case aiCompatibleBaseURL
    case aiCompatibleModel
    case aiRulesProviderType
    case aiRulesModel
    case aiRulesEffort
    case aiConnectedProviders
    case aiAPIKeyHints
    case aiChatShortcut
    case aiPermissionMode
    case aiPermissionChangedAt
    case aiModelChangedAt
    case aiMemoryEnabled
    case aiSessionContextEnabled
    // Double Modifier Hotkey
    case doubleOptionToToggle
    case doubleCommandToToggle
    // Input Monitoring
    case hasOfferedInputMonitoring
    // Typing Paste
    case typingPasteEnabled
    case typingPasteShortcut
    // Queue paste (paste next / link card), default ⌘⇧V for existing installs
    case queuePasteShortcut
    // Paste Stack
    case pasteStackInterceptsCommandV
    case pasteStackOrder
    // Quick Paste (Panel 1-9)
    case quickPasteNumberModifier
    case queueQuickSelectAnchor
    // Search
    case searchMode  // exact, fuzzy, regex, mixed
    // Diagnostics Upload
    case diagnosticsUploadEnabled
    case diagnosticsClientId
    // Bank Card Detection
    case ignoreBankCardNumbers
    // Identity Number Detection
    case ignoreIdentityNumbers
    // Template Library
    case templateLibraries
    case templateItems
    /// Template item metadata (payload lives in Application Support files)
    case templateItemIndices
    /// 0 = legacy whole blob in UserDefaults; 1 = filesystem payload
    case templateItemsStorageVersion
    case cursorAssistantTemplateBindings
    // Data maintenance
    case fileSearchTextBackfillVersion
    case autoScanRedundantBinaryOnLaunch
    case includeBinarySlimInOneClickMaintenance
    // CLI Bridge
    case cliBridgeEnabled
    case cliBridgePort
    // Paste Queue HUD
    case pasteQueueHUDPositionX
    case pasteQueueHUDPositionY
    // Ambient Bar
    case showAmbientBar
    // Feedback survey card
    case feedbackSurveyCardPermanentlyHidden
    case phoneAppCardHidden
    // Layout Mode
    case layoutMode
    // Vertical Panel Side
    case verticalPanelSide
    // Horizontal Panel Height (user-resizable)
    case horizontalPanelHeight
}
