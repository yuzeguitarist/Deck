// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

nonisolated struct AIToolParameter: Codable, Sendable {
    var type: String
    var description: String
    var enumValues: [String]?
    var defaultValue: AIJSONValue?
    var items: AIToolArrayItems?

    init(
        type: String,
        description: String,
        enumValues: [String]? = nil,
        defaultValue: AIJSONValue? = nil,
        items: AIToolArrayItems? = nil
    ) {
        self.type = type
        self.description = description
        self.enumValues = enumValues
        self.defaultValue = defaultValue
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case type
        case description
        case enumValues = "enum"
        case defaultValue = "default"
        case items
    }
}

nonisolated struct AIToolArrayItems: Codable, Sendable {
    var type: String
    var enumValues: [String]?

    init(type: String, enumValues: [String]? = nil) {
        self.type = type
        self.enumValues = enumValues
    }

    enum CodingKeys: String, CodingKey {
        case type
        case enumValues = "enum"
    }

    func schemaObject() -> [String: Any] {
        var object: [String: Any] = ["type": type]
        if let enumValues, !enumValues.isEmpty {
            object["enum"] = enumValues
        }
        return object
    }
}

nonisolated struct AIToolDefinition: Codable, Sendable {
    var name: String
    var description: String
    var parameters: [String: AIToolParameter]
    var required: [String]
    var needsApproval: Bool

    init(
        name: String,
        description: String,
        parameters: [String: AIToolParameter],
        required: [String] = [],
        needsApproval: Bool = false
    ) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.required = required
        self.needsApproval = needsApproval
    }

    func openAIToolPayload() -> [String: Any] {
        var properties: [String: Any] = [:]
        for (key, value) in parameters {
            var prop: [String: Any] = [
                "type": value.type,
                "description": value.description
            ]
            if let enumValues = value.enumValues, !enumValues.isEmpty {
                prop["enum"] = enumValues
            }
            if let defaultValue = value.defaultValue {
                prop["default"] = defaultValue.foundationObject
            }
            if let items = value.items {
                prop["items"] = items.schemaObject()
            }
            properties[key] = prop
        }

        return [
            "type": "function",
            "function": [
                "name": name,
                "description": description,
                "parameters": [
                    "type": "object",
                    "properties": properties,
                    "required": required
                ]
            ]
        ]
    }

    func anthropicToolPayload() -> [String: Any] {
        var properties: [String: Any] = [:]
        for (key, value) in parameters {
            var prop: [String: Any] = [
                "type": value.type,
                "description": value.description
            ]
            if let enumValues = value.enumValues, !enumValues.isEmpty {
                prop["enum"] = enumValues
            }
            if let defaultValue = value.defaultValue {
                prop["default"] = defaultValue.foundationObject
            }
            if let items = value.items {
                prop["items"] = items.schemaObject()
            }
            properties[key] = prop
        }

        return [
            "name": name,
            "description": description,
            "input_schema": [
                "type": "object",
                "properties": properties,
                "required": required
            ]
        ]
    }
}
