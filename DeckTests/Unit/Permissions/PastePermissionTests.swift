// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

struct PastePermissionTests {
    @Test func settingsPaneFollowsTheInstalledSystem() {
        #expect(PastePermission.Pane(.init(majorVersion: 26, minorVersion: 7, patchVersion: 0)) == .accessibility)
        #expect(PastePermission.Pane(.init(majorVersion: 27, minorVersion: 0, patchVersion: 0)) == .deviceControl)
        #expect(PastePermission.Pane(.init(majorVersion: 27, minorVersion: 2, patchVersion: 1)) == .deviceControl)
        #expect(PastePermission.Pane(.init(majorVersion: 27, minorVersion: 3, patchVersion: 0)) == .protectionOverride)
        #expect(PastePermission.Pane(.init(majorVersion: 28, minorVersion: 0, patchVersion: 0)) == .protectionOverride)
    }

    @Test func accessToSelectedAppsDoesNotGuaranteeKeyboardEvents() {
        let pane = PastePermission.Pane.protectionOverride
        #expect(pane.permission(trusted: false, canPost: false) == .missing)
        #expect(pane.permission(trusted: false, canPost: true) == .missing)
        #expect(pane.permission(trusted: true, canPost: false) == .limited)
        #expect(pane.permission(trusted: true, canPost: true) == .granted)
    }

    @Test func earlierSystemsKeepTheAccessibilityCheck() {
        for pane in [PastePermission.Pane.accessibility, .deviceControl] {
            #expect(pane.permission(trusted: false, canPost: false) == .missing)
            #expect(pane.permission(trusted: true, canPost: false) == .granted)
        }
    }
}
