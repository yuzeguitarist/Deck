// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension UpdaterCore {
    // MARK: DMG

    struct MountedDMG {
        let mountPoint: URL
        let devEntry: String
    }

    static func mountDMG(dmgURL: URL) throws -> MountedDMG {
        let result = try runProcess(
            "/usr/bin/hdiutil",
            [
                "attach",
                "-nobrowse",
                "-readonly",
                "-noautoopen",
                "-plist",
                dmgURL.path
            ]
        )

        guard result.exitCode == 0 else {
            throw UpdateError.processFailed("hdiutil attach", result)
        }

        guard let data = result.stdoutData else {
            throw UpdateError.invalidHdiutilOutput
        }

        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = plist as? [String: Any],
              let entities = dict["system-entities"] as? [[String: Any]] else {
            throw UpdateError.invalidHdiutilOutput
        }

        var mountPoint: String?
        var devEntry: String?

        for e in entities {
            if mountPoint == nil, let mp = e["mount-point"] as? String { mountPoint = mp }
            if devEntry == nil, let dev = e["dev-entry"] as? String { devEntry = dev }
        }

        guard let mp = mountPoint, let dev = devEntry else {
            throw UpdateError.invalidHdiutilOutput
        }

        return MountedDMG(mountPoint: URL(fileURLWithPath: mp), devEntry: dev)
    }

    static func detachDMG(devEntry: String) throws {
        let result = try runProcess("/usr/bin/hdiutil", ["detach", devEntry, "-force"])
        // hdiutil detach sometimes returns non-zero if already detached; ignore common cases.
        if result.exitCode != 0 {
            // best effort
        }
    }

    // MARK: Find & copy app

    static func findAppBundle(in mountPoint: URL, preferredName: String) throws -> URL {
        // First: try top-level match
        let fm = FileManager.default
        let top = try fm.contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])

        if let exact = top.first(where: { $0.lastPathComponent.caseInsensitiveCompare(preferredName) == .orderedSame }) {
            return exact
        }

        let appsTop = top.filter { $0.pathExtension.lowercased() == "app" }
        if let first = appsTop.first {
            return first
        }

        // Fallback: search 2-level deep (still minimal)
        for url in top where url.hasDirectoryPath {
            let sub = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            if let exact = sub.first(where: { $0.lastPathComponent.caseInsensitiveCompare(preferredName) == .orderedSame }) {
                return exact
            }
            if let anyApp = sub.first(where: { $0.pathExtension.lowercased() == "app" }) {
                return anyApp
            }
        }

        throw UpdateError.appNotFoundInDMG
    }

    static func copyAppBundle(from src: URL, to dst: URL) throws {
        if FileManager.default.fileExists(atPath: dst.path) {
            try FileManager.default.removeItem(at: dst)
        }
        try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Use ditto for reliable app bundle copy
        let result = try runProcess("/usr/bin/ditto", [src.path, dst.path])
        if result.exitCode != 0 {
            throw UpdateError.processFailed("ditto", result)
        }
    }

    // MARK: Signature & Bundle verification

    /// Verifies both Info.plist and the code-signed identifier match Deck's expected bundle ID (REL-01).
    static func verifyBundleIdMatchesCurrent(newAppURL: URL, currentAppURL: URL) throws {
        let expectedBundleID = UpdateSignature.expectedBundleID
        guard let newPlistBundleID = Bundle(url: newAppURL)?.bundleIdentifier, !newPlistBundleID.isEmpty else {
            throw UpdateError.bundleIdMismatch(expected: expectedBundleID, got: nil)
        }
        guard newPlistBundleID == expectedBundleID else {
            throw UpdateError.bundleIdMismatch(expected: expectedBundleID, got: newPlistBundleID)
        }
        guard let signedID = UpdateSignature.signedBundleIdentifier(ofAppAt: newAppURL),
              signedID == expectedBundleID else {
            throw UpdateError.bundleIdMismatch(expected: expectedBundleID, got: UpdateSignature.signedBundleIdentifier(ofAppAt: newAppURL))
        }
        if let currentBundleID = Bundle(url: currentAppURL)?.bundleIdentifier,
           !currentBundleID.isEmpty,
           currentBundleID != newPlistBundleID {
            throw UpdateError.bundleIdMismatch(expected: currentBundleID, got: newPlistBundleID)
        }
    }

    /// Verifies the staged bundle's version equals the approved candidate and is strictly newer than the running app (REL-03).
    static func verifyStagedAppVersion(newAppURL: URL, expectedVersion: SemVer, localVersion: SemVer) throws {
        let raw = (Bundle(url: newAppURL)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, let bundleVersion = SemVer.extract(from: raw) else {
            throw UpdateError.stagedBundleVersionMismatch(expected: expectedVersion.description, got: raw)
        }
        guard bundleVersion == expectedVersion else {
            throw UpdateError.stagedBundleVersionMismatch(expected: expectedVersion.description, got: bundleVersion.description)
        }
        guard bundleVersion > localVersion else {
            throw UpdateError.updateDowngradeBlocked(current: localVersion.description, candidate: bundleVersion.description)
        }
    }

    /// The update must carry a Developer ID signature issued to Deck's pinned Team ID and Bundle ID (UpdateSignature).
    static func verifyDeveloperIDSignature(appURL: URL) throws {
        let status = UpdateSignature.status(ofAppAt: appURL)
        guard status == errSecSuccess else { throw UpdateError.updateSignatureInvalid(status) }
    }

    // MARK: Install script

    static func writeInstallScript(workDir: URL, expectedVersion: String) throws -> URL {
        let scriptURL = workDir.appendingPathComponent("install.sh", isDirectory: false)
        let quotedRequirement = shellQuote(UpdateSignature.codesignRequirement)
        let quotedExpectedVersion = shellQuote(expectedVersion)

        let script = """
        #!/bin/bash
        set -euo pipefail

        PID="$1"
        DEST_APP="${2%/}"
        STAGED_APP="${3%/}"
        WORK_DIR="$4"

        LOG_FILE="$WORK_DIR/install.log"
        /bin/mkdir -p "$WORK_DIR"
        exec >"$LOG_FILE" 2>&1

        echo "[DeckUpdate] start: $(/bin/date)"
        echo "[DeckUpdate] pid=$PID"
        echo "[DeckUpdate] dest=$DEST_APP"
        echo "[DeckUpdate] staged=$STAGED_APP"
        echo "[DeckUpdate] workdir=$WORK_DIR"
        /usr/bin/touch "$WORK_DIR/started"

        DEST_DIR="$(/usr/bin/dirname "$DEST_APP")"
        APP_NAME="$(/usr/bin/basename "$DEST_APP")"
        CURRENT_EXEC_NAME=""
        if [[ -f "$DEST_APP/Contents/Info.plist" ]]; then
          CURRENT_EXEC_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$DEST_APP/Contents/Info.plist" 2>/dev/null || true)"
        fi
        if [[ -z "$CURRENT_EXEC_NAME" ]]; then
          CURRENT_EXEC_NAME="${APP_NAME%.app}"
        fi
        EXEC_NAME=""
        PINNED_REQ=\(quotedRequirement)
        EXPECTED_VERSION=\(quotedExpectedVersion)

        # Wait for the app process to exit (self-replacement)
        if [[ "$PID" != "0" ]]; then
          echo "[DeckUpdate] waiting for app to exit..."
          WAITED=0
          while /bin/kill -0 "$PID" 2>/dev/null; do
            PROC_COMM="$(/bin/ps -ww -p "$PID" -o comm= 2>/dev/null || true)"
            if [[ -n "$PROC_COMM" && "$PROC_COMM" != *"$CURRENT_EXEC_NAME"* ]]; then
              echo "[DeckUpdate] pid reused, continue"
              break
            fi
            /bin/sleep 0.2
            WAITED=$((WAITED+1))
            if [[ "$WAITED" -ge 150 ]]; then
              echo "[DeckUpdate] WARNING: app still running, continuing anyway"
              break
            fi
          done
        fi

        if [[ ! -d "$STAGED_APP" ]]; then
          echo "[DeckUpdate] ERROR: staged app not found"
          exit 2
        fi

        NEW_TMP="$DEST_DIR/.${APP_NAME}.new.$(/usr/bin/uuidgen)"
        BACKUP="$DEST_DIR/.${APP_NAME}.old.$(/bin/date +%s)"
        FAILED_MARK="$WORK_DIR/failed"
        DONE_MARK="$WORK_DIR/done"
        SWAPPED=0

        verify_app_running() {
          local resolved_dest
          resolved_dest="$(cd "$DEST_APP" 2>/dev/null && /bin/pwd -P || printf '%s' "$DEST_APP")"
          local target_exec="$DEST_APP/Contents/MacOS/$EXEC_NAME"
          local resolved_exec="$resolved_dest/Contents/MacOS/$EXEC_NAME"
          for _ in {1..25}; do
            if /bin/ps -axww -o pid=,comm= 2>/dev/null | \
              OLD_PID="$PID" TARGET_EXEC="$target_exec" RESOLVED_EXEC="$resolved_exec" /usr/bin/awk '
                BEGIN { old_pid = ENVIRON["OLD_PID"]; t1 = ENVIRON["TARGET_EXEC"]; t2 = ENVIRON["RESOLVED_EXEC"] }
                {
                  pid = $1
                  sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "", $0)
                  if (pid != old_pid && ($0 == t1 || $0 == t2)) { found = 1 }
                }
                END { exit(found ? 0 : 1) }
              '; then
              return 0
            fi
            /bin/sleep 0.2
          done
          return 1
        }

        relaunch_existing_app() {
          if /usr/bin/open -n "$DEST_APP"; then
            if verify_app_running; then
              return 0
            fi
          fi
          APP_EXEC="$DEST_APP/Contents/MacOS/$EXEC_NAME"
          if [[ -x "$APP_EXEC" ]]; then
            "$APP_EXEC" >/dev/null 2>&1 &
            if verify_app_running; then
              return 0
            fi
          fi
          return 1
        }

        cleanup_on_error() {
          EXIT_CODE="$?"
          echo "[DeckUpdate] ERROR: install failed (code=$EXIT_CODE), attempting rollback..."
          if [[ -d "$BACKUP" ]]; then
            if [[ "$SWAPPED" == "1" && -d "$DEST_APP" ]]; then
              /bin/rm -rf "$DEST_APP" || true
            fi
            if [[ ! -d "$DEST_APP" ]]; then
              /bin/mv "$BACKUP" "$DEST_APP" || true
            fi
          fi
          /bin/rm -rf "$NEW_TMP" || true
          /usr/bin/touch "$FAILED_MARK" || true
          if [[ -d "$DEST_APP" ]]; then
            echo "[DeckUpdate] relaunch existing app after failure"
            /usr/bin/open -n "$DEST_APP" || true
          fi
          echo "[DeckUpdate] rollback done"
          exit "$EXIT_CODE"
        }
        trap cleanup_on_error ERR

        echo "[DeckUpdate] copying to temp: $NEW_TMP"
        /usr/bin/ditto "$STAGED_APP" "$NEW_TMP"

        echo "[DeckUpdate] re-verifying pinned Developer ID signature and bundle version on pre-swap bundle"
        /usr/bin/codesign --verify --deep --strict -R "$PINNED_REQ" "$NEW_TMP"
        ACTUAL_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$NEW_TMP/Contents/Info.plist")"
        if [[ "$ACTUAL_VERSION" != "$EXPECTED_VERSION" ]]; then
          echo "[DeckUpdate] ERROR: pre-swap version mismatch (expected=$EXPECTED_VERSION actual=$ACTUAL_VERSION)"
          exit 3
        fi
        EXEC_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$NEW_TMP/Contents/Info.plist")"
        if [[ -z "$EXEC_NAME" || "$EXEC_NAME" == *"/"* || "$EXEC_NAME" == "." || "$EXEC_NAME" == ".." ]]; then
          echo "[DeckUpdate] ERROR: invalid CFBundleExecutable in verified bundle: $EXEC_NAME"
          exit 4
        fi
        if [[ ! -x "$NEW_TMP/Contents/MacOS/$EXEC_NAME" ]]; then
          echo "[DeckUpdate] ERROR: bundle executable not found or not executable: $EXEC_NAME"
          exit 4
        fi

        echo "[DeckUpdate] clear quarantine (temp)"
        /usr/bin/xattr -r -d com.apple.quarantine "$NEW_TMP" || true

        echo "[DeckUpdate] swap"
        if [[ -d "$DEST_APP" ]]; then
          /bin/mv "$DEST_APP" "$BACKUP"
        fi
        /bin/mv "$NEW_TMP" "$DEST_APP"
        SWAPPED=1

        echo "[DeckUpdate] clear quarantine (final)"
        /usr/bin/xattr -r -d com.apple.quarantine "$DEST_APP" || true

        echo "[DeckUpdate] relaunch and verify startup"
        if ! relaunch_existing_app; then
          echo "[DeckUpdate] ERROR: new app did not stay running; rolling back"
          false
        fi

        /usr/bin/touch "$DONE_MARK" || true
        echo "[DeckUpdate] done: $(/bin/date)"
        exit 0
        """

        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    static func launchInstallScript(scriptURL: URL, arguments: [String]) throws {
        let p = Process()
        p.executableURL = scriptURL
        p.arguments = arguments
        // Detach output (script writes its own log)
        p.standardOutput = nil
        p.standardError = nil
        try p.run()
    }

    // MARK: Process helpers

    nonisolated struct ProcessResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        let stdoutData: Data?
        let stderrData: Data?
    }

    nonisolated static func runProcess(_ launchPath: String, _ args: [String]) throws -> ProcessResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args

        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading

        // Read stdout/stderr concurrently to avoid deadlocks if either pipe fills up.
        let maxCaptureBytes = 1 * 1024 * 1024  // 1 MB per stream
        nonisolated final class PipeCaptureBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _outData: Data?
            private var _errData: Data?

            func setOutData(_ data: Data?) {
                lock.lock()
                _outData = data
                lock.unlock()
            }

            func setErrData(_ data: Data?) {
                lock.lock()
                _errData = data
                lock.unlock()
            }

            var snapshot: (outData: Data?, errData: Data?) {
                lock.lock()
                defer { lock.unlock() }
                return (_outData, _errData)
            }
        }

        let capturedData = PipeCaptureBox()

        let readAllDataCapped: @Sendable (FileHandle, Int) -> Data? = { handle, maxBytes in
            var stored = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                if stored.count < maxBytes {
                    let remaining = maxBytes - stored.count
                    if remaining > 0 {
                        stored.append(chunk.prefix(remaining))
                    }
                }
                // Drain fully even after hitting cap to avoid blocking the child process.
            }
            return stored.isEmpty ? nil : stored
        }

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = readAllDataCapped(outHandle, maxCaptureBytes)
            capturedData.setOutData(data)
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = readAllDataCapped(errHandle, maxCaptureBytes)
            capturedData.setErrData(data)
            group.leave()
        }

        try p.run()
        p.waitUntilExit()
        group.wait()

        try? outHandle.close()
        try? errHandle.close()

        let (outData, errData) = capturedData.snapshot
        let outStr = outData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let errStr = errData.flatMap { String(data: $0, encoding: .utf8) } ?? ""

        return ProcessResult(
            exitCode: p.terminationStatus,
            stdout: outStr,
            stderr: errStr,
            stdoutData: outData,
            stderrData: errData
        )
    }

    static func shellQuote(_ s: String) -> String {
        // Safe single-quote for bash/sh: ' -> '\'' pattern
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
