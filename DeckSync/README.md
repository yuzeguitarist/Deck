# DeckSync

The sync engine of Deck for Mac and Deck for iPhone. Any number of devices take part, and none
of them is special.

| Folder in `Sources/DeckSync/` | Contents |
|---|---|
| `Documents/` | The unit of sync and its merge rule, the clock, the typed views of clips, tags and devices, and originals in memory or in files |
| `Wire/` | The binary format |
| `Crypto/` | Algorithms, the suites that they form, and which of them are in use |
| `Vault/` | The key of a person's iCloud, sealing, and how several devices come to one key |
| `Identity/` | Who a device is, what it remembers of others, and where it keeps its secrets |
| `Replica/` | What a device knows, in one SQLite file |
| `Cloud/` | iCloud: documents through `CKSyncEngine`, large data, and messages |
| `Nearby/` | Direct connections over the network and Bluetooth |
| `Pairing/` | Joining without iCloud, with a code |
| `Relay/` | Requests from a phone to the AI of a Mac |

`Sources/DeckPQ/` has algorithms in C from other projects, unchanged. `upstream/MANIFEST` names the
repository, commit and hash of every file, and `upstream/check` compares them.

## Documents

A document is a map from field to value with a stamp for each field, and the stamp of the last
delete. Two versions of a document are joined: the newest value of each field stays, and
everything older than the delete goes. The result does not depend on the order, so a document
can arrive over several channels, late and more than once.

The id of a clip is the hash of its content. The same text copied on two devices is one clip.

## Direct connections

Two connected devices bring their replicas together completely, without iCloud and also with what
one of them heard from a third. Each stores how far it has read the changes of the other, in the
same transaction as the documents, and the next connection goes on from there. A file that was
replaced by an older copy or a new one is noticed, and everything begins anew. When there is much to
send, the other device first gets eight bytes for each version and picks those that it does not have.
Even an empty catch-up ends with a place, committed with the last page. While a page is
incomplete the receiver has no new place. On Bluetooth a large document can wait briefly
for iCloud so small clips go first. If iCloud stops working, or after 1.5 seconds even if
the sender still has service, the sender offers the missing range again (`Spec/CatchUp.tla`).

| | Network | Bluetooth LE |
|---|---|---|
| Found by | Bonjour, also between two devices without a common network | Advertisement of a Mac |
| Carried by | TCP | An L2CAP channel without pairing |
| Who calls | Of two devices the one with the smaller random name | An iPhone or iPad calls Macs. Of two Macs the one with the smaller name |
| One frame | 64 KB | 4 KB |
| Largest original of a clip | 2 GB, as in iCloud | 8 MiB |
| An original that was cut off | Resumes from the contiguous prefix, across sources only with a whole-file digest | The same |
| Documents sent first while iCloud works | All | Up to 16 KiB |

The sender opens and checks an original separately so that text can pass it. A request
names the copy and a half-open byte range. With a whole-file digest and at least 8 MiB
left, two awake network peers of comparable speed can supply disjoint ranges. This is
disabled in Low Power Mode. If one falls behind, the other can finish its range. Only
a closed, contiguous prefix can change sources. The receiver checks the whole file
before handing it to the app. A failed source stays available as a last resort.

Above 2 MiB iCloud gets a chance before Bluetooth while both apps are in the foreground
on a standard network. Bluetooth goes first on expensive or constrained paths and
during background wakes. A new nearby source can supply a missing original without
restarting the Mac's iCloud retry schedule.

Names on the network and all ids over Bluetooth come from a shared secret and the day. Others see
random letters that change every day.

When both ways work, each device asks to be told over the network. Encrypted receipts
batch up to 16 committed versions for up to 8 ms. If the reverse exchange has an
empty page ready, its checkpoint travels with the receipts in one frame. The first
reply goes at once. During a burst a later page can replace a pending checkpoint
only when it covers the same prefix of the same run. Only the checkpoint advances
that exchange. If a local clip of at most 4 KiB
without an original still lacks a receipt, the sender can repeat it once over Bluetooth
without a checkpoint. The wait starts at 650 ms. After three samples it uses the time
through the peer's commit, its variation, the size and recent misses, within 180–1400 ms.
A late network receipt within that limit still updates the timing estimate. The miss
still counts and the same copy cannot trigger a second backup.

When the network ends, Bluetooth continues from the last checkpoint. The Mac rings a doorbell, a characteristic
with notifications, for every change, at most every ten seconds while the phone is there. A phone is rung also when
it said that it is in front: the system may have stopped its app since. A ring is answered when the phone, in the
background, confirms the current prefix. A visit counts as a ring that needs this answer: the phone can stop before
older clips have arrived. An explicit check, a message and an original that is missing are answered by
a visit that the phone ends by itself. While a ring is not answered and the phone is not there, the Mac rings again
after one second, and up to seven times with twice the pause each time. If it still does not have everything after that,
a change is worth one ring until it does. Going to the background, the phone is asked for that confirmation, and a
phone that had everything when it came needs none. The Mac rings at most six times for an original that does not come, and not
for one that is too large for Bluetooth.
On entering the background, the app gives the last exchange up to five seconds.
The last connection to close ends the wait. A late handshake cannot reopen a
network route outside a wake.
If the bell arrives just as the channel closes,
the phone opens another one. The iPhone checks the subscription separately
from the data channel and closes quiet channels while in the background. The system can stop
its app before that. The Mac then closes the channel after five seconds of silence, because the
app would answer the next bell only by closing it. During a wake it can
look for known peers on both transports for up to eight seconds. It returns early once it
has caught up and both directions have gone quiet. A Mac searches for other Macs for ten seconds at a time with
pauses of up to five minutes, and nobody searches when all known devices are connected.
When Deck on the Mac starts, it offers its services for three seconds before it advertises them.
The system of a phone that is connected to the Mac already hears of them with a delay, and Deck
on the phone asks it only once.

## Beginning a connection

Both devices have a shared secret: the key of the person's iCloud, the key that a device got when it
was paired, or for one connection the secret of a pairing code.

| | From | Contents |
|---|---|---|
| 1 Call | Caller | Version 4, its suites, 32 random bytes, tags of secrets that it keeps for known devices filled up with random ones, a code under the shared secret for each hash function |
| 2 Answer | Host | Its suites, the chosen one, 32 random bytes, which tag it knows or none, a code over 1 and 2 |
| 3 Offer | Caller | A new public key for each key agreement of the suite, a code over 1 to 3 |
| 4 Accepted | Host | A ciphertext for each, a code over 1 to 4 |
| 5 Identity | Host, then caller | Its id, its public keys, and a signature of each algorithm over the transcript, its role and its keys. Encrypted |

With a known tag 3 to 5 are left out. The first meeting takes 162 KB, every later beginning 247 bytes.

Codes are HMACs under keys derived from the shared secret. Whoever does not have it gets no answer,
and no public key is made or used for them. Until somebody has shown that they have it, they get five
seconds and 1 KB. Eight of them can wait at a time.

The secrets of all key agreements are put one after the other into HKDF-Extract, with a key derived
from the shared secret as the salt. The keys of both directions come from the result with HKDF-Expand.
The hash of messages 1 to 4, with all public keys and ciphertexts, is in their labels. To get the keys
one has to know the shared secret and every secret of the agreements.

After that every frame takes the next key of a chain, and the one before is dropped.

**The next connection.** Both devices keep a secret for it. A connection takes the newest that both
have, and its keys come from that, the shared secret and both random numbers. Then both go one step
further: each stores the next secret, says so, and drops the older one when it hears that the other
has stored it too. After an agreement that is older than a day, the caller runs all key agreements
again inside the connection, and the result is mixed into the next secret.

**Identity.** Each device has one key for every signature algorithm. The one for ML-DSA is in the
Secure Enclave where that is possible. Others remember the keys under which they met a device. One that
says to be it with other keys is refused, unless the old keys have signed the new ones.

**Pairing.** A device shows a code with a random secret of 256 bits and the fingerprint of its keys.
Another device scans it, finds it by names that come from the secret, and connects with it as the
shared secret, without tags, so that the two run the whole agreement. It goes on only if the host
has signed this connection with the keys of the fingerprint. The first guest takes the offer and gets
the key that the paired devices share. A host that has none makes it then and stores it before it is
sent, so a code that nobody took pairs nothing. The host cannot tell whether the key arrived, so it is
paired from then on, also when the connection ends before and the guest gives up. The offer ends when
the guest thanks, after five minutes, or when the code is closed.

## Suites

| Suite | Key agreements | Signatures | Hash | Cipher |
|---|---|---|---|---|
| `0101` | X25519, ML-KEM-1024, FrodoKEM-1344-AES | ML-DSA-87 and SLH-DSA-SHA2-256f | SHA-384 | AES-256-GCM |
| `0102` | The same | The same | SHA-384 | ChaCha20-Poly1305 |
| `0201` | For iCloud: none | None | SHA-384 | AES-256-GCM |
| `0202` | For iCloud: none | None | SHA-384 | ChaCha20-Poly1305 |

| Algorithm | From |
|---|---|
| X25519, AES-GCM, ChaCha20-Poly1305, HKDF and HMAC | CryptoKit |
| ML-KEM-1024 and ML-DSA-87 | CryptoKit on macOS 26 and iOS 26, before that mlkem-native and mldsa-native |
| FrodoKEM-1344-AES with salt | PQCrypto-LWEKE, with AES from CommonCrypto |
| SLH-DSA-SHA2-256f | slhdsa-c |

Handshake, identity and sealing are written against a suite and know no algorithm. Two devices use
the strongest suite that both have, and both work that out from the lists of 1 and 2.

| To | Do |
|---|---|
| Add an algorithm | One type that conforms to `KeyAgreement`, `SignatureScheme`, `KeyDerivation` or `Cipher`, and a suite with a new number in `CryptoProfile.registry`. Numbers from `0100` are for key agreements that are based on codes; there is none yet. |
| Bring a suite into use | For iCloud a release that accepts it, and a later one that offers it. Then no device meets a record that it cannot read. For connections it can be offered at once. |
| Retire a suite | Move it from `offered` to `accepted`. For iCloud all records are then sealed again in the background, fifty at a time. Later take it out of both, and leave it in the registry. |

| An old device | What happens |
|---|---|
| Does not know a suite that others offer | Connections use the best one that it has in common with them. A record that it cannot read is kept until it has a newer Deck. |
| Has only a suite that others refuse | It does not connect until it has a newer Deck. |
| Kept a secret of a retired suite | It is not used. The two devices run the whole agreement again and recognize each other by their keys. |
| Lacks a key for a new signature algorithm | It makes one and signs it with those that it has. |

## iCloud

| Field of a record | What can be seen |
|---|---|
| Record name | An HMAC. It is the same on all devices and does not lead back to the content. That of a part of an original is made of the clip, the stamp of the copy and the number of the part. |
| `body` | Version, suite, id of the key, a random nonce and ciphertext, padded to one of a few lengths. All parts of an original but the last have the same length. |
| `suite` of a `Blob` | The same number as in `body` |
| Record type | `Sealed`, `Blob` for each part of an original, `Message` or `Vault` |
| `body` of the record `claim` | Which key counts, how devices get it, which older ones still have zones, and how often that changed. Keys are named by a hash. |

An original of up to 2 GB is a row of parts of 16 MiB, each sealed on its own under its own name, so that it
cannot be moved to another place, copy or clip. A device saves up to two parts at a time and counts the
unbroken run of saved parts from the start. An upload that was cut goes on from there, and a download goes on
from the parts that its file has. A reader takes the parts of another device while that one still sends
them, and waits for the next one as long as iCloud got one of them in the last ten minutes. When a download
is complete, what other ways brought of the same clip is deleted. When one begins, so are the files of
copies that were replaced or deleted, and those that did not grow for a week. When iCloud has no room for an
original, only originals of that size or larger wait, for an hour or until iCloud takes another one.

On macOS and iOS, `CloudOriginals` checks the current path before each step. The newest eligible copy goes first.
The byte budget below applies to the sum of local single-part originals before sealing. A larger original
goes on its own. Low Data Mode takes precedence even on Wi-Fi.

| Network path | Single-part originals per request | Concurrent parts of a larger original |
| --- | --- | --- |
| Standard | Up to 16 within 2 MiB | 2 |
| Expensive or requires a connection | Up to 2 within 256 KiB | 1 |
| Low Data Mode | 1 | 1, with originals over 100 MB deferred |
| Offline or awaiting the first path | No new uploads | 0 |

For three seconds after a connection returns, the sender starts with smaller batches
and spaces out original uploads. Documents can start immediately. Overlapping pulls
share a single follow-up fetch. A cancelled read releases the queue even when the
old request is still in flight. Its reply cannot advance the token. A brief network failure can retry the interrupted page
once, respecting a server delay of up to five seconds. Longer delays skip the fast retry.

On an expensive or constrained path, an awake sender can wait up to 30 seconds from the
first receipt to batch a small group of local copies. Every other device in the replica
must be connected and have acknowledged each current version. An original needs a receipt
after verification and installation. Unknown coverage, changes of peers or path and an
explicit push let iCloud proceed. The records stay in the outbox until iCloud confirms them.

Each original still has its own record. A non-atomic CloudKit save can succeed for some records and fail
for others. Only confirmed records of the current copy and upload round count. A change of path affects
the next step. A batch that exceeds a server limit falls back to single saves, and a server retry delay
survives reconnection. Documents, nearby transfers and requested downloads have their own schedules.

Every key has zones of its own. There are two ways for a device to get the key:

| Mode | Where the key is |
|---|---|
| `automatic` | In iCloud Keychain, which is end-to-end encrypted |
| `pairedOnly` | On each device alone. It goes to another one only over a direct connection, and only if that device was known before or has joined with a code. |

A change to `pairedOnly` makes a new key. The person chooses the devices that get it without a code,
among those that this device has met: `CloudLink.keyGuests` names them. Only they do, from this device
or from another one that has it: the list goes along with the key and names each device by the
fingerprint of its keys. A device that somebody added with the old key is not on the list, whether the
person sees it or not.

The record `claim` changes only if nobody else has changed it. Then everything is sealed with the new
key. The old zones are read once more and deleted when all of it is saved and an hour has passed, in which
every device that still used the old key had to look at the claim. After that the old key leaves iCloud
Keychain. For 90 days a device on the list that knows only the old one can still connect directly, and
gets the new one.

**Proofs.** Whoever is in the iCloud account can write the claim and put keys into iCloud Keychain. So
every claim that replaces another one has a code under the key that it replaces, over the key and mode
before, the key and mode after, and a number that only grows. The last 16 of these are in the record, and
the whole has a code under the key that counts. A device follows a claim only over an unbroken row of them
from the one that it knows. It stores what is proven, so a later claim cannot lead it back.

Without that row the device keeps its key, writes nothing to iCloud, and reports `claimChanged`. It goes
on when one of these happens:

- The right record is back.
- A device gives it the key directly over a connection under the paired key that this one follows.
- The person joins another device with a code.
- The person turns sync on again. With `pairedOnly` the device then writes its own claim again. With
  `automatic` it takes the one in iCloud.

A device that syncs for the first time takes the claim that it finds.

## What protects against what

| Threat | Protection |
|---|---|
| Somebody records everything and can break X25519 later | ML-KEM-1024, FrodoKEM-1344 and the shared secret. Every one of them would have to fall as well. |
| A weakness in lattices with structure | FrodoKEM, which has none, and the shared secret, which needs no such assumption. For signatures SLH-DSA, which needs only a hash function. |
| Somebody in between, or one who wants a weaker suite | The codes over everything that was said, and both signatures |
| A device is stolen later | Keys of earlier frames and secrets of earlier connections are gone |
| A device was open to somebody for a while | Fresh secrets once a day, from the next connection on |
| The shared secret leaks | Devices that know each other are recognized by their keys. A new device that has the secret is accepted, so the key of iCloud is worth as much as iCloud Keychain, or as the devices that have it. |
| Somebody sees a pairing code | They can take the offer before the right device does. Then that one is told that the code was used. They cannot pass themselves off as the host. |
| Apple, or somebody in the iCloud account | They see what the table of records says, and when something changes. In `automatic` the content is as safe as iCloud Keychain. A device that has followed `pairedOnly` never uses a key that they have, until the person puts the paired key into iCloud Keychain. |

Limits:

- mlkem-native and mldsa-native are checked by their projects for memory safety with a model checker.
  slhdsa-c calls itself work in progress and not for production, and PQCrypto-LWEKE was made for
  experiments. Both give the official known answers. Nobody outside has reviewed how Deck puts all of
  this together.
- Time and size of what is sent can be seen, the size only roughly: that of an original in steps of 16 MiB and
  a padded rest.
- Whoever controls the database in iCloud can delete records, hold them back, and show a device an older
  state. Older documents do not undo newer ones, and a device notices an older claim than the one that it
  knows. A device that was away may not hear of a change for as long as they like, and a new one may see
  only what they let it see.
- In `automatic` whoever has the key can also make the proofs. A device that has not heard of the change
  to `pairedOnly` can be led to another key with the old one.
- If all devices with a `pairedOnly` key are lost, nobody can read what is in iCloud.
- A device that was removed or not chosen keeps what it has. One that was paired stays connected nearby
  until the pairing is given up.

## Checks

```sh
swift test
Spec/check
Sources/DeckPQ/upstream/check
```

The tests use no network, no radio, no Keychain and no iCloud, apart from TCP connections on the
loopback interface. `DECK_BENCHMARKS=1 swift test` also runs the measurements, which print how long
things take. `Tests/DeckSyncTests/Vectors/` has the official known answers of FrodoKEM, ML-KEM,
ML-DSA and SLH-DSA and says where they come from.

`Interop/check` syncs the engine of the checkout, as a Mac, with the engine of every published Deck for iPhone. Those
are named by commit in `Interop/releases`: add a line with each release. The devices are processes with the real
handshake and the real Bluetooth finder, and `SIGSTOP` does to the phone what iOS does to an app in the background.
`Interop/check --mac <commit>` puts an older engine on the Mac. With `90e2941b` seven of the nine scenarios fail.

`Spec/` has TLA+ models. `Spec/check` runs the TLC model checker (Java 17 or newer) on every
configuration. Configurations named `*-bug-*` contain a mistake on purpose and have to fail. The Swift
tests take the steps of the models in random order on the real code.

| Model | Properties |
|---|---|
| `Replica` | Nothing that was written is lost, also while old tombstones are removed and records are sealed again with another suite. A device with nothing to send can be lost without loss. Deleted clips do not come back, also not from a device that was away for long. All devices show the same in the end. |
| `Direct` | A device has everything up to the place from which the next connection goes on, also after a file was replaced by an older copy. Two connected devices have the same in the end. |
| `Blobs` | When all is done, every part of the data of every clip is in iCloud, and no other part is, also when iCloud lost everything while parts were on their way. A file that a reader puts together has every part of one copy and of no other. |
| `Upload` | Two originals share a request only when the path allows it. Partial or stale replies cannot confirm unsaved work. With a suitable path and eventual success, retries empty the queue. |
| `Delivery` | A slow original cannot block new copies or lose a change made during a read. |
| `Deferral` | Only receipts for the current version from every known peer can delay a pending upload, and the wait ends. |
| `Receipts` | Combining a receipt with a checkpoint preserves both the receipt and the contiguous prefix. |
| `Ranges` | A resumed download has no holes. Publication requires all bytes and a successful check. |
| `Wake` | A local wake works while iCloud stalls. Old receipts cannot suppress newer changes or manual checks. |
| `Bell` | A phone whose app the system stops at any moment, also with an open channel, before it said that it goes to the background, or right after the bell, gets every copy, and gives what it kept when somebody looks. Once it has said that it goes to the background, it does not look connected for good. |
| `Return` | A phone comes back after Deck on the Mac started again, although it asks only once. |
| `Missing` | A nearby visit can supply an original while leaving the next cloud retry intact. |
| `Vault` | Devices that start at the same time use one key. The key that counts is stored before it counts. |
| `Switch` | When the key is replaced, all devices end with one key, and what a device has saved stays where others find it. The key of the paired mode was never in iCloud Keychain, and only chosen devices get it without a code. Somebody who writes any claim and any key into iCloud, and knows every key that was ever in its keychain, does not bring a device that has followed the paired mode to seal with a key that they have. |
| `Resume` | Two devices that have met always have a secret in common. One that belongs to a connection that is over does not come back. |
| `Pairing` | At most one guest gets the key, and a guest that lost the answer can ask again. The host is paired only once a guest took the code, also if the key did not arrive, and keeps every key that it gave. |
| `Relay` | A request runs at most once, and only within ten minutes after the person asked, also when they tried again. An answer counts only for the question it was given to. Every request ends for the person, or shows that it was not sent so that they can try again, also when the system ended the app on the phone in between. One that the person stopped ends also when it was not sent, and the phone counts a request as over only when the Mac no longer answers it. The person is told of each question once. A question goes out also while nobody looks at the phone. The Mac takes only the phone's word for whether somebody looks. While somebody does, the Mac ends up knowing it, also when no channel took a message about it, and while nobody does, so does a Mac that may answer a request, also when the system ended the app while somebody looked, once it launches the app again. |
