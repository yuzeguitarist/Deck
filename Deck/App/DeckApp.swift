// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

@main
enum DeckApp {
    /// The application holds its delegate weakly.
    private static let delegate = AppDelegate()

    static func main() {
        // Info.plist asks the allocator to give memory back as soon as it is free, as it does on iOS. It has
        // read that by now, and the processes Deck starts keep their own way.
        unsetenv("MallocSpaceEfficient")
        LaunchedExecutable.record()
        // The same executable recognizes text for the app in a process of its own.
        if CommandLine.arguments.dropFirst().first == OCRWorker.argument { OCRWorker.run() }
        if CommandLine.arguments.dropFirst().first == PermissionEntry.askArgument {
            exit(CGRequestListenEventAccess() ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        #if DEBUG
        // The renewal check's slow successor does not finish launching before its predecessor gives up.
        if ProcessInfo.processInfo.environment["DECK_MEMOPT_STALL_LAUNCH"] != nil,
           CommandLine.arguments.contains(ProcessRenewal.previousProcessArgument) {
            sleep(25)
        }
        #endif
        // Overlap thread-safe SQLite initialization with +[NSApplication sharedApplication]'s
        // ~48-65 ms WindowServer/LaunchServices check-in so DB setup finishes behind the OS stall.
        let isRenewalSuccessor = CommandLine.arguments.contains(ProcessRenewal.previousProcessArgument)
        #if DEBUG
        let shouldPreloadSQLite = !isRenewalSuccessor && (!MemOptIsolation.isRequested || MemOptIsolation.isActive)
        #else
        let shouldPreloadSQLite = !isRenewalSuccessor
        #endif
        if shouldPreloadSQLite {
            // Opening an older history can repair it before AppKit finishes launching.
            if DeckUserDefaults.diagnosticsUploadEnabled { DiagnosticsUploadService.shared.prepareRecorder() }
            DispatchQueue.global(qos: .userInteractive).async {
                DeckSQLManager.shared.setup()
            }
        }
        let app = NSApplication.shared
        app.delegate = delegate
        app.run()
    }
}
