// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

extension AppDelegate {
    func setupLANSharingIfNeeded() {
        setupMultipeerCallbacks()
        setupDirectConnectCallbacks()
    }

    func setupMultipeerCallbacks() {
        let multipeerService = MultipeerService.shared
        if multipeerService.onDataReceived != nil {
            if DeckUserDefaults.lanSharingEnabled {
                multipeerService.start()
            }
            return
        }

        multipeerService.onDataReceived = { item, peer in
            log.info("Received item from \(peer.displayName)")
            DeckDataStore.shared.insertItem(item)
        }

        multipeerService.onGroupReceived = { groupName, colorHex, items, peer in
            log.info("Received group '\(groupName)' with \(items.count) items from \(peer.displayName)")
            UnfinishedWork.begin()
            Task { @MainActor in
                defer { UnfinishedWork.end() }
                await DeckDataStore.shared.receiveGroup(name: groupName, colorHex: colorHex, items: items)
            }
        }

        // Receiver side: show the one-time pairing verification code (never log plaintext code, N18).
        multipeerService.onCodeRequired = { _ in
            log.info("LAN pairing verification code generated")
            LANSharingAlertController.shared.showTOTPDisplay()
        }

        // Sender side: prompt for the TOTP code.
        multipeerService.onTOTPInputRequired = { peer in
            log.info("TOTP input required for peer: \(peer.displayName)")
            LANSharingAlertController.shared.showTOTPInput(
                peerName: peer.displayName,
                onSubmit: { code in
                    multipeerService.submitVerificationCode(code)
                },
                onCancel: {
                    multipeerService.cancelVerification()
                }
            )
        }

        multipeerService.onVerificationSuccess = {
            log.info("TOTP verification succeeded")
            LANSharingAlertController.shared.dismiss()
        }

        multipeerService.onVerificationFailed = {
            log.warn("TOTP verification failed")
            LANSharingAlertController.shared.dismiss()
        }

        multipeerService.onInvitationReceived = { invitation in
            log.info("Received invitation from \(invitation.peerName)")
            LANSharingAlertController.shared.showInvitationConfirmation(
                peerName: invitation.peerName,
                onAccept: {
                    multipeerService.acceptInvitation()
                },
                onReject: {
                    multipeerService.rejectInvitation()
                }
            )
        }

        if DeckUserDefaults.lanSharingEnabled {
            multipeerService.start()
        }
    }

    func setupDirectConnectCallbacks() {
        let directConnectService = DirectConnectService.shared
        if directConnectService.onDataReceived != nil {
            if DeckUserDefaults.lanSharingEnabled && !directConnectService.isListening {
                directConnectService.start()
            }
            return
        }

        // Items from manual direct connect are accepted directly in secure mode (already PSK-authenticated).
        directConnectService.onDataReceived = { item, peer in
            log.info("DirectConnect: Received item from \(peer.displayName)")
            DeckDataStore.shared.insertItem(item)
        }

        // In non-secure mode, ask for confirmation before accepting.
        directConnectService.onReceiveConfirmationNeeded = { pending, completion in
            log.info("DirectConnect: Showing receive confirmation for item from \(pending.fromName)")
            LANSharingAlertController.shared.showReceiveConfirmation(
                pending: pending,
                onAccept: {
                    completion(true)
                },
                onReject: {
                    completion(false)
                }
            )
        }
        directConnectService.onReceiveConfirmationCanceled = {
            LANSharingAlertController.shared.dismissPendingReceive()
        }

        directConnectService.onConnectionStateChanged = { peer, isConnected in
            let status = isConnected ? "connected" : "disconnected"
            log.info("DirectConnect: \(peer.displayName) \(status)")
        }

        if DeckUserDefaults.lanSharingEnabled && !directConnectService.isListening {
            directConnectService.start()
        }
    }
}
