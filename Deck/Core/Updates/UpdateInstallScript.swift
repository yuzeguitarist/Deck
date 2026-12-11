// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Builds the detached macOS self-update shell script with pinned Developer ID verification,
/// `CFBundleExecutable` lookup, and locale-independent `proc_pidpath` process verification.
enum UpdateInstallScript {
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func isInstallInProgress(in workDir: URL) -> Bool {
        let fileManager = FileManager.default
        return fileManager.fileExists(atPath: workDir.appendingPathComponent("started").path)
            && !fileManager.fileExists(atPath: workDir.appendingPathComponent("done").path)
            && !fileManager.fileExists(atPath: workDir.appendingPathComponent("failed").path)
    }

    static func render(expectedVersion: String) -> String {
        let quotedRequirement = shellQuote(UpdateSignature.codesignRequirement)
        let quotedExpectedVersion = shellQuote(expectedVersion)

        return """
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
        FAILED_MARK="$WORK_DIR/failed"
        DONE_MARK="$WORK_DIR/done"
        PINNED_REQ=\(quotedRequirement)
        EXPECTED_VERSION=\(quotedExpectedVersion)

        wait_for_old_app_exit() {
          local resolved_dest
          resolved_dest="$(cd "$DEST_APP" 2>/dev/null && /bin/pwd -P || printf '%s' "$DEST_APP")"
          local current_exec="$DEST_APP/Contents/MacOS/$CURRENT_EXEC_NAME"
          local resolved_exec="$resolved_dest/Contents/MacOS/$CURRENT_EXEC_NAME"
          local wait_attempts="${DECK_UPDATE_WAIT_ATTEMPTS:-150}"
          local status=""
          if ! status="$(
            OLD_PID="$PID" \\
            CURRENT_EXEC="$current_exec" \\
            RESOLVED_EXEC="$resolved_exec" \\
            CURRENT_NAME="$CURRENT_EXEC_NAME" \\
            WAIT_ATTEMPTS="$wait_attempts" \\
            /usr/bin/osascript -l JavaScript <<'JXA'
        ObjC.import("Foundation");
        ObjC.bindFunction("kill", ["int", ["int", "int"]]);
        ObjC.bindFunction("proc_pidpath", ["int", ["int", "void *", "unsigned int"]]);

        function norm(p) {
          if (!p) return "";
          var url = $.NSURL.fileURLWithPath(p);
          if (url.isNil()) return p;
          var resolved = url.URLByResolvingSymlinksInPath;
          if (!resolved.isNil()) url = resolved;
          var standardized = url.URLByStandardizingPath;
          if (!standardized.isNil()) url = standardized;
          var pathObj = url.path;
          if (pathObj.isNil()) return p;
          return ObjC.unwrap(pathObj.decomposedStringWithCanonicalMapping);
        }

        function run() {
          var env = $.NSProcessInfo.processInfo.environment;
          var oldPid = parseInt(ObjC.unwrap(env.objectForKey("OLD_PID")) || "0", 10);
          if (oldPid <= 0) return "exited";
          var t1 = ObjC.unwrap(env.objectForKey("CURRENT_EXEC")) || "";
          var t2 = ObjC.unwrap(env.objectForKey("RESOLVED_EXEC")) || "";
          var want1 = norm(t1);
          var want2 = norm(t2);
          var wantName = ObjC.unwrap($.NSString.stringWithString(ObjC.unwrap(env.objectForKey("CURRENT_NAME")) || "").decomposedStringWithCanonicalMapping);
          var attempts = parseInt(ObjC.unwrap(env.objectForKey("WAIT_ATTEMPTS")) || "150", 10);
          if (attempts < 1) attempts = 1;
          var bufSize = 4096;
          var buf = $.NSMutableData.dataWithLength(bufSize);

          for (var attempt = 0; attempt < attempts; attempt++) {
            if ($.kill(oldPid, 0) !== 0) return "exited";
            var len = $.proc_pidpath(oldPid, buf.mutableBytes, bufSize);
            if (len > 0) {
              var slice = buf.subdataWithRange($.NSMakeRange(0, len));
              var raw = $.NSString.alloc.initWithDataEncoding(slice, $.NSUTF8StringEncoding);
              if (!raw.isNil()) {
                var p = ObjC.unwrap(raw);
                var np = norm(p);
                var lastComp = ObjC.unwrap($.NSString.stringWithString(p).lastPathComponent.decomposedStringWithCanonicalMapping);
                var matches = (p === t1 || p === t2 || np === want1 || np === want2 || (wantName && lastComp === wantName));
                if (!matches) return "reused";
              }
            }
            if (attempt + 1 < attempts) {
              $.NSThread.sleepForTimeInterval(0.2);
            }
          }
          return "timeout";
        }
        JXA
          )"; then
            echo "[DeckUpdate] ERROR: old-process exit probe failed; aborting update"
            /usr/bin/touch "$FAILED_MARK" || true
            exit 6
          fi
          case "$status" in
            exited)
              ;;
            reused)
              echo "[DeckUpdate] pid reused, continue"
              ;;
            timeout)
              echo "[DeckUpdate] ERROR: old app process ($PID) did not exit within timeout; aborting update"
              /usr/bin/touch "$FAILED_MARK" || true
              exit 5
              ;;
            *)
              echo "[DeckUpdate] ERROR: unexpected old-process probe status ($status); aborting update"
              /usr/bin/touch "$FAILED_MARK" || true
              exit 6
              ;;
          esac
        }

        # Wait for the app process to exit (self-replacement)
        if [[ "$PID" != "0" ]]; then
          echo "[DeckUpdate] waiting for app to exit..."
          wait_for_old_app_exit
        fi

        NEW_TMP="$DEST_DIR/.${APP_NAME}.new.$(/usr/bin/uuidgen)"
        BACKUP="$DEST_DIR/.${APP_NAME}.old.$(/usr/bin/uuidgen)"
        SWAPPED=0

        verify_app_running() {
          local resolved_dest
          resolved_dest="$(cd "$DEST_APP" 2>/dev/null && /bin/pwd -P || printf '%s' "$DEST_APP")"
          local target_exec="$DEST_APP/Contents/MacOS/$EXEC_NAME"
          local resolved_exec="$resolved_dest/Contents/MacOS/$EXEC_NAME"
          local attempts="${DECK_UPDATE_VERIFY_ATTEMPTS:-25}"
          local found=""
          found="$(
            OLD_PID="$PID" \\
            TARGET_EXEC="$target_exec" \\
            RESOLVED_EXEC="$resolved_exec" \\
            EXEC_BASE="$EXEC_NAME" \\
            VERIFY_ATTEMPTS="$attempts" \\
            /usr/bin/osascript -l JavaScript <<'JXA' || true
        ObjC.import("Foundation");
        ObjC.bindFunction("proc_pidpath", ["int", ["int", "void *", "unsigned int"]]);

        function norm(p) {
          if (!p) return "";
          var url = $.NSURL.fileURLWithPath(p);
          if (url.isNil()) return p;
          var resolved = url.URLByResolvingSymlinksInPath;
          if (!resolved.isNil()) url = resolved;
          var standardized = url.URLByStandardizingPath;
          if (!standardized.isNil()) url = standardized;
          var pathObj = url.path;
          if (pathObj.isNil()) return p;
          return ObjC.unwrap(pathObj.decomposedStringWithCanonicalMapping);
        }

        function listPids() {
          var task = $.NSTask.alloc.init;
          task.executableURL = $.NSURL.fileURLWithPath("/bin/ps");
          task.arguments = ["-axo", "pid="];
          var pipe = $.NSPipe.pipe;
          task.standardOutput = pipe;
          task.standardError = $.NSFileHandle.fileHandleWithNullDevice;
          if (!task.launchAndReturnError(null)) return [];
          var handle = pipe.fileHandleForReading;
          var data = handle.readDataToEndOfFile;
          handle.closeFile;
          task.waitUntilExit;
          var text = $.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding);
          if (text.isNil()) return [];
          var tokens = ObjC.unwrap(text).trim().split(/\\s+/);
          var out = [];
          for (var i = 0; i < tokens.length; i++) {
            var n = parseInt(tokens[i], 10);
            if (n > 0) out.push(n);
          }
          return out;
        }

        function run() {
          var env = $.NSProcessInfo.processInfo.environment;
          var oldPid = parseInt(ObjC.unwrap(env.objectForKey("OLD_PID")) || "0", 10);
          var t1 = ObjC.unwrap(env.objectForKey("TARGET_EXEC")) || "";
          var t2 = ObjC.unwrap(env.objectForKey("RESOLVED_EXEC")) || "";
          var execBase = ObjC.unwrap(env.objectForKey("EXEC_BASE")) || "";
          var attempts = parseInt(ObjC.unwrap(env.objectForKey("VERIFY_ATTEMPTS")) || "25", 10);
          if (attempts < 1) attempts = 1;
          var want1 = norm(t1);
          var want2 = norm(t2);
          var wantBaseLower = ObjC.unwrap($.NSString.stringWithString(execBase).decomposedStringWithCanonicalMapping.lowercaseString);
          var bufSize = 4096;
          var buf = $.NSMutableData.dataWithLength(bufSize);

          for (var attempt = 0; attempt < attempts; attempt++) {
            var pids = listPids();
            for (var i = 0; i < pids.length; i++) {
              var pid = pids[i];
              if (pid === oldPid) continue;
              var len = $.proc_pidpath(pid, buf.mutableBytes, bufSize);
              if (len <= 0) continue;
              var slice = buf.subdataWithRange($.NSMakeRange(0, len));
              var raw = $.NSString.alloc.initWithDataEncoding(slice, $.NSUTF8StringEncoding);
              if (raw.isNil()) continue;
              var p = ObjC.unwrap(raw);
              if (wantBaseLower) {
                var baseLower = ObjC.unwrap($.NSString.stringWithString(p).lastPathComponent.decomposedStringWithCanonicalMapping.lowercaseString);
                if (baseLower !== wantBaseLower) continue;
              }
              if (p === t1 || p === t2 || norm(p) === want1 || norm(p) === want2) {
                return "running";
              }
            }
            if (attempt + 1 < attempts) {
              $.NSThread.sleepForTimeInterval(0.2);
            }
          }
          return "missing";
        }
        JXA
          )"
          [[ "$found" == "running" ]]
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
          EXIT_CODE="$1"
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
        trap 'cleanup_on_error "$?"' ERR

        if [[ ! -d "$STAGED_APP" ]]; then
          echo "[DeckUpdate] ERROR: staged app not found"
          cleanup_on_error 2
        fi

        echo "[DeckUpdate] copying to temp: $NEW_TMP"
        /usr/bin/ditto "$STAGED_APP" "$NEW_TMP"

        echo "[DeckUpdate] re-verifying pinned Developer ID signature and bundle version on pre-swap bundle"
        /usr/bin/codesign --verify --deep --strict -R "$PINNED_REQ" "$NEW_TMP"
        ACTUAL_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$NEW_TMP/Contents/Info.plist")"
        if [[ "$ACTUAL_VERSION" != "$EXPECTED_VERSION" ]]; then
          echo "[DeckUpdate] ERROR: pre-swap version mismatch (expected=$EXPECTED_VERSION actual=$ACTUAL_VERSION)"
          cleanup_on_error 3
        fi
        EXEC_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$NEW_TMP/Contents/Info.plist")"
        if [[ -z "$EXEC_NAME" || "$EXEC_NAME" == *"/"* || "$EXEC_NAME" == "." || "$EXEC_NAME" == ".." ]]; then
          echo "[DeckUpdate] ERROR: invalid CFBundleExecutable in verified bundle: $EXEC_NAME"
          cleanup_on_error 4
        fi
        if [[ ! -x "$NEW_TMP/Contents/MacOS/$EXEC_NAME" ]]; then
          echo "[DeckUpdate] ERROR: bundle executable not found or not executable: $EXEC_NAME"
          cleanup_on_error 4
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
    }
}
