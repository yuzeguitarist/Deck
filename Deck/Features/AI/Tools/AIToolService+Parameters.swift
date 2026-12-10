// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIToolService {
    static func decodeObjectValue(_ value: AIJSONValue) -> [String: AIJSONValue]? {
        switch value {
        case .object(let object):
            return object
        case .string(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let decoded = decodeJSONString(trimmed),
                  case .object(let object) = decoded else {
                return nil
            }
            return object
        default:
            return nil
        }
    }

    static func decodeJSONString(_ raw: String) -> AIJSONValue? {
        guard let data = raw.data(using: .utf8),
              let jsonObject = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return AIJSONValue.from(any: jsonObject)
    }

    static func parseBool(_ value: AIJSONValue?) -> Bool? {
        guard let value else { return nil }
        switch value {
        case .bool(let bool):
            return bool
        case .number(let number):
            return number != 0
        case .string(let text):
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes", "on":
                return true
            case "false", "0", "no", "off":
                return false
            default:
                return nil
            }
        default:
            return nil
        }
    }

    static func normalizeKeys(_ object: [String: AIJSONValue]) -> [String: AIJSONValue] {
        // Sort deterministically before folding case-colliding keys to avoid dictionary-order nondeterminism (AI-09).
        Dictionary(
            object.sorted { $0.key < $1.key }.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    static func safeIntegerString(from number: Double) -> String? {
        guard number.isFinite else { return nil }
        guard let integer = Int64(exactly: number.rounded()) else { return nil }
        return String(integer)
    }

    static func stringValue(in object: [String: AIJSONValue], keys: [String]) -> String? {
        for key in keys {
            guard let value = object[key.lowercased()] else { continue }
            switch value {
            case .string(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            case .number(let number):
                if let formatted = safeIntegerString(from: number) { return formatted }
            default:
                continue
            }
        }
        return nil
    }

    static func intValue(in object: [String: AIJSONValue], keys: [String]) -> Int? {
        for key in keys {
            if let value = object[key.lowercased()]?.intValue {
                return value
            }
        }
        return nil
    }

    static func parseCompareOp(_ raw: String?) -> RuleCondition.CompareOp? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }

        switch raw {
        case ">", "gt", "greater_than", "greaterthan":
            return .greaterThan
        case "<", "lt", "less_than", "lessthan":
            return .lessThan
        case "=", "eq", "equals":
            return .equals
        default:
            return nil
        }
    }
}
