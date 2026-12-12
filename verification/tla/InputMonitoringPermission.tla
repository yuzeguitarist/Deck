----------------------- MODULE InputMonitoringPermission -----------------------
(***************************************************************************)
(* Models the key-down event tap permission state machine in               *)
(* PasteQueueService+EventTaps.swift:                                      *)
(*                                                                         *)
(* 1. The tap is attempted first. Some macOS versions do not need Input    *)
(*    Monitoring for it, and a missing Accessibility permission must be    *)
(*    fixed before Input Monitoring can even be diagnosed.                 *)
(* 2. Input Monitoring is requested at most once in a process, and only    *)
(*    after a tap failure shows that it may be needed.                     *)
(* 3. Permission answers can be stale in a running process, so no preflight*)
(*    answer may block a new tap attempt after a manual grant.             *)
(* 4. After a denied request makes a tap fail, Deck points to System       *)
(*    Settings once rather than hiding the cause or interrupting every     *)
(*    shortcut.                                                            *)
(***************************************************************************)
EXTENDS Integers, TLC

CONSTANT Bug \* "none", "gate-on-preflight", "request-every-time", "request-before-attempt", "no-settings-guide"

VARIABLES
    accessibility,      \* whether Accessibility/Device Control is granted
    inputRequired,      \* whether this macOS version needs Input Monitoring for the keyDown tap
    access,             \* "unknown", "denied", or "granted" in TCC
    preflight,          \* the answer a preflight permission API returns in this process
    requested,          \* whether this process called CGRequestListenEventAccess
    requestCount,       \* how often it did so
    promptVisible,      \* the one system prompt is waiting for a decision
    settingsOffered,    \* Deck showed its guide to System Settings
    tapInstalled,       \* the keyDown event tap exists
    missedReadyArm,     \* a chord with every needed permission did not even try the tap
    unexplainedDenial,  \* a denied tap failure was neither prompted nor explained
    unnecessaryRequest  \* Input Monitoring was requested before a failure showed it could be needed

vars == <<accessibility, inputRequired, access, preflight, requested, requestCount,
          promptVisible, settingsOffered, tapInstalled, missedReadyArm,
          unexplainedDenial, unnecessaryRequest>>

Init ==
    /\ accessibility \in BOOLEAN
    /\ inputRequired \in BOOLEAN
    /\ access \in {"unknown", "denied", "granted"}
    \* A process can keep an old preflight answer, including after a grant.
    /\ preflight = FALSE
    /\ requested = FALSE
    /\ requestCount = 0
    /\ promptVisible = FALSE
    /\ settingsOffered = FALSE
    /\ tapInstalled = FALSE
    /\ missedReadyArm = FALSE
    /\ unexplainedDenial = FALSE
    /\ unnecessaryRequest = FALSE

PermissionReady ==
    /\ accessibility
    /\ (inputRequired => access = "granted")

ArmShortcut ==
    /\ ~tapInstalled
    /\ LET requestUndecided ==
             /\ access = "unknown"
             /\ (Bug = "request-every-time" \/ ~requested)
           attemptsTap == preflight \/ Bug # "gate-on-preflight"
           tapFails == attemptsTap /\ (~accessibility \/ (inputRequired /\ access # "granted"))
           neededRequest == tapFails /\ accessibility /\ inputRequired /\ requestUndecided
           prematureRequest == (Bug = "request-before-attempt") /\ requestUndecided
           shouldRequest == neededRequest \/ prematureRequest
           shouldExplain == tapFails /\ accessibility /\ inputRequired /\ access = "denied" /\ ~settingsOffered
       IN
         /\ requestCount' = requestCount + IF shouldRequest THEN 1 ELSE 0
         /\ requested' = (requested \/ shouldRequest)
         /\ promptVisible' = (promptVisible \/ (shouldRequest /\ access = "unknown"))
         /\ tapInstalled' = (attemptsTap /\ PermissionReady)
         /\ settingsOffered' = (settingsOffered \/ (shouldExplain /\ Bug # "no-settings-guide"))
         /\ unexplainedDenial' = (unexplainedDenial \/ (shouldExplain /\ Bug = "no-settings-guide"))
         /\ missedReadyArm' = (missedReadyArm \/ (~attemptsTap /\ PermissionReady))
         /\ unnecessaryRequest' = (unnecessaryRequest \/
                (prematureRequest /\ (~tapFails \/ ~accessibility \/ ~inputRequired)))
         /\ UNCHANGED <<accessibility, inputRequired, access, preflight>>

GrantAccessibility ==
    /\ ~accessibility
    /\ accessibility' = TRUE
    /\ UNCHANGED <<inputRequired, access, preflight, requested, requestCount,
                   promptVisible, settingsOffered, tapInstalled, missedReadyArm,
                   unexplainedDenial, unnecessaryRequest>>

GrantFromPrompt ==
    /\ promptVisible
    /\ promptVisible' = FALSE
    /\ access' = "granted"
    \* TCC may or may not refresh the answer of an already running process.
    /\ preflight' \in {FALSE, TRUE}
    /\ UNCHANGED <<accessibility, inputRequired, requested, requestCount,
                   settingsOffered, tapInstalled, missedReadyArm,
                   unexplainedDenial, unnecessaryRequest>>

DenyFromPrompt ==
    /\ promptVisible
    /\ promptVisible' = FALSE
    /\ access' = "denied"
    /\ preflight' = FALSE
    /\ UNCHANGED <<accessibility, inputRequired, requested, requestCount,
                   settingsOffered, tapInstalled, missedReadyArm,
                   unexplainedDenial, unnecessaryRequest>>

GrantInSettings ==
    /\ access # "granted"
    /\ access' = "granted"
    /\ preflight' \in {FALSE, TRUE}
    /\ promptVisible' = FALSE
    /\ UNCHANGED <<accessibility, inputRequired, requested, requestCount,
                   settingsOffered, tapInstalled, missedReadyArm,
                   unexplainedDenial, unnecessaryRequest>>

PreflightRefreshes ==
    /\ access = "granted"
    /\ ~preflight
    /\ preflight' = TRUE
    /\ UNCHANGED <<accessibility, inputRequired, access, requested, requestCount,
                   promptVisible, settingsOffered, tapInstalled, missedReadyArm,
                   unexplainedDenial, unnecessaryRequest>>

Next ==
    \/ ArmShortcut
    \/ GrantAccessibility
    \/ GrantFromPrompt
    \/ DenyFromPrompt
    \/ GrantInSettings
    \/ PreflightRefreshes

Spec == Init /\ [][Next]_vars /\ WF_vars(ArmShortcut)

RequestAtMostOnce == requestCount <= 1
ReadyArmAlwaysAttempts == ~missedReadyArm
DeniedFailureExplained == ~unexplainedDenial
NoUnnecessaryInputMonitoringRequest == ~unnecessaryRequest

Invariant ==
    /\ RequestAtMostOnce
    /\ ReadyArmAlwaysAttempts
    /\ DeniedFailureExplained
    /\ NoUnnecessaryInputMonitoringRequest

EventuallyWorksWhenReady ==
    PermissionReady ~> tapInstalled
=============================================================================
