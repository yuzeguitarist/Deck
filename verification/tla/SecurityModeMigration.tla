----------------------- MODULE SecurityModeMigration -----------------------
(***************************************************************************)
(* Models Deck's security mode toggle (OFF <-> ON), master key atomic      *)
(* creation (S16), concurrent clipboard/import writes (S05), auto-recovery *)
(* backups and 5-minute maintenance rollback snapshots (S04 / D10 / S09),  *)
(* and template library payloads (D09).                                    *)
(*                                                                         *)
(* Key safety guarantees:                                                  *)
(* 1. NoUndecryptableArtifact: When the master key is absent (deleted or   *)
(*    never created), no live DB item, template payload, recovery backup,  *)
(*    or rollback snapshot remains encrypted under an unrecoverable key.   *)
(* 2. NoPlaintextLeakWhenIdleEncrypted: When securityMode is ON and no     *)
(*    migration is running, every live item, template, recovery backup,    *)
(*    and rollback snapshot is encrypted (or absent).                      *)
(* 3. NoKeyOverwriteLoss: Concurrent initial key creation never overwrites *)
(*    a committed key that has already encrypted data.                     *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    Bug \* "none", "unisolated-write", "stale-backup", "unmigrated-template", "non-atomic-key", "early-unlock"

VARIABLES
    securityMode,        \* BOOLEAN: published security mode setting
    migrating,           \* "idle", "to_on", "to_off"
    pendingPublish,      \* "none", "to_on" (only used by early-unlock bug to model unlocking before flag flip)
    keyState,            \* "none", "k1", "k2"
    pendingKeyWorkers,   \* subset of {"w1", "w2"} currently attempting first-time key creation
    workerSeenKey,       \* function from {"w1", "w2"} -> {"none", "k1", "k2"}
    liveItems,           \* set of encryption states: subset of {"plain", "k1", "k2"}
    templates,           \* set of encryption states: subset of {"plain", "k1", "k2"}
    backupState,         \* "absent", "plain", "k1", "k2"
    snapshotState        \* "absent", "plain", "k1", "k2"

vars == <<securityMode, migrating, pendingPublish, keyState, pendingKeyWorkers, workerSeenKey,
          liveItems, templates, backupState, snapshotState>>

Workers == {"w1", "w2"}

CurrentWriteTag == IF securityMode THEN keyState ELSE "plain"

Init ==
    /\ securityMode = FALSE
    /\ migrating = "idle"
    /\ pendingPublish = "none"
    /\ keyState = "none"
    /\ pendingKeyWorkers = {}
    /\ workerSeenKey = [w \in Workers |-> "none"]
    /\ liveItems = {"plain"}
    /\ templates = {"plain"}
    /\ backupState = "plain"
    /\ snapshotState = "plain"

(* First-time atomic key creation: two concurrent callers notice keyState = "none". *)
BeginKeyLookup(w) ==
    /\ w \in Workers \ pendingKeyWorkers
    /\ keyState = "none"
    /\ pendingKeyWorkers' = pendingKeyWorkers \cup {w}
    /\ workerSeenKey' = [workerSeenKey EXCEPT ![w] = "none"]
    /\ UNCHANGED <<securityMode, migrating, pendingPublish, keyState, liveItems, templates, backupState, snapshotState>>

CommitNewKey(w) ==
    /\ w \in pendingKeyWorkers
    /\ LET proposed == IF w = "w1" THEN "k1" ELSE "k2" IN
       IF keyState = "none" THEN
           /\ keyState' = proposed
           /\ workerSeenKey' = [workerSeenKey EXCEPT ![w] = proposed]
           /\ pendingKeyWorkers' = pendingKeyWorkers \ {w}
       ELSE IF Bug = "non-atomic-key" THEN
           (* S16 bug: unconditional SecItemDelete followed by SecItemAdd overwrites committed key! *)
           /\ keyState' = proposed
           /\ workerSeenKey' = [workerSeenKey EXCEPT ![w] = proposed]
           /\ pendingKeyWorkers' = pendingKeyWorkers \ {w}
       ELSE
           (* Fixed: atomic SecItemAdd gets errSecDuplicateItem and reloads existing keyState. *)
           /\ keyState' = keyState
           /\ workerSeenKey' = [workerSeenKey EXCEPT ![w] = keyState]
           /\ pendingKeyWorkers' = pendingKeyWorkers \ {w}
    /\ UNCHANGED <<securityMode, migrating, pendingPublish, liveItems, templates, backupState, snapshotState>>

(* A worker that obtained a key uses it to encrypt a blob/item when securityMode = TRUE. *)
WorkerEncryptsWithObtainedKey(w) ==
    /\ w \in Workers
    /\ workerSeenKey[w] # "none"
    /\ securityMode = TRUE
    /\ migrating = "idle"
    /\ liveItems' = liveItems \cup {workerSeenKey[w]}
    /\ UNCHANGED <<securityMode, migrating, pendingPublish, keyState, pendingKeyWorkers, workerSeenKey,
                   templates, backupState, snapshotState>>

(* Normal clipboard insert / import / template create. *)
NormalWrite ==
    /\ (migrating = "idle" \/ Bug = "unisolated-write")
    /\ (securityMode = FALSE \/ keyState # "none")
    /\ liveItems' = liveItems \cup {CurrentWriteTag}
    /\ templates' = templates \cup {CurrentWriteTag}
    /\ UNCHANGED <<securityMode, migrating, pendingPublish, keyState, pendingKeyWorkers, workerSeenKey,
                   backupState, snapshotState>>

(* Auto-recovery backup or maintenance rollback snapshot taken while idle. *)
TakeBackupOrSnapshot ==
    /\ migrating = "idle"
    /\ (securityMode = FALSE \/ keyState # "none")
    /\ backupState' = CurrentWriteTag
    /\ snapshotState' = CurrentWriteTag
    /\ UNCHANGED <<securityMode, migrating, pendingPublish, keyState, pendingKeyWorkers, workerSeenKey,
                   liveItems, templates>>

(* Start enabling security mode: requires committed key and idle migration. *)
StartEnableSecurity ==
    /\ migrating = "idle"
    /\ pendingPublish = "none"
    /\ securityMode = FALSE
    /\ keyState # "none"
    /\ pendingKeyWorkers = {}
    /\ migrating' = "to_on"
    /\ UNCHANGED <<securityMode, pendingPublish, keyState, pendingKeyWorkers, workerSeenKey,
                   liveItems, templates, backupState, snapshotState>>

(* Mid-migration failure while enabling: staged artifacts roll back cleanly, live store unchanged. *)
AbortEnableSecurity ==
    /\ migrating = "to_on"
    /\ migrating' = "idle"
    /\ UNCHANGED <<securityMode, pendingPublish, keyState, pendingKeyWorkers, workerSeenKey,
                   liveItems, templates, backupState, snapshotState>>

(* Defect model (A-H3): releasing the migration lock after DB migration BEFORE templates & flag flip. *)
EarlyUnlockBeforeFlagFlip ==
    /\ Bug = "early-unlock"
    /\ migrating = "to_on"
    /\ keyState # "none"
    /\ liveItems' = {keyState}
    /\ backupState' = "absent"
    /\ snapshotState' = "absent"
    /\ migrating' = "idle"
    /\ pendingPublish' = "to_on"
    /\ UNCHANGED <<securityMode, keyState, pendingKeyWorkers, workerSeenKey, templates>>

CompleteEarlyUnlockPublish ==
    /\ Bug = "early-unlock"
    /\ pendingPublish = "to_on"
    /\ templates' = {keyState}
    /\ securityMode' = TRUE
    /\ pendingPublish' = "none"
    /\ UNCHANGED <<migrating, keyState, pendingKeyWorkers, workerSeenKey,
                   liveItems, backupState, snapshotState>>

(* Finish enabling security mode: migrates DB, blobs, templates, clears old backups & snapshots, flips flag under lock. *)
FinishEnableSecurity ==
    /\ migrating = "to_on"
    /\ keyState # "none"
    /\ liveItems' = IF Bug = "unisolated-write"
                    THEN (liveItems \ {"plain"}) \cup {keyState}
                    ELSE {keyState}
    /\ templates' = IF Bug = "unmigrated-template" THEN templates ELSE {keyState}
    /\ backupState' = IF Bug = "stale-backup" THEN backupState ELSE "absent"
    /\ snapshotState' = IF Bug = "stale-backup" THEN snapshotState ELSE "absent"
    /\ securityMode' = TRUE
    /\ migrating' = "idle"
    /\ UNCHANGED <<pendingPublish, keyState, pendingKeyWorkers, workerSeenKey>>

(* Start disabling security mode. *)
StartDisableSecurity ==
    /\ migrating = "idle"
    /\ pendingPublish = "none"
    /\ securityMode = TRUE
    /\ migrating' = "to_off"
    /\ UNCHANGED <<securityMode, pendingPublish, keyState, pendingKeyWorkers, workerSeenKey,
                   liveItems, templates, backupState, snapshotState>>

(* Mid-migration failure while disabling: staged artifacts roll back cleanly, master key preserved. *)
AbortDisableSecurity ==
    /\ migrating = "to_off"
    /\ migrating' = "idle"
    /\ UNCHANGED <<securityMode, pendingPublish, keyState, pendingKeyWorkers, workerSeenKey,
                   liveItems, templates, backupState, snapshotState>>

(* Finish disabling security mode: decrypts DB + templates, clears encrypted backups/snapshots, THEN deletes key. *)
FinishDisableSecurity ==
    /\ migrating = "to_off"
    /\ liveItems' = IF Bug = "unisolated-write"
                    THEN liveItems \cup {"plain"}
                    ELSE {"plain"}
    /\ templates' = IF Bug = "unmigrated-template" THEN templates ELSE {"plain"}
    /\ backupState' = IF Bug = "stale-backup" THEN backupState ELSE "absent"
    /\ snapshotState' = IF Bug = "stale-backup" THEN snapshotState ELSE "absent"
    /\ securityMode' = FALSE
    /\ keyState' = "none"
    /\ workerSeenKey' = [w \in Workers |-> "none"]
    /\ migrating' = "idle"
    /\ UNCHANGED <<pendingPublish, pendingKeyWorkers>>

(* Clear all data (S09): wipes live items, backup, and rollback snapshot. *)
ClearAllData ==
    /\ migrating = "idle"
    /\ liveItems' = {}
    /\ backupState' = IF Bug = "stale-backup" THEN backupState ELSE "absent"
    /\ snapshotState' = IF Bug = "stale-backup" THEN snapshotState ELSE "absent"
    /\ UNCHANGED <<securityMode, migrating, pendingPublish, keyState, pendingKeyWorkers, workerSeenKey, templates>>

(* Restore from backup or maintenance snapshot (only when present and idle). *)
RestoreFromBackup ==
    /\ migrating = "idle"
    /\ backupState # "absent"
    /\ liveItems' = {backupState}
    /\ UNCHANGED <<securityMode, migrating, pendingPublish, keyState, pendingKeyWorkers, workerSeenKey,
                   templates, backupState, snapshotState>>

Next ==
    \/ \E w \in Workers : BeginKeyLookup(w) \/ CommitNewKey(w) \/ WorkerEncryptsWithObtainedKey(w)
    \/ NormalWrite
    \/ TakeBackupOrSnapshot
    \/ StartEnableSecurity \/ AbortEnableSecurity \/ FinishEnableSecurity
    \/ EarlyUnlockBeforeFlagFlip \/ CompleteEarlyUnlockPublish
    \/ StartDisableSecurity \/ AbortDisableSecurity \/ FinishDisableSecurity
    \/ ClearAllData
    \/ RestoreFromBackup

Spec == Init /\ [][Next]_vars

(* Every encrypted artifact must be decryptable by the currently active keyState. *)
Decryptable(tag) == tag = "plain" \/ tag = "absent" \/ tag = keyState

NoUndecryptableArtifact ==
    /\ \A t \in liveItems : Decryptable(t)
    /\ \A t \in templates : Decryptable(t)
    /\ Decryptable(backupState)
    /\ Decryptable(snapshotState)

NoPlaintextLeakWhenIdleEncrypted ==
    (securityMode = TRUE /\ migrating = "idle") =>
        /\ "plain" \notin liveItems
        /\ "plain" \notin templates
        /\ backupState # "plain"
        /\ snapshotState # "plain"

Invariant == NoUndecryptableArtifact /\ NoPlaintextLeakWhenIdleEncrypted
=============================================================================
