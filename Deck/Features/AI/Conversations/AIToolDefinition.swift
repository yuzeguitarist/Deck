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

    static func text(_ description: String, oneOf values: [String]? = nil) -> Self {
        .init(type: "string", description: description, enumValues: values)
    }

    static func number(_ description: String) -> Self {
        .init(type: "integer", description: description)
    }

    static func flag(_ description: String) -> Self {
        .init(type: "boolean", description: description)
    }

    static func list(_ description: String, of type: String) -> Self {
        .init(type: "array", description: description, items: .init(type: type))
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

    init(name: String, description: String, parameters: [String: AIToolParameter] = [:], required: [String] = []) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.required = required
    }

    /// The tool's signature and description for scripts.
    var signature: String {
        let fields = parameters.keys.sorted { (required.contains($0) ? 0 : 1, $0) < (required.contains($1) ? 0 : 1, $1) }.map { name in
            let parameter = parameters[name]!
            let kinds = ["integer": "number", "array": "\(parameter.items?.type == "integer" ? "number" : parameter.items?.type ?? "any")[]"]
            let kind = parameter.enumValues?.map { "\"\($0)\"" }.joined(separator: " | ") ?? kinds[parameter.type] ?? parameter.type
            return "  \(name)\(required.contains(name) ? "" : "?"): \(kind)  // \(parameter.description)"
        }
        return "tools.\(name)(" + (fields.isEmpty ? "" : "{\n\(fields.joined(separator: "\n"))\n}") + ")\n" + description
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
