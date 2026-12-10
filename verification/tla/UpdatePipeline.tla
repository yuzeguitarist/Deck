--------------------------- MODULE UpdatePipeline ---------------------------
(***************************************************************************)
(* Models Deck's update pipeline (REL-01, REL-02, REL-03, REL-04):         *)
(* - Strict monotonic version check across check, preflight, yank, bundle  *)
(* - Dual trust root: Ed25519 signature over (ver, sha256, size) AND       *)
(*   Developer ID Team ID + signed Bundle ID                               *)
(* - No privileged root script execution when target is unwritable         *)
(* - Re-verification of final staged copy immediately before atomic swap   *)
(* - Launch verification before marking done, with rollback on failure     *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    Bug \* "none", "toctou-no-reverify", "no-ed25519", "yank-downgrade", "no-launch-check"

VARIABLES
    runningVer,          \* Nat: currently running version (starts at 2)
    upstreamVer,         \* Nat: latest version advertised by release API (1..3)
    candidateVer,        \* 0 (none) or Nat selected candidate
    targetWritable,      \* BOOLEAN: whether /Applications is writable by current user
    phase,               \* "idle", "checked", "downloaded", "verified_staged", "copied_tmp",
                         \* "swapped", "done", "manual_dmg", "rolled_back"
    dmgEd25519Valid,     \* BOOLEAN: Ed25519 signature valid for (candidateVer, dmg)
    stagedTeamValid,     \* BOOLEAN: staged app has pinned Team ID + Bundle ID
    stagedCacheSwapped,  \* BOOLEAN: local attacker swapped staged app in user cache (TOCTOU)
    tmpCacheSwapped,     \* BOOLEAN: pre-swap bundle carries local cache-swapped code
    installedVer,        \* Nat: version on disk at /Applications/Deck.app
    installedTampered,   \* BOOLEAN: whether installed app is untrusted/tampered
    ranPrivilegedScript, \* BOOLEAN: whether root script was executed
    launchSucceeded      \* BOOLEAN: whether relaunched app verified healthy

vars == <<runningVer, upstreamVer, candidateVer, targetWritable, phase,
          dmgEd25519Valid, stagedTeamValid, stagedCacheSwapped, tmpCacheSwapped,
          installedVer, installedTampered, ranPrivilegedScript, launchSucceeded>>

Init ==
    /\ runningVer = 2
    /\ upstreamVer \in {2, 3}
    /\ candidateVer = 0
    /\ targetWritable \in {TRUE, FALSE}
    /\ phase = "idle"
    /\ dmgEd25519Valid = FALSE
    /\ stagedTeamValid = FALSE
    /\ stagedCacheSwapped = FALSE
    /\ tmpCacheSwapped = FALSE
    /\ installedVer = 2
    /\ installedTampered = FALSE
    /\ ranPrivilegedScript = FALSE
    /\ launchSucceeded = FALSE

(* Upstream release may be yanked back to an older version at any point. *)
UpstreamYank ==
    /\ upstreamVer > 1
    /\ upstreamVer' = upstreamVer - 1
    /\ UNCHANGED <<runningVer, candidateVer, targetWritable, phase, dmgEd25519Valid,
                   stagedTeamValid, stagedCacheSwapped, tmpCacheSwapped, installedVer,
                   installedTampered, ranPrivilegedScript, launchSucceeded>>

(* Check for updates: requires strictly newer version. *)
CheckUpdate ==
    /\ phase = "idle"
    /\ upstreamVer > runningVer
    /\ candidateVer' = upstreamVer
    /\ phase' = "checked"
    /\ UNCHANGED <<runningVer, upstreamVer, targetWritable, dmgEd25519Valid,
                   stagedTeamValid, stagedCacheSwapped, tmpCacheSwapped, installedVer,
                   installedTampered, ranPrivilegedScript, launchSucceeded>>

(* Preflight synchronization after upstream changed (REL-03). *)
PreflightSync ==
    /\ phase = "checked"
    /\ upstreamVer # candidateVer
    /\ IF upstreamVer > runningVer THEN
           /\ candidateVer' = upstreamVer
           /\ phase' = "checked"
       ELSE IF Bug = "yank-downgrade" THEN
           (* REL-03 bug: syncs candidate to yanked older version without checking > runningVer! *)
           /\ candidateVer' = upstreamVer
           /\ phase' = "checked"
       ELSE
           /\ candidateVer' = 0
           /\ phase' = "idle"
    /\ UNCHANGED <<runningVer, upstreamVer, targetWritable, dmgEd25519Valid,
                   stagedTeamValid, stagedCacheSwapped, tmpCacheSwapped, installedVer,
                   installedTampered, ranPrivilegedScript, launchSucceeded>>

(* Download DMG: either genuine (Ed25519 + Team valid) or rogue (compromised upstream / forged release). *)
DownloadArtifact ==
    /\ phase = "checked"
    /\ (candidateVer > runningVer \/ Bug = "yank-downgrade")
    /\ \E genuine \in {TRUE, FALSE} :
        /\ dmgEd25519Valid' = genuine
        /\ stagedTeamValid' = TRUE
        /\ stagedCacheSwapped' = FALSE
        /\ phase' = "downloaded"
    /\ UNCHANGED <<runningVer, upstreamVer, candidateVer, targetWritable, tmpCacheSwapped,
                   installedVer, installedTampered, ranPrivilegedScript, launchSucceeded>>

(* Verify downloaded DMG & staged app. *)
VerifyStaged ==
    /\ phase = "downloaded"
    /\ (dmgEd25519Valid \/ Bug = "no-ed25519")
    /\ stagedTeamValid
    /\ (candidateVer > runningVer \/ Bug = "yank-downgrade")
    /\ IF ~targetWritable THEN
           (* REL-02 fix: never escalate via root script; guide user to manual DMG install. *)
           /\ phase' = "manual_dmg"
           /\ ranPrivilegedScript' = FALSE
       ELSE
           /\ phase' = "verified_staged"
           /\ ranPrivilegedScript' = FALSE
    /\ UNCHANGED <<runningVer, upstreamVer, candidateVer, targetWritable,
                   dmgEd25519Valid, stagedTeamValid, stagedCacheSwapped, tmpCacheSwapped,
                   installedVer, installedTampered, launchSucceeded>>

(* Local attacker tampers with staged app in user-writable cache after first verification (TOCTOU). *)
LocalCacheTamper ==
    /\ phase = "verified_staged"
    /\ stagedCacheSwapped' = TRUE
    /\ UNCHANGED <<runningVer, upstreamVer, candidateVer, targetWritable, phase,
                   dmgEd25519Valid, stagedTeamValid, tmpCacheSwapped, installedVer,
                   installedTampered, ranPrivilegedScript, launchSucceeded>>

(* Copy staged app to pre-swap temporary destination next to target app. *)
CopyToSwapTmp ==
    /\ phase = "verified_staged"
    /\ tmpCacheSwapped' = stagedCacheSwapped
    /\ phase' = "copied_tmp"
    /\ UNCHANGED <<runningVer, upstreamVer, candidateVer, targetWritable, dmgEd25519Valid,
                   stagedTeamValid, stagedCacheSwapped, installedVer, installedTampered,
                   ranPrivilegedScript, launchSucceeded>>

(* Re-verify copied pre-swap bundle right before atomic swap (catches local cache swap, *)
(* while rogue upstream artifacts with valid codesign are only stopped by Ed25519).     *)
ReverifyAndSwap ==
    /\ phase = "copied_tmp"
    /\ IF tmpCacheSwapped /\ Bug # "toctou-no-reverify" THEN
           /\ phase' = "rolled_back"
           /\ installedVer' = runningVer
           /\ installedTampered' = FALSE
       ELSE
           /\ installedVer' = candidateVer
           /\ installedTampered' = (tmpCacheSwapped \/ ~dmgEd25519Valid)
           /\ phase' = "swapped"
    /\ UNCHANGED <<runningVer, upstreamVer, candidateVer, targetWritable, dmgEd25519Valid,
                   stagedTeamValid, stagedCacheSwapped, tmpCacheSwapped, ranPrivilegedScript, launchSucceeded>>

(* Launch new app and verify healthy startup; rollback on launch failure (REL-04). *)
LaunchAndVerify ==
    /\ phase = "swapped"
    /\ \E ok \in {TRUE, FALSE} :
        IF ok THEN
            /\ launchSucceeded' = TRUE
            /\ phase' = "done"
            /\ UNCHANGED <<installedVer, installedTampered>>
        ELSE IF Bug = "no-launch-check" THEN
            (* REL-04 bug: ignores launch failure and marks done anyway! *)
            /\ launchSucceeded' = FALSE
            /\ phase' = "done"
            /\ UNCHANGED <<installedVer, installedTampered>>
        ELSE
            /\ launchSucceeded' = FALSE
            /\ installedVer' = runningVer
            /\ installedTampered' = FALSE
            /\ phase' = "rolled_back"
    /\ UNCHANGED <<runningVer, upstreamVer, candidateVer, targetWritable, dmgEd25519Valid,
                   stagedTeamValid, stagedCacheSwapped, tmpCacheSwapped, ranPrivilegedScript>>

Next ==
    \/ UpstreamYank
    \/ CheckUpdate
    \/ PreflightSync
    \/ DownloadArtifact
    \/ VerifyStaged
    \/ LocalCacheTamper
    \/ CopyToSwapTmp
    \/ ReverifyAndSwap
    \/ LaunchAndVerify

Spec == Init /\ [][Next]_vars

NeverInstallsTampered == (phase \in {"swapped", "done"}) => ~installedTampered
NeverDowngrades == installedVer >= runningVer
NeverRunsPrivilegedScript == ~ranPrivilegedScript
DoneMeansLaunched == (phase = "done") => launchSucceeded

Invariant == NeverInstallsTampered /\ NeverDowngrades /\ NeverRunsPrivilegedScript /\ DoneMeansLaunched
=============================================================================
