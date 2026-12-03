// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

extension SmartTextService {
    struct IdentifierClassification {
        let kind: SyntaxTokenKind
        let expectsFunctionNameNext: Bool
        let expectsTypeNameNext: Bool
    }

    nonisolated func classifyIdentifier(
        _ word: String,
        in units: [UInt16],
        start: Int,
        end: Int,
        language: CodeLanguage,
        profile: SyntaxProfile,
        expectingFunctionName: Bool,
        expectingTypeName: Bool
    ) -> IdentifierClassification {
        let lookup = word.lowercased()

        if expectingFunctionName {
            return IdentifierClassification(kind: .function, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }
        if expectingTypeName {
            return IdentifierClassification(kind: .type, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }

        if profile.functionDeclarationKeywords.contains(lookup) {
            return IdentifierClassification(kind: .keyword, expectsFunctionNameNext: true, expectsTypeNameNext: false)
        }
        if profile.typeDeclarationKeywords.contains(lookup) {
            return IdentifierClassification(kind: .keyword, expectsFunctionNameNext: false, expectsTypeNameNext: true)
        }
        if profile.controlKeywords.contains(lookup) {
            return IdentifierClassification(kind: .controlKeyword, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }
        if profile.keywords.contains(lookup) {
            return IdentifierClassification(kind: .keyword, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }
        if profile.constants.contains(lookup) {
            let kind: SyntaxTokenKind = Self.booleanWords.contains(lookup) ? .boolean : .constant
            return IdentifierClassification(kind: kind, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }
        if Self.variableSpecialWords.contains(lookup) {
            return IdentifierClassification(kind: .variableSpecial, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }
        if profile.builtinTypes.contains(lookup) {
            return IdentifierClassification(kind: .type, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }

        let previous = Self.previousNonWhitespaceIndex(in: units, before: start)
        let next = Self.nextNonWhitespaceIndex(in: units, after: end)
        let hasCallSuffix = next.flatMap { units[$0] == 40 ? true : nil } ?? false
        let propertyAccess = previous.map { units[$0] == 46 || units[$0] == 58 } ?? false

        if language == .css, next.map({ units[$0] == 58 }) == true {
            return IdentifierClassification(kind: .property, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }
        if language == .yaml, next.map({ units[$0] == 58 }) == true, Self.isLineLeading(in: units, at: start) {
            return IdentifierClassification(kind: .property, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }

        if propertyAccess {
            return IdentifierClassification(
                kind: hasCallSuffix ? .method : .property,
                expectsFunctionNameNext: false,
                expectsTypeNameNext: false
            )
        }

        if hasCallSuffix {
            let kind: SyntaxTokenKind
            if Self.looksLikeTypeName(word) {
                kind = .type
            } else if profile.builtins.contains(lookup) {
                kind = .function
            } else {
                kind = .function
            }
            return IdentifierClassification(kind: kind, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }

        if profile.builtins.contains(lookup) {
            return IdentifierClassification(kind: .function, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }
        if Self.looksLikeConstant(word) {
            return IdentifierClassification(kind: .constant, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }
        if Self.looksLikeTypeName(word), language != .shell, language != .sql, language != .json, language != .yaml {
            return IdentifierClassification(kind: .type, expectsFunctionNameNext: false, expectsTypeNameNext: false)
        }

        return IdentifierClassification(kind: .plain, expectsFunctionNameNext: false, expectsTypeNameNext: false)
    }

    nonisolated func syntaxProfile(for language: CodeLanguage) -> SyntaxProfile {
        switch language {
        case .swift:
            return SyntaxProfile(
                keywords: ["actor", "as", "associatedtype", "async", "await", "break", "case", "catch", "continue", "defer", "deinit", "dynamic", "extension", "fallthrough", "fileprivate", "final", "for", "guard", "import", "in", "indirect", "infix", "init", "inout", "internal", "is", "lazy", "let", "mutating", "nonmutating", "open", "operator", "override", "postfix", "prefix", "private", "public", "rethrows", "static", "subscript", "throws", "try", "var", "where"],
                controlKeywords: ["do", "else", "if", "repeat", "return", "switch", "throw", "while"],
                constants: ["true", "false", "nil", "self", "super"],
                builtins: ["print", "assert", "precondition", "fatalerror", "type", "dump"],
                builtinTypes: ["any", "array", "bool", "character", "dictionary", "double", "float", "int", "never", "optional", "result", "self", "set", "string", "uint", "void"],
                functionDeclarationKeywords: ["func"],
                typeDeclarationKeywords: ["actor", "class", "enum", "protocol", "struct", "typealias"],
                slashLineComments: true,
                hashLineComments: false,
                sqlLineComments: false,
                blockComments: true,
                singleQuotedStrings: false,
                doubleQuotedStrings: true,
                backtickStrings: true,
                tripleQuotedStrings: true,
                sigilVariables: false
            )
        case .python:
            return SyntaxProfile(
                keywords: ["and", "as", "assert", "async", "await", "del", "from", "global", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise", "with", "yield"],
                controlKeywords: ["break", "continue", "elif", "else", "except", "finally", "for", "if", "return", "try", "while"],
                constants: ["true", "false", "none", "ellipsis"],
                builtins: ["abs", "all", "any", "bool", "bytes", "dict", "enumerate", "filter", "float", "format", "int", "isinstance", "issubclass", "len", "list", "map", "max", "min", "next", "object", "open", "print", "range", "repr", "reversed", "round", "set", "sorted", "str", "sum", "super", "tuple", "type", "zip"],
                builtinTypes: ["bool", "bytes", "dict", "float", "int", "list", "object", "set", "str", "tuple", "type"],
                functionDeclarationKeywords: ["def"],
                typeDeclarationKeywords: ["class"],
                slashLineComments: false,
                hashLineComments: true,
                sqlLineComments: false,
                blockComments: false,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: false,
                tripleQuotedStrings: true,
                sigilVariables: false
            )
        case .javascript, .typescript:
            return SyntaxProfile(
                keywords: ["as", "async", "await", "class", "const", "debugger", "delete", "export", "extends", "finally", "from", "get", "implements", "import", "in", "instanceof", "interface", "keyof", "let", "new", "of", "private", "protected", "public", "readonly", "set", "static", "this", "throw", "try", "typeof", "var", "void", "yield"],
                controlKeywords: ["break", "case", "catch", "continue", "default", "do", "else", "for", "if", "return", "switch", "while"],
                constants: ["true", "false", "null", "undefined", "nan", "infinity"],
                builtins: ["array", "boolean", "console", "date", "error", "json", "map", "math", "number", "object", "promise", "regexp", "set", "string", "symbol"],
                builtinTypes: ["any", "bigint", "boolean", "never", "number", "object", "string", "symbol", "unknown", "void"],
                functionDeclarationKeywords: ["function"],
                typeDeclarationKeywords: ["class", "enum", "interface", "namespace", "type"],
                slashLineComments: true,
                hashLineComments: false,
                sqlLineComments: false,
                blockComments: true,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: true,
                tripleQuotedStrings: false,
                sigilVariables: false
            )
        case .java, .csharp:
            return SyntaxProfile(
                keywords: ["abstract", "as", "base", "checked", "const", "extends", "final", "finally", "implements", "import", "internal", "namespace", "new", "override", "package", "private", "protected", "public", "readonly", "sealed", "static", "super", "synchronized", "this", "throw", "throws", "try", "unchecked", "using", "var", "virtual", "volatile"],
                controlKeywords: ["break", "case", "catch", "continue", "default", "do", "else", "for", "foreach", "if", "return", "switch", "while"],
                constants: ["true", "false", "null"],
                builtins: ["console", "system"],
                builtinTypes: ["bool", "boolean", "byte", "char", "decimal", "double", "float", "int", "integer", "long", "object", "short", "string", "void"],
                functionDeclarationKeywords: [],
                typeDeclarationKeywords: ["class", "enum", "interface", "record", "struct"],
                slashLineComments: true,
                hashLineComments: false,
                sqlLineComments: false,
                blockComments: true,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: false,
                tripleQuotedStrings: false,
                sigilVariables: false
            )
        case .cpp:
            return SyntaxProfile(
                keywords: ["auto", "const", "constexpr", "decltype", "delete", "explicit", "extern", "friend", "inline", "mutable", "namespace", "new", "noexcept", "operator", "private", "protected", "public", "requires", "sizeof", "static", "template", "this", "throw", "try", "typename", "using", "virtual", "volatile"],
                controlKeywords: ["break", "case", "catch", "continue", "default", "do", "else", "for", "if", "return", "switch", "while"],
                constants: ["true", "false", "nullptr", "null"],
                builtins: ["printf", "scanf", "std"],
                builtinTypes: ["bool", "char", "double", "float", "int", "long", "short", "size_t", "string", "void"],
                functionDeclarationKeywords: [],
                typeDeclarationKeywords: ["class", "concept", "enum", "struct", "typedef", "union"],
                slashLineComments: true,
                hashLineComments: false,
                sqlLineComments: false,
                blockComments: true,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: false,
                tripleQuotedStrings: false,
                sigilVariables: false
            )
        case .go:
            return SyntaxProfile(
                keywords: ["chan", "const", "defer", "fallthrough", "go", "import", "interface", "map", "package", "range", "select", "type", "var"],
                controlKeywords: ["break", "case", "continue", "default", "else", "for", "if", "return", "switch"],
                constants: ["true", "false", "nil", "iota"],
                builtins: ["append", "cap", "close", "complex", "copy", "delete", "imag", "len", "make", "new", "panic", "print", "println", "real", "recover"],
                builtinTypes: ["any", "bool", "byte", "complex64", "complex128", "error", "float32", "float64", "int", "int8", "int16", "int32", "int64", "rune", "string", "uint", "uint8", "uint16", "uint32", "uint64", "uintptr"],
                functionDeclarationKeywords: ["func"],
                typeDeclarationKeywords: ["struct", "type"],
                slashLineComments: true,
                hashLineComments: false,
                sqlLineComments: false,
                blockComments: true,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: true,
                tripleQuotedStrings: false,
                sigilVariables: false
            )
        case .rust:
            return SyntaxProfile(
                keywords: ["as", "async", "await", "const", "crate", "dyn", "extern", "impl", "let", "macro_rules", "mod", "move", "mut", "pub", "ref", "self", "static", "super", "trait", "unsafe", "use", "where"],
                controlKeywords: ["break", "continue", "else", "for", "if", "in", "loop", "match", "return", "while"],
                constants: ["true", "false", "none", "ok", "err", "some"],
                builtins: ["assert", "assert_eq", "dbg", "drop", "format", "panic", "println", "todo", "unimplemented", "vec"],
                builtinTypes: ["bool", "char", "f32", "f64", "i8", "i16", "i32", "i64", "i128", "isize", "str", "string", "u8", "u16", "u32", "u64", "u128", "usize"],
                functionDeclarationKeywords: ["fn"],
                typeDeclarationKeywords: ["enum", "struct", "trait", "type", "union"],
                slashLineComments: true,
                hashLineComments: false,
                sqlLineComments: false,
                blockComments: true,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: false,
                tripleQuotedStrings: false,
                sigilVariables: false
            )
        case .ruby:
            return SyntaxProfile(
                keywords: ["alias", "and", "begin", "defined", "do", "ensure", "module", "next", "not", "or", "redo", "rescue", "retry", "self", "super", "then", "undef", "unless", "until", "when", "yield"],
                controlKeywords: ["break", "case", "else", "elsif", "end", "for", "if", "return", "while"],
                constants: ["true", "false", "nil"],
                builtins: ["puts", "print", "p", "require", "include", "extend"],
                builtinTypes: ["array", "hash", "integer", "string", "symbol"],
                functionDeclarationKeywords: ["def"],
                typeDeclarationKeywords: ["class", "module"],
                slashLineComments: false,
                hashLineComments: true,
                sqlLineComments: false,
                blockComments: false,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: true,
                tripleQuotedStrings: false,
                sigilVariables: true
            )
        case .php:
            return SyntaxProfile(
                keywords: ["abstract", "as", "clone", "const", "echo", "extends", "final", "global", "implements", "include", "include_once", "namespace", "new", "private", "protected", "public", "require", "require_once", "static", "throw", "trait", "try", "use", "var"],
                controlKeywords: ["break", "case", "catch", "continue", "default", "do", "else", "elseif", "for", "foreach", "if", "return", "switch", "while"],
                constants: ["true", "false", "null"],
                builtins: ["array", "count", "empty", "isset", "print", "strlen"],
                builtinTypes: ["array", "bool", "callable", "float", "int", "mixed", "object", "string", "void"],
                functionDeclarationKeywords: ["function"],
                typeDeclarationKeywords: ["class", "enum", "interface", "trait"],
                slashLineComments: true,
                hashLineComments: true,
                sqlLineComments: false,
                blockComments: true,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: true,
                tripleQuotedStrings: false,
                sigilVariables: true
            )
        case .css:
            return SyntaxProfile(
                keywords: ["and", "from", "important", "media", "not", "only", "supports", "to"],
                controlKeywords: [],
                constants: ["inherit", "initial", "none", "transparent", "unset"],
                builtins: ["calc", "clamp", "env", "hsl", "hsla", "linear-gradient", "max", "min", "rgb", "rgba", "url", "var"],
                builtinTypes: [],
                functionDeclarationKeywords: [],
                typeDeclarationKeywords: [],
                slashLineComments: false,
                hashLineComments: false,
                sqlLineComments: false,
                blockComments: true,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: false,
                tripleQuotedStrings: false,
                sigilVariables: false
            )
        case .sql:
            return SyntaxProfile(
                keywords: ["alter", "and", "as", "asc", "between", "by", "create", "database", "delete", "desc", "distinct", "drop", "exists", "from", "group", "having", "in", "index", "insert", "into", "is", "join", "key", "left", "like", "limit", "not", "null", "on", "or", "order", "outer", "primary", "right", "select", "set", "table", "union", "update", "values", "where"],
                controlKeywords: ["begin", "case", "else", "end", "then", "when"],
                constants: ["true", "false", "null"],
                builtins: ["avg", "coalesce", "count", "date", "max", "min", "now", "sum"],
                builtinTypes: ["bigint", "blob", "boolean", "date", "datetime", "decimal", "integer", "json", "numeric", "real", "text", "timestamp", "varchar"],
                functionDeclarationKeywords: [],
                typeDeclarationKeywords: [],
                slashLineComments: false,
                hashLineComments: false,
                sqlLineComments: true,
                blockComments: true,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: true,
                tripleQuotedStrings: false,
                sigilVariables: false
            )
        case .shell:
            return SyntaxProfile(
                keywords: ["case", "do", "done", "elif", "esac", "export", "fi", "function", "in", "local", "then"],
                controlKeywords: ["break", "continue", "else", "for", "if", "return", "until", "while"],
                constants: ["true", "false"],
                builtins: ["awk", "cat", "cd", "chmod", "cp", "curl", "echo", "find", "grep", "ls", "mkdir", "mv", "printf", "rm", "sed", "test"],
                builtinTypes: [],
                functionDeclarationKeywords: ["function"],
                typeDeclarationKeywords: [],
                slashLineComments: false,
                hashLineComments: true,
                sqlLineComments: false,
                blockComments: false,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: true,
                tripleQuotedStrings: false,
                sigilVariables: true
            )
        case .json:
            return SyntaxProfile(
                keywords: [],
                controlKeywords: [],
                constants: ["true", "false", "null"],
                builtins: [],
                builtinTypes: [],
                functionDeclarationKeywords: [],
                typeDeclarationKeywords: [],
                slashLineComments: false,
                hashLineComments: false,
                sqlLineComments: false,
                blockComments: false,
                singleQuotedStrings: false,
                doubleQuotedStrings: true,
                backtickStrings: false,
                tripleQuotedStrings: false,
                sigilVariables: false
            )
        case .yaml:
            return SyntaxProfile(
                keywords: [],
                controlKeywords: [],
                constants: ["true", "false", "null", "yes", "no", "on", "off"],
                builtins: [],
                builtinTypes: [],
                functionDeclarationKeywords: [],
                typeDeclarationKeywords: [],
                slashLineComments: false,
                hashLineComments: true,
                sqlLineComments: false,
                blockComments: false,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: false,
                tripleQuotedStrings: false,
                sigilVariables: false
            )
        case .markdown:
            return SyntaxProfile(
                keywords: [],
                controlKeywords: [],
                constants: [],
                builtins: [],
                builtinTypes: [],
                functionDeclarationKeywords: [],
                typeDeclarationKeywords: [],
                slashLineComments: false,
                hashLineComments: false,
                sqlLineComments: false,
                blockComments: false,
                singleQuotedStrings: false,
                doubleQuotedStrings: false,
                backtickStrings: true,
                tripleQuotedStrings: false,
                sigilVariables: false
            )
        case .html, .xml:
            return SyntaxProfile(
                keywords: [],
                controlKeywords: [],
                constants: [],
                builtins: [],
                builtinTypes: [],
                functionDeclarationKeywords: [],
                typeDeclarationKeywords: [],
                slashLineComments: false,
                hashLineComments: false,
                sqlLineComments: false,
                blockComments: false,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: false,
                tripleQuotedStrings: false,
                sigilVariables: false
            )
        case .unknown:
            return SyntaxProfile(
                keywords: ["break", "case", "class", "const", "else", "for", "func", "function", "if", "import", "let", "return", "struct", "switch", "var", "while"],
                controlKeywords: ["break", "case", "else", "for", "if", "return", "switch", "while"],
                constants: ["true", "false", "nil", "none", "null", "undefined"],
                builtins: [],
                builtinTypes: ["bool", "boolean", "double", "float", "int", "string", "void"],
                functionDeclarationKeywords: ["def", "fn", "func", "function"],
                typeDeclarationKeywords: ["class", "enum", "interface", "protocol", "struct"],
                slashLineComments: true,
                hashLineComments: true,
                sqlLineComments: true,
                blockComments: true,
                singleQuotedStrings: true,
                doubleQuotedStrings: true,
                backtickStrings: true,
                tripleQuotedStrings: true,
                sigilVariables: true
            )
        }
    }
}
