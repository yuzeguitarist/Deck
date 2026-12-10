--------------------------- MODULE LANProtocolV3 ----------------------------
(***************************************************************************)
(* Models Deck 1.4.8+ redesigned LAN Sharing v3 (breaking 1.4.7):          *)
(* - Multipeer v3: Ed25519 identity key pinning for remembered peers (N03) *)
(*   + Commit-then-Reveal X25519 SAS with local code verification (N02),   *)
(*   directional AEAD envelopes, and monotonic anti-replay sequences.      *)
(* - DirectConnect v3: Role-separated mutual PSK challenge-response (N04), *)
(*   local security policy enforcement (N05), AEAD AAD + exact byte/hash   *)
(*   end commitment + monotonic envelope sequences (N06/N08), and          *)
(*   post-confirmation extraction (N11).                                   *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    Bug \* "none", "unsolicited-verify", "name-trust", "role-reversal", "peer-encrypted-flag", "no-aad", "early-confirm", "replay"

VARIABLES
    \* Multipeer state
    mpState,             \* "idle", "committed", "revealed", "sas_matched", "verified", "sent"
    mpPeerSpoofed,       \* BOOLEAN: connected peer is an active LAN attacker without pinned private key
    mpAutoAccepted,      \* BOOLEAN: victim auto-accepted peer as remembered device
    mpConfirmSent,       \* BOOLEAN: sender transmitted confirmation MAC tag
    mpSASMatchedLocally, \* BOOLEAN: human matched 6-digit SAS locally before releasing confirm tag
    mpLastSeq,           \* 0..2 last accepted Multipeer envelope sequence
    mpReplayAccepted,    \* BOOLEAN: whether a replayed envelope sequence was accepted
    \* DirectConnect state
    dcRole,              \* "server", "client" (role of the local Deck instance on this connection)
    dcPeerKnowsPSK,      \* BOOLEAN: whether remote peer actually possesses the shared PSK
    dcLocalSentChal,     \* BOOLEAN: local side sent challenge to peer
    dcLocalSentResp,     \* BOOLEAN: local side answered a challenge from peer
    dcAuthenticated,     \* BOOLEAN: local side marked connection authenticated
    dcLocalSecureMode,   \* BOOLEAN: local security mode policy
    dcUserConfirmed,     \* BOOLEAN: user confirmed receive prompt
    dcArchiveExtracted,  \* BOOLEAN: archive extracted to LANReceived
    dcStreamDelivered,   \* BOOLEAN: final stream accepted into clipboard
    dcStreamTampered     \* BOOLEAN: attacker reordered/truncated/spliced chunks

vars == <<mpState, mpPeerSpoofed, mpAutoAccepted, mpConfirmSent, mpSASMatchedLocally,
          mpLastSeq, mpReplayAccepted,
          dcRole, dcPeerKnowsPSK, dcLocalSentChal, dcLocalSentResp, dcAuthenticated,
          dcLocalSecureMode, dcUserConfirmed, dcArchiveExtracted,
          dcStreamDelivered, dcStreamTampered>>

Init ==
    /\ mpState = "idle"
    /\ mpPeerSpoofed \in {TRUE, FALSE}
    /\ mpAutoAccepted = FALSE
    /\ mpConfirmSent = FALSE
    /\ mpSASMatchedLocally = FALSE
    /\ mpLastSeq = 0
    /\ mpReplayAccepted = FALSE
    /\ dcRole \in {"server", "client"}
    /\ dcPeerKnowsPSK \in {TRUE, FALSE}
    /\ dcLocalSentChal = FALSE
    /\ dcLocalSentResp = FALSE
    /\ dcAuthenticated = FALSE
    /\ dcLocalSecureMode \in {TRUE, FALSE}
    /\ dcUserConfirmed = FALSE
    /\ dcArchiveExtracted = FALSE
    /\ dcStreamDelivered = FALSE
    /\ dcStreamTampered = FALSE

(* --- Multipeer v3: Remembered peer identity check (N03) --- *)
MPCheckRemembered ==
    /\ ~mpAutoAccepted
    /\ IF ~mpPeerSpoofed THEN
           mpAutoAccepted' = TRUE
       ELSE IF Bug = "name-trust" THEN
           (* N03 bug: trusts peer-claimed deviceId/displayName without Ed25519 signature challenge *)
           mpAutoAccepted' = TRUE
       ELSE
           mpAutoAccepted' = FALSE
    /\ UNCHANGED <<mpState, mpPeerSpoofed, mpConfirmSent, mpSASMatchedLocally, mpLastSeq, mpReplayAccepted,
                   dcRole, dcPeerKnowsPSK, dcLocalSentChal, dcLocalSentResp,
                   dcAuthenticated, dcLocalSecureMode, dcUserConfirmed, dcArchiveExtracted,
                   dcStreamDelivered, dcStreamTampered>>

(* --- Multipeer v3: Commit-then-Reveal SAS state machine (N02 / D06) --- *)
MPStartCommit ==
    /\ mpState = "idle"
    /\ mpState' = "committed"
    /\ UNCHANGED <<mpPeerSpoofed, mpAutoAccepted, mpConfirmSent, mpSASMatchedLocally, mpLastSeq, mpReplayAccepted,
                   dcRole, dcPeerKnowsPSK, dcLocalSentChal,
                   dcLocalSentResp, dcAuthenticated, dcLocalSecureMode, dcUserConfirmed,
                   dcArchiveExtracted, dcStreamDelivered, dcStreamTampered>>

MPRevealAfterChallenge ==
    /\ mpState = "committed"
    /\ mpState' = "revealed"
    /\ UNCHANGED <<mpPeerSpoofed, mpAutoAccepted, mpConfirmSent, mpSASMatchedLocally, mpLastSeq, mpReplayAccepted,
                   dcRole, dcPeerKnowsPSK, dcLocalSentChal,
                   dcLocalSentResp, dcAuthenticated, dcLocalSecureMode, dcUserConfirmed,
                   dcArchiveExtracted, dcStreamDelivered, dcStreamTampered>>

MPSubmitLocalSAS ==
    /\ mpState = "revealed"
    /\ \E sasMatches \in {TRUE, FALSE} :
        IF sasMatches /\ ~mpPeerSpoofed THEN
            /\ mpSASMatchedLocally' = TRUE
            /\ mpConfirmSent' = TRUE
            /\ mpState' = "sas_matched"
        ELSE IF Bug = "early-confirm" THEN
            (* Defect: releasing confirmation MAC before checking SAS locally gives MITM an offline brute-force oracle. *)
            /\ mpSASMatchedLocally' = FALSE
            /\ mpConfirmSent' = TRUE
            /\ mpState' = "sas_matched"
        ELSE
            /\ mpSASMatchedLocally' = FALSE
            /\ mpConfirmSent' = FALSE
            /\ mpState' = "idle"
    /\ UNCHANGED <<mpPeerSpoofed, mpAutoAccepted, mpLastSeq, mpReplayAccepted,
                   dcRole, dcPeerKnowsPSK, dcLocalSentChal,
                   dcLocalSentResp, dcAuthenticated, dcLocalSecureMode, dcUserConfirmed,
                   dcArchiveExtracted, dcStreamDelivered, dcStreamTampered>>

MPReceiveVerifySuccess ==
    /\ (mpState = "sas_matched" \/ (Bug = "unsolicited-verify" /\ mpState = "revealed"))
    /\ (~mpPeerSpoofed \/ Bug = "unsolicited-verify")
    /\ mpState' = "verified"
    /\ UNCHANGED <<mpPeerSpoofed, mpAutoAccepted, mpConfirmSent, mpSASMatchedLocally, mpLastSeq, mpReplayAccepted,
                   dcRole, dcPeerKnowsPSK, dcLocalSentChal,
                   dcLocalSentResp, dcAuthenticated, dcLocalSecureMode, dcUserConfirmed,
                   dcArchiveExtracted, dcStreamDelivered, dcStreamTampered>>

MPSendPayload ==
    /\ mpState = "verified"
    /\ mpState' = "sent"
    /\ UNCHANGED <<mpPeerSpoofed, mpAutoAccepted, mpConfirmSent, mpSASMatchedLocally, mpLastSeq, mpReplayAccepted,
                   dcRole, dcPeerKnowsPSK, dcLocalSentChal,
                   dcLocalSentResp, dcAuthenticated, dcLocalSecureMode, dcUserConfirmed,
                   dcArchiveExtracted, dcStreamDelivered, dcStreamTampered>>

(* Monotonic anti-replay envelope reception after session establishment *)
MPReceiveEnvelope ==
    /\ mpState \in {"verified", "sent"}
    /\ \E seq \in 1..2 :
        IF seq > mpLastSeq THEN
            /\ mpLastSeq' = seq
            /\ mpReplayAccepted' = mpReplayAccepted
        ELSE IF Bug = "replay" THEN
            /\ mpLastSeq' = mpLastSeq
            /\ mpReplayAccepted' = TRUE
        ELSE
            /\ mpLastSeq' = mpLastSeq
            /\ mpReplayAccepted' = mpReplayAccepted
    /\ UNCHANGED <<mpState, mpPeerSpoofed, mpAutoAccepted, mpConfirmSent, mpSASMatchedLocally,
                   dcRole, dcPeerKnowsPSK, dcLocalSentChal, dcLocalSentResp, dcAuthenticated,
                   dcLocalSecureMode, dcUserConfirmed, dcArchiveExtracted, dcStreamDelivered, dcStreamTampered>>

(* --- DirectConnect v3: Role-separated mutual PSK auth (N04) --- *)
DCServerSendChallenge ==
    /\ dcRole = "server"
    /\ ~dcLocalSentChal
    /\ dcLocalSentChal' = TRUE
    /\ UNCHANGED <<mpState, mpPeerSpoofed, mpAutoAccepted, mpConfirmSent, mpSASMatchedLocally, mpLastSeq, mpReplayAccepted,
                   dcRole, dcPeerKnowsPSK,
                   dcLocalSentResp, dcAuthenticated, dcLocalSecureMode, dcUserConfirmed,
                   dcArchiveExtracted, dcStreamDelivered, dcStreamTampered>>

(* Attacker or peer sends challenge to local side. *)
DCReceiveChallenge ==
    /\ (dcRole = "client" \/ Bug = "role-reversal")
    /\ ~dcLocalSentResp
    /\ dcLocalSentResp' = TRUE
    /\ UNCHANGED <<mpState, mpPeerSpoofed, mpAutoAccepted, mpConfirmSent, mpSASMatchedLocally, mpLastSeq, mpReplayAccepted,
                   dcRole, dcPeerKnowsPSK,
                   dcLocalSentChal, dcAuthenticated, dcLocalSecureMode, dcUserConfirmed,
                   dcArchiveExtracted, dcStreamDelivered, dcStreamTampered>>

(* Receive peer authentication proof (HMAC over our challenge + role + transcript). *)
DCCompleteAuth ==
    /\ ~dcAuthenticated
    /\ IF dcPeerKnowsPSK /\ ((dcRole = "server" /\ dcLocalSentChal) \/ (dcRole = "client" /\ dcLocalSentResp)) THEN
           dcAuthenticated' = TRUE
       ELSE IF Bug = "role-reversal" /\ dcLocalSentResp THEN
           (* N04 bug: accepts empty authSuccess without verifying peer's HMAC! *)
           dcAuthenticated' = TRUE
       ELSE
           dcAuthenticated' = FALSE
    /\ UNCHANGED <<mpState, mpPeerSpoofed, mpAutoAccepted, mpConfirmSent, mpSASMatchedLocally, mpLastSeq, mpReplayAccepted,
                   dcRole, dcPeerKnowsPSK,
                   dcLocalSentChal, dcLocalSentResp, dcLocalSecureMode, dcUserConfirmed,
                   dcArchiveExtracted, dcStreamDelivered, dcStreamTampered>>

(* --- DirectConnect v3: Stream integrity (N06/N08), policy (N05), and confirmation (N11) --- *)
DCUserConfirm ==
    /\ ~dcUserConfirmed
    /\ dcUserConfirmed' = TRUE
    /\ UNCHANGED <<mpState, mpPeerSpoofed, mpAutoAccepted, mpConfirmSent, mpSASMatchedLocally, mpLastSeq, mpReplayAccepted,
                   dcRole, dcPeerKnowsPSK,
                   dcLocalSentChal, dcLocalSentResp, dcAuthenticated, dcLocalSecureMode,
                   dcArchiveExtracted, dcStreamDelivered, dcStreamTampered>>

(* Peer sends stream; attacker may tamper chunks/headers or spoof isEncrypted flag. *)
DCReceiveAndDeliverStream ==
    /\ ~dcStreamDelivered
    /\ \E peerClaimedEncrypted \in {TRUE, FALSE}, tampered \in {TRUE, FALSE} :
        LET canSkipConfirm == IF Bug = "peer-encrypted-flag"
                              THEN peerClaimedEncrypted
                              ELSE (dcLocalSecureMode /\ dcAuthenticated /\ peerClaimedEncrypted)
            aadAndCommitOK == IF Bug = "no-aad" THEN TRUE ELSE ~tampered
        IN
        /\ (canSkipConfirm \/ dcUserConfirmed)
        /\ (~dcLocalSecureMode \/ (dcAuthenticated /\ peerClaimedEncrypted))
        /\ aadAndCommitOK
        /\ dcArchiveExtracted' = TRUE
        /\ dcStreamDelivered' = TRUE
        /\ dcStreamTampered' = tampered
    /\ UNCHANGED <<mpState, mpPeerSpoofed, mpAutoAccepted, mpConfirmSent, mpSASMatchedLocally, mpLastSeq, mpReplayAccepted,
                   dcRole, dcPeerKnowsPSK,
                   dcLocalSentChal, dcLocalSentResp, dcAuthenticated, dcLocalSecureMode, dcUserConfirmed>>

Next ==
    \/ MPCheckRemembered
    \/ MPStartCommit \/ MPRevealAfterChallenge \/ MPSubmitLocalSAS \/ MPReceiveVerifySuccess \/ MPSendPayload \/ MPReceiveEnvelope
    \/ DCServerSendChallenge \/ DCReceiveChallenge \/ DCCompleteAuth
    \/ DCUserConfirm \/ DCReceiveAndDeliverStream

Spec == Init /\ [][Next]_vars

(* Invariants *)
NoSpoofedRememberedAutoAccept == mpPeerSpoofed => ~mpAutoAccepted
NoSendToUnverifiedSpoofedPeer == (mpState = "sent") => ~mpPeerSpoofed
NoConfirmTagBeforeLocalSASMatch == mpConfirmSent => mpSASMatchedLocally
NoEnvelopeReplayAccepted == ~mpReplayAccepted
NoAuthWithoutPeerPSK == dcAuthenticated => dcPeerKnowsPSK
NoUnconfirmedPlaintextDelivery ==
    (dcStreamDelivered /\ ~dcLocalSecureMode) => dcUserConfirmed
NoTamperedStreamAccepted == dcStreamDelivered => ~dcStreamTampered
NoExtractBeforeConfirmOrSecureAuth ==
    dcArchiveExtracted => (dcUserConfirmed \/ (dcLocalSecureMode /\ dcAuthenticated))

Invariant ==
    /\ NoSpoofedRememberedAutoAccept
    /\ NoSendToUnverifiedSpoofedPeer
    /\ NoConfirmTagBeforeLocalSASMatch
    /\ NoEnvelopeReplayAccepted
    /\ NoAuthWithoutPeerPSK
    /\ NoUnconfirmedPlaintextDelivery
    /\ NoTamperedStreamAccepted
    /\ NoExtractBeforeConfirmOrSecureAuth
=============================================================================
