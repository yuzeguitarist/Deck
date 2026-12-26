------------------------ MODULE ShortcutPermissions ------------------------
EXTENDS Naturals

CONSTANTS Bug

\* Everyone who can have Deck: every version since 1.0.0 on every macOS since 14, with every state of the two permissions that
\* the shortcuts can depend on, and every order of updates, answers and changes in System Settings.
\*
\* Where macOS is undocumented or differs between releases, the model takes neither side: the variables of `system` have every
\* value, and may change with an update of macOS. Only what was measured on macOS 27 is fixed: a monitor of the modifier keys
\* needs no permission there.
\*
\* Bug = "none"              : this version
\* Bug = "tap-only"          : the double taps depend on the event tap alone, as in 1.4.9
\* Bug = "trust-enabled-tap" : the monitor stands in only for a tap that macOS calls disabled
\* Bug = "trust-prompt"      : counts on the prompt of macOS for Input Monitoring, which macOS 27 can leave out
\* Bug = "ask-every-launch"  : forgets with the process that the person was told
\* Bug = "keep-entry"        : opens System Settings without removing the entry of another signature
\* Bug = "try-in-vain"       : tries a tap without any permission, as every version up to 1.4.9

\* Versions with the same signature and the same way to listen are one.
Versions == {"1.0.0-1.4.2", "1.4.3-1.4.5", "1.4.6-1.4.7", "1.4.8", "1.4.9", "this"}
Signature(v) == IF v \in {"1.0.0-1.4.2", "1.4.3-1.4.5"} THEN "old" ELSE "new"

Systems == [
    release : {"14-26", "27.0-27.2", "27.3"},
    monitorNeedsControl : BOOLEAN,  \* The monitor of the modifier keys needs the permission to control apps
    flagsNeedListen : BOOLEAN,      \* A listening tap for modifier keys needs Input Monitoring besides that
    keysNeedListen : BOOLEAN,       \* A tap for other keys needs Input Monitoring besides that
    refusalWins : BOOLEAN,          \* A refused or outdated Input Monitoring entry outweighs the permission to control apps
    silent : BOOLEAN,               \* A tap that is told nothing is still called enabled
    prompts : BOOLEAN               \* macOS prompts for Input Monitoring
]
Possible(s) ==
    /\ s.release # "14-26" => ~s.monitorNeedsControl
    /\ s.release = "14-26" => s.prompts
    /\ s.keysNeedListen \/ ~s.flagsNeedListen

\* An entry of System Settings holds for the signature that it was made with.
Answers == {"none", "denied", "limited", "granted"}
Entries == [answer : Answers, signature : {"old", "new"}]
NoEntry == [answer |-> "none", signature |-> "new"]
Normal(e) == IF e.answer = "none" THEN NoEntry ELSE e

VARIABLES
    system,
    version,
    control,       \* Accessibility, Device Control and Data Access, or System & App Protection Override
    listen,        \* Input Monitoring
    requested,     \* This process asked macOS for Input Monitoring
    offered,       \* This process explained Input Monitoring
    offeredInUse,  \* This process explained it to a person who was using the keys
    remembered,    \* The preferences say that it was explained
    unasked,       \* How often it was explained to a person who only pressed modifier keys, since it last worked
    isSettled      \* The person wants the shortcuts to work and changes nothing else from here on

vars == <<system, version, control, listen, requested, offered, offeredInUse, remembered, unasked, isSettled>>
process == <<requested, offered, offeredInUse>>

Holds(e, v) == e.signature = Signature(v)
MayControl(v) == control.answer = "granted" /\ Holds(control, v)
MayListen(v) == listen.answer = "granted" /\ Holds(listen, v)
IsRefused(v) == listen.answer # "none" /\ ~MayListen(v)
ControlIsEnough(v) == MayControl(v) /\ ~(system.refusalWins /\ IsRefused(v))

HearsFlags(v) == MayListen(v) \/ (ControlIsEnough(v) /\ ~system.flagsNeedListen)
HearsKeys(v) == MayListen(v) \/ (ControlIsEnough(v) /\ ~system.keysNeedListen)
Monitors(v) == ~system.monitorNeedsControl \/ MayControl(v)

\* The double tap of Option or Command, for a person who turned it on.
DoubleTapWorks(v) ==
    CASE v \in {"1.0.0-1.4.2", "1.4.3-1.4.5", "1.4.6-1.4.7"} -> MayControl(v)
      [] v = "1.4.8" -> HearsFlags(v)
      [] v = "1.4.9" -> HearsKeys(v)
      [] v = "this" ->
            \/ HearsKeys(v)
            \/ /\ Bug # "tap-only"
               /\ ~(Bug = "trust-enabled-tap" /\ system.silent)
               /\ Monitors(v)

\* Queue paste, Paste Stack, typing paste and Cursor Assistant take keys away from other apps and send some of their own.
TakesKeys(v) == MayControl(v) /\ (MayListen(v) \/ (~system.keysNeedListen /\ ControlIsEnough(v)))
KeysWork(v) ==
    CASE v \in {"1.0.0-1.4.2"} -> TakesKeys(v)
      [] v \in {"1.4.3-1.4.5", "1.4.6-1.4.7", "1.4.8", "1.4.9"} -> TakesKeys(v) /\ HearsFlags(v)
      [] v = "this" -> TakesKeys(v) /\ (HearsFlags(v) \/ Monitors(v))

Init ==
    /\ system \in {s \in Systems : Possible(s)}
    /\ version \in Versions
    /\ control \in {Normal(e) : e \in Entries}
    /\ control.answer = "limited" => system.release = "27.3"
    /\ listen \in {Normal(e) : e \in {x \in Entries : x.answer # "limited"}}
    /\ requested = FALSE /\ offered = FALSE /\ offeredInUse = FALSE
    /\ remembered = FALSE /\ unasked = 0 /\ isSettled = FALSE

NewProcess == requested' = FALSE /\ offered' = FALSE /\ offeredInUse' = FALSE

\* Updates skip versions, and people go back to old ones.
Install ==
    /\ ~isSettled
    /\ version' \in Versions
    /\ NewProcess
    /\ UNCHANGED <<system, control, listen, remembered, unasked, isSettled>>

Relaunch ==
    /\ NewProcess
    /\ UNCHANGED <<system, version, control, listen, remembered, unasked, isSettled>>

UpdateMac ==
    /\ ~isSettled
    /\ system' \in {s \in Systems : Possible(s)}
    /\ system.release = "27.0-27.2" => system'.release # "14-26"
    /\ system.release = "27.3" => system'.release = "27.3"
    /\ NewProcess
    /\ UNCHANGED <<version, control, listen, remembered, unasked, isSettled>>

\* The person removes the entry and adds or refuses Deck again, now with its present signature.
Change(e, answers) == [answer : answers, signature : {Signature(version)}] \cup {NoEntry}
ChangeControl ==
    /\ ~isSettled
    /\ \E e \in Change(control, {"denied", "granted"} \cup IF system.release = "27.3" THEN {"limited"} ELSE {}) : control' = Normal(e)
    /\ UNCHANGED <<system, version, listen, process, remembered, unasked, isSettled>>
ChangeListen ==
    /\ ~isSettled
    /\ \E e \in Change(listen, {"denied", "granted"}) : listen' = Normal(e)
    /\ UNCHANGED <<system, version, control, process, remembered, unasked, isSettled>>

\* `InputMonitoringPermissionPolicy`, asked when macOS refuses the tap for the keys.
Fails == version = "this" /\ ~KeysWork("this") /\ MayControl("this") /\ ~MayListen("this")
SystemPrompts == Bug = "trust-prompt" \/ system.release = "14-26"
Asks == Fails /\ ~requested /\ listen.answer = "none" /\ SystemPrompts
Offers(inUse) ==
    /\ Fails /\ ~requested /\ ~Asks
    /\ IF inUse THEN ~offeredInUse ELSE ~offered /\ ~(remembered /\ Bug # "ask-every-launch")

\* Up to macOS 26 a tap without any permission makes macOS note a refusal of Input Monitoring.
TriesInVain ==
    /\ Bug = "try-in-vain" /\ system.release = "14-26"
    /\ listen.answer = "none" /\ ~MayControl("this")

Attempt(inUse) ==
    /\ version = "this"
    /\ requested' = (requested \/ Asks)
    /\ offered' = (offered \/ Offers(inUse))
    /\ offeredInUse' = (offeredInUse \/ (inUse /\ Offers(inUse)))
    /\ remembered' = IF KeysWork("this") THEN FALSE ELSE remembered \/ Offers(inUse)
    /\ unasked' = IF KeysWork("this") THEN 0
                  ELSE IF ~inUse /\ Offers(inUse) /\ unasked < 2 THEN unasked + 1 ELSE unasked
    /\ listen' \in IF TriesInVain THEN {[answer |-> "denied", signature |-> "new"]}
                   ELSE IF Asks THEN {listen, [answer |-> "denied", signature |-> "new"]} ELSE {listen}
    /\ UNCHANGED <<system, version, control, isSettled>>

PressModifiers == Attempt(FALSE)
UseKeys == Attempt(TRUE)

Settle ==
    /\ version = "this" /\ ~isSettled
    /\ isSettled' = TRUE
    /\ UNCHANGED <<system, version, control, listen, process, remembered, unasked>>

\* The button of an explanation or of Settings › General. The switch of an entry with another signature changes nothing.
Allow(e) == IF e.answer = "none" \/ e.signature = "new" THEN [answer |-> "granted", signature |-> "new"] ELSE e
Reopened(e) == IF Bug = "keep-entry" THEN Allow(e) ELSE Allow(NoEntry)
AllowControl ==
    /\ isSettled /\ ~MayControl("this")
    /\ control' = Reopened(control)
    /\ UNCHANGED <<system, version, listen, process, remembered, unasked, isSettled>>
AllowListen ==
    /\ isSettled /\ MayControl("this") /\ Fails
    /\ listen' = Reopened(listen)
    /\ UNCHANGED <<system, version, control, process, remembered, unasked, isSettled>>

Next ==
    \/ Install \/ Relaunch \/ UpdateMac \/ ChangeControl \/ ChangeListen
    \/ PressModifiers \/ UseKeys \/ Settle \/ AllowControl \/ AllowListen

Spec == Init /\ [][Next]_vars /\ WF_vars(AllowControl) /\ WF_vars(AllowListen)

\* On macOS 27 the double taps need nothing, and on earlier systems either permission.
DoubleTapNeedsNoLuck ==
    system.release # "14-26" \/ MayControl("this") \/ MayListen("this") => DoubleTapWorks("this")

\* Whatever worked with the same signature works after the update.
NothingBreaks ==
    \A v \in {"1.4.6-1.4.7", "1.4.8", "1.4.9"} :
        /\ DoubleTapWorks(v) => DoubleTapWorks("this")
        /\ KeysWork(v) => KeysWork("this")

ExplainedOnceUnasked == unasked <= 1

Invariant == DoubleTapNeedsNoLuck /\ NothingBreaks /\ ExplainedOnceUnasked

\* A person who uses the keys in vain is told by macOS or by Deck.
UsersAreTold ==
    [][UseKeys /\ Fails => (requested' /\ system.prompts) \/ offeredInUse']_vars

\* Using Deck before the permission to control apps leaves nothing behind that outweighs it later.
LeavesNoRefusal == [][(PressModifiers \/ UseKeys) /\ ~MayControl("this") => listen' = listen]_vars

\* Following the explanations is enough, from every state.
RepairWorks == isSettled ~> KeysWork("this") /\ DoubleTapWorks("this")
=============================================================================
