// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension PasteMigrationAdapter {
    /// Helper that resolves references inside an `NSKeyedArchiver` property list.
    ///
    /// Many archived plists use `$objects` + `$top` with UID references (typically `{"CF$UID": n}`).
    /// This resolver maps those references back to concrete objects in the `$objects` array.
    private struct KeyedArchiveResolver {
        let objects: [Any]

        func resolve(_ value: Any?) -> Any? {
            guard let value else { return nil }
            if let index = uidIndex(from: value), index < objects.count {
                return objects[index]
            }
            return value
        }

        func resolveArray(_ value: Any?) -> [Any] {
            guard let resolved = resolve(value) else { return [] }
            if let array = resolved as? [Any] {
                return array.compactMap { resolve($0) }
            }
            if let dict = resolved as? [String: Any],
               let objects = dict["NS.objects"] as? [Any] {
                return objects.compactMap { resolve($0) }
            }
            return []
        }

        func resolveDictionary(_ value: Any?) -> [AnyHashable: Any] {
            guard let resolved = resolve(value) as? [String: Any] else { return [:] }
            if let keys = resolved["NS.keys"] as? [Any],
               let objects = resolved["NS.objects"] as? [Any] {
                var result: [AnyHashable: Any] = [:]
                for (keyRef, valueRef) in zip(keys, objects) {
                    guard let key = resolve(keyRef) as? AnyHashable else { continue }
                    result[key] = resolve(valueRef)
                }
                return result
            }
            return resolved
        }

        /// Attempts to extract the object-table index from a keyed-archive UID representation.
        ///
        /// We prefer the stable dictionary form `{"CF$UID": NSNumber}`. Some systems may bridge UID to
        /// a private ObjC type; we handle that conservatively without depending on SDK-specific nested types.
        private func uidIndex(from value: Any) -> Int? {
            // In binary plists produced by NSKeyedArchiver, UIDs most commonly round-trip as:
            // { "CF$UID": <NSNumber> }. Prefer this stable representation.
            if let dict = value as? [String: Any],
               let num = dict["CF$UID"] as? NSNumber {
                return num.intValue
            }

            // On some systems the UID may be bridged to a private ObjC type. Avoid hard-coding
            // SDK-specific nested types like `NSKeyed(Un)archiver.UID`.
            if let obj = value as? NSObject {
                let className = NSStringFromClass(type(of: obj))
                if className.range(of: "UID", options: .caseInsensitive) != nil {
                    // Sometimes this private UID object is NSNumber-like.
                    if let num = obj as? NSNumber {
                        return num.intValue
                    }
                    // As a fallback, try to read a `value` field via reflection (safe, no KVC).
                    let mirror = Mirror(reflecting: obj)
                    for child in mirror.children {
                        guard let label = child.label else { continue }
                        if label == "value" || label == "_value" {
                            if let int = child.value as? Int { return int }
                            if let num = child.value as? NSNumber { return num.intValue }
                        }
                    }
                }
            }

            return nil
        }
    }

    /// Decodes Paste’s archived pasteboard payload into a list of pasteboard-item dictionaries.
    ///
    /// Paste stores pasteboard items as a keyed-archive plist blob. Each item contains a `types` list
    /// and a `data` dictionary. We normalize string payloads into UTF-8 `Data` where needed.
    func parsePasteboardItems(_ data: Data?) -> [[String: Data]] {
        guard let data, !data.isEmpty else { return [] }
        let trimmed = stripLeadingMarkerIfNeeded(data)
        guard let plist = try? PropertyListSerialization.propertyList(from: trimmed, options: [], format: nil),
              let root = plist as? [String: Any],
              let objects = root["$objects"] as? [Any],
              let top = root["$top"] as? [String: Any] else {
            return []
        }

        let resolver = KeyedArchiveResolver(objects: objects)
        let rootObject = resolver.resolve(top["root"])
        let candidates = extractRootObjects(from: rootObject, resolver: resolver)
        var results: [[String: Data]] = []

        for candidate in candidates {
            guard let dict = candidate as? [String: Any],
                  dict["types"] != nil,
                  dict["data"] != nil else {
                continue
            }

            let dataDict = resolver.resolveDictionary(dict["data"])
            var payload: [String: Data] = [:]
            for (key, value) in dataDict {
                guard let type = key as? String else { continue }
                if let data = value as? Data {
                    payload[type] = data
                } else if let string = value as? String {
                    payload[type] = Data(string.utf8)
                }
            }

            if !payload.isEmpty {
                results.append(payload)
            }
        }

        return results
    }

    private func extractRootObjects(from root: Any?, resolver: KeyedArchiveResolver) -> [Any] {
        guard let root else { return [] }
        let resolved = resolver.resolve(root) ?? root
        if let dict = resolved as? [String: Any],
           let objects = dict["NS.objects"] as? [Any] {
            return objects.compactMap { resolver.resolve($0) }
        }
        if let array = resolved as? [Any] {
            return array.compactMap { resolver.resolve($0) }
        }
        return [resolved]
    }

    /// Some Paste blobs include a one-byte marker before the binary plist header (`bplist`).
    /// If present, strip it so `PropertyListSerialization` can decode the data.
    private func stripLeadingMarkerIfNeeded(_ data: Data) -> Data {
        guard data.count > 8 else { return data }
        guard data.first == 0x01 else { return data }
        let trimmed = data.dropFirst()
        let header = Data([0x62, 0x70, 0x6C, 0x69, 0x73, 0x74])
        if trimmed.starts(with: header) {
            return Data(trimmed)
        }
        return data
    }

    /// Attempts to decode a URL archived by Paste.
    ///
    /// The archive may store relative or absolute components; we return whichever is present.
    func decodeArchivedURL(_ data: Data) -> String? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let root = plist as? [String: Any],
              let objects = root["$objects"] as? [Any],
              let top = root["$top"] as? [String: Any] else {
            return nil
        }

        let resolver = KeyedArchiveResolver(objects: objects)
        guard let rootObject = resolver.resolve(top["root"]) as? [String: Any] else {
            return nil
        }

        if let relative = resolver.resolve(rootObject["NS.relative"]) as? String {
            return relative
        }
        if let absolute = resolver.resolve(rootObject["NS.base"]) as? String {
            return absolute
        }
        return nil
    }
}
