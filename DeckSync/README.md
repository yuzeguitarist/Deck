# DeckSync

The sync engine of Deck for Mac and Deck for iPhone. Any number of devices take part, and none
of them is special.

| Folder in `Sources/DeckSync/` | Contents |
|---|---|
| `Documents/` | The unit of sync and its merge rule, the clock, and the typed views of clips, tags and devices |
| `Wire/` | The binary format |
| `Vault/` | The key of a person's devices, sealing, and how several devices come to one key |
| `Replica/` | What a device knows, in one SQLite file |
| `Cloud/` | iCloud: documents through `CKSyncEngine`, large data, and messages |
| `Nearby/` | Direct connections between devices on one network |
| `Relay/` | Requests from a phone to the AI of a Mac |

## Documents

A document is a map from field to value with a stamp for each field, and the stamp of the last
delete. Two versions of a document are joined: the newest value of each field stays, and
everything older than the delete goes. The result does not depend on the order, so a document
can arrive over several channels, late and more than once.

The id of a clip is the hash of its content. The same text copied on two devices is one clip.

## Encryption

All of a person's devices share one random 256-bit key. It is kept in iCloud Keychain, which is
end-to-end encrypted. What goes to iCloud is sealed with AES-256-GCM under keys derived from it.

| Field of a record | What can be seen |
|---|---|
| Record name | An HMAC. It is the same on all devices and does not lead back to the content. |
| `body` | Ciphertext, padded to one of a few lengths |
| Record type | `Sealed`, `Blob`, `Message` or `Vault` |
| `key` of the record `vault` | Which key counts, as a hash |

Only symmetric cryptography is used. Connections between nearby devices derive their keys from
the shared key and two random numbers.

## Checks

```sh
swift test
Spec/check
```

`Spec/` has TLA+ models of the replica, the large data of clips, the key and the requests to the AI. `Spec/check` runs the
TLC model checker (Java 17 or newer) on every configuration. Configurations named `*-bug-*`
contain a mistake on purpose and have to fail. The Swift tests take the steps of the models in
random order on the real code.

| Model | Properties |
|---|---|
| `Replica` | Nothing that was written is lost, also while old tombstones are removed. A device with nothing to send can be lost without loss. Deleted clips do not come back. All devices show the same in the end. |
| `Blobs` | When all is done, the data of every clip is in iCloud, and no other data is. |
| `Vault` | Devices that start at the same time use one key. The key that counts is stored before it counts. |
| `Relay` | A request runs at most once and not after ten minutes. An answer counts only for the question it was given to. Every request has an end that the person sees. |
