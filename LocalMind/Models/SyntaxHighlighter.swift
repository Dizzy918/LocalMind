//
//  SyntaxHighlighter.swift
//  LocalMind
//
//  Colours for code blocks in answers: keywords, strings, comments and
//  numbers, for the languages models write most. A single forward scan per
//  block — no regular expressions, so a long or unbalanced snippet can't
//  make it slow, and a block still streaming in highlights as it grows.
//

import Foundation

nonisolated enum SyntaxHighlighter {
    nonisolated enum Kind: Equatable, Sendable {
        case keyword
        case string
        case comment
        case number
    }

    /// A highlighted stretch, in `Character` offsets into the code.
    nonisolated struct Token: Equatable, Sendable {
        let kind: Kind
        let range: Range<Int>
    }

    nonisolated struct Grammar: Sendable {
        var lineComments: [String] = []
        var blockComments: [(open: String, close: String)] = []
        var quotes: Set<Character> = ["\"", "'"]
        /// Python's `"""` and `'''` strings, which run across lines.
        var tripleQuotes = false
        var keywords: Set<String> = []
        /// SQL's SELECT and select are the same word.
        var caseInsensitiveKeywords = false
        /// `@State`, `#include`, `@decorator`: a word right after one of
        /// these counts as a keyword.
        var directivePrefixes: Set<Character> = []
        /// HTML and XML: a tag's name counts as a keyword.
        var markup = false
    }

    /// Colour spans for `code`, or none when the language isn't one this
    /// knows.
    static func tokens(in code: String, language: String) -> [Token] {
        guard let found = grammar(for: language) else { return [] }
        return tokens(in: Array(code), grammar: found)
    }

    // MARK: - Scanning

    static func tokens(in chars: [Character], grammar: Grammar) -> [Token] {
        var tokens: [Token] = []
        let count = chars.count
        var index = 0

        func starts(_ text: String, at position: Int) -> Bool {
            var offset = position
            for character in text {
                guard offset < count, chars[offset] == character else { return false }
                offset += 1
            }
            return true
        }

        func find(_ text: String, from position: Int) -> Int? {
            guard let first = text.first else { return nil }
            var offset = position
            while offset < count {
                if chars[offset] == first, starts(text, at: offset) { return offset }
                offset += 1
            }
            return nil
        }

        scan: while index < count {
            let character = chars[index]

            for block in grammar.blockComments where starts(block.open, at: index) {
                let end = find(block.close, from: index + block.open.count).map { $0 + block.close.count } ?? count
                tokens.append(Token(kind: .comment, range: index..<end))
                index = end
                continue scan
            }

            for marker in grammar.lineComments where starts(marker, at: index) {
                // `#` inside a word (C#, a URL's fragment) isn't a comment,
                // nor is a shell's `$#`, `${#name}` or `${name##*/}`.
                if marker == "#", index > 0,
                   isWordCharacter(chars[index - 1]) || "$#{".contains(chars[index - 1]) { break }
                // Nor is the `//` of a web address in `url(https://…)`: the
                // rest of the line went grey.
                if marker == "//", index > 0, chars[index - 1] == ":" { break }
                let end = find("\n", from: index) ?? count
                tokens.append(Token(kind: .comment, range: index..<end))
                index = end
                continue scan
            }

            if grammar.quotes.contains(character) {
                let triple = String(repeating: character, count: 3)
                if grammar.tripleQuotes, starts(triple, at: index) {
                    let end = find(triple, from: index + 3).map { $0 + 3 } ?? count
                    tokens.append(Token(kind: .string, range: index..<end))
                    index = end
                    continue scan
                }
                // An apostrophe inside a word (a Rust lifetime, "don't" in
                // shell) doesn't open a string.
                if character == "'", index > 0, isWordCharacter(chars[index - 1]) {
                    index += 1
                    continue scan
                }
                var end = index + 1
                while end < count {
                    let next = chars[end]
                    if next == "\\" { end += 2; continue }
                    if next == character { end += 1; break }
                    // Only template literals run across lines; an unclosed
                    // quote stops at the end of its line.
                    if next == "\n", character != "`" { break }
                    end += 1
                }
                end = min(end, count)
                tokens.append(Token(kind: .string, range: index..<end))
                index = end
                continue scan
            }

            if grammar.markup, character == "<", index + 1 < count,
               chars[index + 1] == "/" || chars[index + 1].isLetter {
                let start = chars[index + 1] == "/" ? index + 2 : index + 1
                var end = start
                while end < count, isWordCharacter(chars[end]) || chars[end] == "-" || chars[end] == ":" { end += 1 }
                if end > start { tokens.append(Token(kind: .keyword, range: start..<end)) }
                index = max(end, index + 1)
                continue scan
            }

            if character.isASCII, character.isNumber, index == 0 || !isWordCharacter(chars[index - 1]) {
                var end = index + 1
                while end < count {
                    let next = chars[end]
                    if isWordCharacter(next) {
                        end += 1
                    } else if next == ".", end + 1 < count, chars[end + 1].isASCII, chars[end + 1].isNumber {
                        end += 1
                    } else {
                        break
                    }
                }
                tokens.append(Token(kind: .number, range: index..<end))
                index = end
                continue scan
            }

            let isDirective = grammar.directivePrefixes.contains(character)
                && index + 1 < count && isWordStart(chars[index + 1])
                && (index == 0 || !isWordCharacter(chars[index - 1]))
            if isDirective || (isWordStart(character) && (index == 0 || !isWordCharacter(chars[index - 1]))) {
                var end = index + 1
                while end < count, isWordCharacter(chars[end]) { end += 1 }
                if isDirective {
                    tokens.append(Token(kind: .keyword, range: index..<end))
                } else {
                    let word = String(chars[index..<end])
                    if grammar.keywords.contains(grammar.caseInsensitiveKeywords ? word.lowercased() : word) {
                        tokens.append(Token(kind: .keyword, range: index..<end))
                    }
                }
                index = end
                continue scan
            }

            index += 1
        }
        return tokens
    }

    private static func isWordStart(_ character: Character) -> Bool {
        character == "_" || character.isLetter
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character == "_" || character.isLetter || character.isNumber
    }

    // MARK: - Languages

    static func grammar(for language: String) -> Grammar? {
        switch language.trimmingCharacters(in: .whitespaces).lowercased() {
        case "swift":
            return Grammar(lineComments: ["//"], blockComments: [("/*", "*/")], quotes: ["\""],
                           tripleQuotes: true, keywords: swiftKeywords, directivePrefixes: ["@", "#"])
        case "js", "javascript", "jsx", "mjs", "cjs", "ts", "typescript", "tsx", "node":
            return Grammar(lineComments: ["//"], blockComments: [("/*", "*/")], quotes: ["\"", "'", "`"],
                           keywords: scriptKeywords, directivePrefixes: ["@"])
        case "py", "python", "python3":
            return Grammar(lineComments: ["#"], quotes: ["\"", "'"], tripleQuotes: true,
                           keywords: pythonKeywords, directivePrefixes: ["@"])
        case "rb", "ruby":
            return Grammar(lineComments: ["#"], quotes: ["\"", "'"], keywords: rubyKeywords)
        case "sh", "bash", "zsh", "shell", "console", "terminal", "fish":
            return Grammar(lineComments: ["#"], quotes: ["\"", "'"], keywords: shellKeywords)
        case "go", "golang":
            return Grammar(lineComments: ["//"], blockComments: [("/*", "*/")], quotes: ["\"", "'", "`"],
                           keywords: goKeywords)
        case "rs", "rust":
            return Grammar(lineComments: ["//"], blockComments: [("/*", "*/")], quotes: ["\""],
                           keywords: rustKeywords, directivePrefixes: ["#"])
        case "c", "h", "cpp", "c++", "cc", "cxx", "hpp", "objc", "objective-c", "java", "kotlin", "kt",
             "cs", "csharp", "c#", "dart", "scala", "groovy", "gradle", "php":
            return Grammar(lineComments: ["//"], blockComments: [("/*", "*/")], quotes: ["\"", "'"],
                           keywords: cFamilyKeywords, directivePrefixes: ["@", "#"])
        case "sql", "mysql", "postgresql", "postgres", "sqlite", "plsql":
            return Grammar(lineComments: ["--"], blockComments: [("/*", "*/")], quotes: ["'", "\""],
                           keywords: sqlKeywords, caseInsensitiveKeywords: true)
        case "json", "jsonc", "json5":
            return Grammar(lineComments: ["//"], blockComments: [("/*", "*/")], quotes: ["\""],
                           keywords: ["true", "false", "null"])
        case "yaml", "yml", "toml", "ini":
            return Grammar(lineComments: ["#"], quotes: ["\"", "'"],
                           keywords: ["true", "false", "null", "yes", "no", "on", "off"])
        case "html", "xml", "svg", "plist", "xhtml", "vue":
            return Grammar(blockComments: [("<!--", "-->")], quotes: ["\"", "'"], markup: true)
        case "css":
            // CSS has no line comments; Sass and Less do.
            return Grammar(blockComments: [("/*", "*/")], quotes: ["\"", "'"],
                           keywords: ["important"], directivePrefixes: ["@"])
        case "scss", "sass", "less":
            return Grammar(lineComments: ["//"], blockComments: [("/*", "*/")], quotes: ["\"", "'"],
                           keywords: ["important"], directivePrefixes: ["@"])
        case "lua":
            return Grammar(lineComments: ["--"], quotes: ["\"", "'"], keywords: luaKeywords)
        case "dockerfile", "docker", "containerfile":
            return Grammar(lineComments: ["#"], quotes: ["\"", "'"], keywords: dockerKeywords, caseInsensitiveKeywords: true)
        case "powershell", "ps1", "pwsh":
            return Grammar(lineComments: ["#"], blockComments: [("<#", "#>")], quotes: ["\"", "'"],
                           keywords: powerShellKeywords, caseInsensitiveKeywords: true)
        case "r":
            return Grammar(lineComments: ["#"], quotes: ["\"", "'"], keywords: rKeywords)
        case "make", "makefile", "perl", "pl", "elixir", "ex", "exs", "julia", "jl", "nix", "hcl", "terraform", "tf":
            return Grammar(lineComments: ["#"], quotes: ["\"", "'"], keywords: scriptingKeywords)
        default:
            return nil
        }
    }

    private static let dockerKeywords: Set<String> = [
        "add", "arg", "as", "cmd", "copy", "entrypoint", "env", "expose", "from", "healthcheck",
        "label", "onbuild", "run", "shell", "stopsignal", "user", "volume", "workdir",
    ]

    private static let powerShellKeywords: Set<String> = [
        "begin", "break", "catch", "class", "continue", "do", "else", "elseif", "end", "exit", "filter",
        "finally", "for", "foreach", "function", "if", "in", "param", "process", "return", "switch",
        "throw", "try", "until", "using", "while",
    ]

    private static let rKeywords: Set<String> = [
        "FALSE", "Inf", "NA", "NULL", "NaN", "TRUE", "break", "else", "for", "function", "if", "in",
        "library", "next", "repeat", "return", "while",
    ]

    /// Make, Perl, Elixir, Julia, Nix and Terraform: `#` comments, and
    /// enough shared words for one set.
    private static let scriptingKeywords: Set<String> = [
        "case", "cond", "data", "def", "defmodule", "defp", "do", "else", "elseif", "elsif", "end",
        "endif", "false", "fn", "for", "foreach", "function", "if", "ifdef", "ifeq", "ifndef", "ifneq",
        "import", "in", "include", "inherit", "let", "local", "locals", "module", "my", "nil", "null",
        "our", "output", "package", "provider", "rec", "resource", "return", "struct", "sub", "then",
        "true", "try", "unless", "use", "using", "variable", "when", "while", "with",
    ]

    private static let swiftKeywords: Set<String> = [
        "actor", "any", "as", "associatedtype", "async", "await", "break", "case", "catch", "class",
        "continue", "convenience", "default", "defer", "deinit", "didSet", "do", "else", "enum",
        "extension", "fallthrough", "false", "fileprivate", "final", "for", "func", "get", "guard",
        "if", "import", "in", "indirect", "init", "inout", "internal", "is", "isolated", "lazy", "let",
        "mutating", "nil", "nonisolated", "nonmutating", "open", "operator", "override", "package",
        "private", "protocol", "public", "repeat", "required", "rethrows", "return", "self", "Self",
        "set", "some", "static", "struct", "subscript", "super", "switch", "throw", "throws", "true",
        "try", "typealias", "unowned", "var", "weak", "where", "while", "willSet",
    ]

    private static let scriptKeywords: Set<String> = [
        "abstract", "as", "async", "await", "break", "case", "catch", "class", "const", "continue",
        "debugger", "declare", "default", "delete", "do", "else", "enum", "export", "extends", "false",
        "finally", "for", "from", "function", "get", "if", "implements", "import", "in", "instanceof",
        "interface", "keyof", "let", "namespace", "new", "null", "of", "private", "protected",
        "public", "readonly", "return", "set", "static", "super", "switch", "this", "throw", "true",
        "try", "type", "typeof", "undefined", "var", "void", "while", "with", "yield",
    ]

    private static let pythonKeywords: Set<String> = [
        "False", "None", "True", "and", "as", "assert", "async", "await", "break", "case", "class",
        "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global", "if",
        "import", "in", "is", "lambda", "match", "nonlocal", "not", "or", "pass", "raise", "return",
        "self", "try", "while", "with", "yield",
    ]

    private static let rubyKeywords: Set<String> = [
        "alias", "and", "begin", "break", "case", "class", "def", "do", "else", "elsif", "end",
        "ensure", "false", "for", "if", "in", "module", "next", "nil", "not", "or", "redo", "require",
        "rescue", "retry", "return", "self", "super", "then", "true", "undef", "unless", "until",
        "when", "while", "yield",
    ]

    private static let shellKeywords: Set<String> = [
        "case", "do", "done", "elif", "else", "esac", "exit", "export", "fi", "for", "function", "if",
        "in", "local", "readonly", "return", "select", "source", "then", "until", "while",
    ]

    private static let goKeywords: Set<String> = [
        "break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough",
        "false", "for", "func", "go", "goto", "if", "import", "interface", "iota", "map", "nil",
        "package", "range", "return", "select", "struct", "switch", "true", "type", "var",
    ]

    private static let rustKeywords: Set<String> = [
        "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum", "extern",
        "false", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub",
        "ref", "return", "self", "Self", "static", "struct", "super", "trait", "true", "type",
        "unsafe", "use", "where", "while",
    ]

    /// C, C++, Objective-C, Java, Kotlin, C#, Dart, Scala and PHP share
    /// most of their keywords; one set serves them all.
    private static let cFamilyKeywords: Set<String> = [
        "abstract", "async", "auto", "await", "base", "bool", "boolean", "break", "byte", "case",
        "catch", "char", "class", "companion", "const", "constexpr", "continue", "data", "def",
        "default", "delete", "do", "double", "echo", "else", "enum", "explicit", "extends", "extern",
        "false", "final", "finally", "float", "for", "foreach", "friend", "fun", "function", "goto",
        "if", "implements", "import", "in", "inline", "instanceof", "int", "interface", "internal",
        "is", "lateinit", "let", "long", "namespace", "new", "nil", "null", "nullptr", "object",
        "open", "operator", "out", "override", "package", "private", "protected", "public",
        "readonly", "ref", "register", "return", "sealed", "short", "signed", "sizeof", "static",
        "string", "struct", "super", "switch", "synchronized", "template", "this", "throw", "throws",
        "true", "try", "typedef", "typename", "union", "unsigned", "using", "val", "var", "virtual",
        "void", "volatile", "when", "while", "yield",
    ]

    private static let sqlKeywords: Set<String> = [
        "add", "all", "alter", "and", "as", "asc", "begin", "between", "by", "case", "check", "commit",
        "constraint", "create", "cross", "default", "delete", "desc", "distinct", "drop", "else",
        "end", "exists", "foreign", "from", "full", "group", "having", "if", "in", "index", "inner",
        "insert", "into", "is", "join", "key", "left", "like", "limit", "not", "null", "offset", "on",
        "or", "order", "outer", "primary", "references", "returning", "right", "rollback", "select",
        "set", "table", "then", "transaction", "union", "unique", "update", "values", "view", "when",
        "where", "with",
    ]

    private static let luaKeywords: Set<String> = [
        "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in",
        "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while",
    ]
}
