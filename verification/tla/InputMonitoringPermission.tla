-------------------- MODULE InputMonitoringPermission --------------------
EXTENDS Naturals

CONSTANTS Bug

\* Models PasteQueueService's temporary key-down tap on macOS versions that can require
\* Input Monitoring in addition to Accessibility. The tap is always attempted first so
\* systems where Accessibility alone is sufficient never see an Input Monitoring prompt,
\* and a stale preflight answer cannot block a newly granted permission from working.
\*
\* On real macOS, calling CGRequestListenEventAccess() can immediately record the app's
\* TCC status as "denied" while the native system prompt (with "Open System Settings"
\* and "Deny") is still on screen. The policy therefore suppresses Deck's own Settings
\* alert once the system prompt has been requested in this process.
\*
\* Bug = "none"                          : matches InputMonitoringPermissionPolicy
\* Bug = "gate-on-preflight"             : skips tap creation when preflight is still stale FALSE
\* Bug = "request-before-attempt"        : asks for Input Monitoring without waiting for a failed tap
\* Bug = "request-every-time"            : calls CGRequestListenEventAccess on every failed attempt
\* Bug = "no-settings-guide"             : never explains a previously denied Input Monitoring failure
\* Bug = "overlap-settings-after-request": shows Deck's Settings alert after requesting access in the same process

VARIABLES
    accessibility,           \* Accessibility (Device Control and Data Access) is granted
    inputRequired,           \* This macOS version requires Input Monitoring for the key-down tap
    access,                  \* System TCC state: "unknown", "denied", or "granted"
    preflight,               \* Cached preflight result in this process; may lag behind access
    requested,               \* Deck has called CGRequestListenEventAccess in this process
    requestCount,            \* Number of CGRequestListenEventAccess calls in this process
    promptVisible,           \* macOS is showing its one-time Input Monitoring prompt
    settingsOffered,         \* Deck has pointed the user to System Settings once
    tapInstalled,            \* The key-down event tap was created
    missedReadyArm,          \* A ready shortcut attempt failed to create the tap
    unexplainedDenial,       \* A previously denied tap failure was neither prompted nor explained
    unnecessaryRequest,      \* Input Monitoring was requested before a failure showed it could be needed
    overlappedSettingsGuide  \* Deck stacked a Settings alert after requesting the system prompt in this process

vars == <<accessibility, inputRequired, access, preflight, requested, requestCount,
          promptVisible, settingsOffered, tapInstalled, missedReadyArm,
          unexplainedDenial, unnecessaryRequest, overlappedSettingsGuide>>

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
    /\ overlappedSettingsGuide = FALSE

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
           priorDenial == tapFails /\ accessibility /\ inputRequired /\ access = "denied" /\ ~requested /\ ~settingsOffered
           overlapAfterRequest ==
             /\ Bug = "overlap-settings-after-request"
             /\ tapFails /\ accessibility /\ inputRequired /\ access = "denied" /\ requested /\ ~settingsOffered
           shouldOfferSettings == (priorDenial /\ Bug # "no-settings-guide") \/ overlapAfterRequest
       IN
         /\ requestCount' = requestCount + IF shouldRequest THEN 1 ELSE 0
         /\ requested' = (requested \/ shouldRequest)
         /\ promptVisible' = (promptVisible \/ (shouldRequest /\ access = "unknown"))
         \* Calling CGRequestListenEventAccess() can immediately record the TCC entry as "denied"
         \* while the native system prompt is still on screen.
         /\ access' \in IF shouldRequest /\ access = "unknown" THEN {"unknown", "denied"} ELSE {access}
         /\ tapInstalled' = (attemptsTap /\ PermissionReady)
         /\ settingsOffered' = (settingsOffered \/ shouldOfferSettings)
         /\ unexplainedDenial' = (unexplainedDenial \/ (priorDenial /\ Bug = "no-settings-guide"))
         /\ missedReadyArm' = (missedReadyArm \/ (~attemptsTap /\ PermissionReady))
         /\ unnecessaryRequest' = (unnecessaryRequest \/
                (prematureRequest /\ (~tapFails \/ ~accessibility \/ ~inputRequired)))
         /\ overlappedSettingsGuide' = (overlappedSettingsGuide \/ overlapAfterRequest)
         /\ UNCHANGED <<accessibility, inputRequired, preflight>>

GrantAccessibility ==
    /\ ~accessibility
    /\ accessibility' = TRUE
    /\ UNCHANGED <<inputRequired, access, preflight, requested, requestCount,
                   promptVisible, settingsOffered, tapInstalled, missedReadyArm,
                   unexplainedDenial, unnecessaryRequest, overlappedSettingsGuide>>

GrantFromPrompt ==
    /\ promptVisible
    /\ promptVisible' = FALSE
    /\ access' = "granted"
    \* TCC may or may not refresh the answer of an already running process.
    /\ preflight' \in {FALSE, TRUE}
    /\ UNCHANGED <<accessibility, inputRequired, requested, requestCount,
                   settingsOffered, tapInstalled, missedReadyArm,
                   unexplainedDenial, unnecessaryRequest, overlappedSettingsGuide>>

DenyFromPrompt ==
    /\ promptVisible
    /\ promptVisible' = FALSE
    /\ access' = "denied"
    /\ preflight' = FALSE
    /\ UNCHANGED <<accessibility, inputRequired, requested, requestCount,
                   settingsOffered, tapInstalled, missedReadyArm,
                   unexplainedDenial, unnecessaryRequest, overlappedSettingsGuide>>

GrantInSettings ==
    /\ access # "granted"
    /\ access' = "granted"
    /\ preflight' \in {FALSE, TRUE}
    /\ promptVisible' = FALSE
    /\ UNCHANGED <<accessibility, inputRequired, requested, requestCount,
                   settingsOffered, tapInstalled, missedReadyArm,
                   unexplainedDenial, unnecessaryRequest, overlappedSettingsGuide>>

PreflightRefreshes ==
    /\ access = "granted"
    /\ ~preflight
    /\ preflight' = TRUE
    /\ UNCHANGED <<accessibility, inputRequired, access, requested, requestCount,
                   promptVisible, settingsOffered, tapInstalled, missedReadyArm,
                   unexplainedDenial, unnecessaryRequest, overlappedSettingsGuide>>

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
NoSettingsGuideOverlap == ~overlappedSettingsGuide

Invariant ==
    /\ RequestAtMostOnce
    /\ ReadyArmAlwaysAttempts
    /\ DeniedFailureExplained
    /\ NoUnnecessaryInputMonitoringRequest
    /\ NoSettingsGuideOverlap

EventuallyWorksWhenReady ==
    PermissionReady ~> tapInstalled
=============================================================================
