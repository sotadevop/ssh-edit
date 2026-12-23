import Foundation

/// One line of the config file, kept exactly as written so that saving later
/// can reproduce every line the user did not edit, byte for byte.
nonisolated struct ConfigLine: Equatable, Sendable {
    /// The line without its line ending.
    var text: String
    /// "\n", "\r\n", or "" for a last line that has no line ending.
    var ending: String
    /// Lowercased keyword, or nil for blank lines and comments.
    let keyword: String?
    /// Indentation, keyword and separator exactly as written, so an edit can keep them.
    let valuePrefix: String
    /// Everything after the keyword and its separator, as written.
    let rawValue: String

    init(text: String, ending: String) {
        self.text = text
        self.ending = ending
        (keyword, valuePrefix, rawValue) = ConfigLine.split(text)
    }

    /// The value split into arguments the way ssh does: quotes group words,
    /// and an unquoted "#" starts a trailing comment.
    var arguments: [String] { ConfigLine.scan(rawValue).arguments }

    /// A trailing "# comment" including the spaces before it, kept when the value is edited.
    var commentSuffix: String {
        guard let start = ConfigLine.scan(rawValue).commentStart else { return "" }
        return String(rawValue[start...])
    }

    private static func isBlank(_ character: Character) -> Bool {
        character == " " || character == "\t"
    }

    private static func split(_ text: String) -> (String?, String, String) {
        guard let start = text.firstIndex(where: { !isBlank($0) }), text[start] != "#" else {
            return (nil, "", "")
        }
        var end = text.endIndex
        while end > start, isBlank(text[text.index(before: end)]) {
            end = text.index(before: end)
        }

        // ssh accepts both "Keyword value" and "Keyword=value".
        let keywordEnd = text[start..<end].firstIndex { isBlank($0) || $0 == "=" } ?? end
        var valueStart = text[keywordEnd..<end].firstIndex { !isBlank($0) } ?? end
        if valueStart < end, text[valueStart] == "=" {
            valueStart = text[text.index(after: valueStart)..<end].firstIndex { !isBlank($0) } ?? end
        }
        return (text[start..<keywordEnd].lowercased(), String(text[..<valueStart]), String(text[valueStart..<end]))
    }

    private static func scan(_ value: String) -> (arguments: [String], commentStart: String.Index?) {
        var result: [String] = []
        var current = ""
        var inArgument = false
        var quote: Character?
        var escaped = false
        var lastArgumentEnd = value.startIndex

        for index in value.indices {
            let character = value[index]
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
                inArgument = true
            } else if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                inArgument = true
            } else if isBlank(character) {
                if inArgument { result.append(current) }
                current = ""
                inArgument = false
                continue
            } else if character == "#" && !inArgument {
                return (result, lastArgumentEnd)
            } else {
                current.append(character)
                inArgument = true
            }
            lastArgumentEnd = value.index(after: index)
        }
        if inArgument { result.append(current) }
        return (result, nil)
    }
}

/// A `Host` block with the four fields v1 shows. Only the first value of each
/// field counts, because that is the one ssh uses (IdentityFile can repeat).
nonisolated struct HostEntry: Identifiable, Equatable, Sendable {
    /// Index of the `Host` line in `SSHConfig.lines`; unique and stable while the file is unchanged.
    let id: Int
    var patterns: [String]
    var hostName: String?
    var user: String?
    var port: String?
    var identityFiles: [String]
    /// The lines that belong to this block, including the `Host` line.
    var lineRange: Range<Int>
    /// First value of every setting in the block, keyed by lowercased keyword.
    var values: [String: String] = [:]

    /// The value ssh would use for `keyword` from this block (the first one wins).
    func value(for keyword: String) -> String? {
        values[keyword.lowercased()]
    }

    var title: String { patterns.joined(separator: " ") }

    /// `Host *` and similar entries are rules for many hosts, not one server.
    var isPattern: Bool {
        patterns.contains { $0.contains("*") || $0.contains("?") || $0.hasPrefix("!") }
    }
}

/// The whole config as a list of untouched lines plus the Host blocks found in them.
nonisolated struct SSHConfig: Equatable, Sendable {
    var lines: [ConfigLine]
    var hosts: [HostEntry]

    init(text: String) {
        lines = SSHConfig.splitLines(text)
        hosts = SSHConfig.findHosts(in: lines)
    }

    /// Joins the lines back together. With no edits this equals the original text.
    var text: String {
        lines.map { $0.text + $0.ending }.joined()
    }

    var includeCount: Int {
        lines.filter { $0.keyword == "include" }.count
    }

    /// Splits on "\n" at the scalar level, because Swift treats "\r\n" as one
    /// character and would otherwise hide Windows line endings.
    private static func splitLines(_ text: String) -> [ConfigLine] {
        var lines: [ConfigLine] = []
        var current = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            guard scalar == "\n" else {
                current.append(scalar)
                continue
            }
            var ending = "\n"
            if current.last == "\r" {
                current.removeLast()
                ending = "\r\n"
            }
            lines.append(ConfigLine(text: String(current), ending: ending))
            current = String.UnicodeScalarView()
        }
        if !current.isEmpty {
            lines.append(ConfigLine(text: String(current), ending: ""))
        }
        return lines
    }

    static func findHosts(in lines: [ConfigLine]) -> [HostEntry] {
        var hosts: [HostEntry] = []
        var open: HostEntry?

        func close(at end: Int) {
            guard var entry = open else { return }
            entry.lineRange = entry.lineRange.lowerBound..<end
            hosts.append(entry)
            open = nil
        }

        for (index, line) in lines.enumerated() {
            switch line.keyword {
            case "host":
                close(at: index)
                open = HostEntry(id: index, patterns: line.arguments, identityFiles: [], lineRange: index..<index + 1)
            case "match":
                // A Match block ends the current Host block but is not a host itself.
                close(at: index)
            case "hostname":
                if open?.hostName == nil { open?.hostName = line.arguments.first }
            case "user":
                if open?.user == nil { open?.user = line.arguments.first }
            case "port":
                if open?.port == nil { open?.port = line.arguments.first }
            case "identityfile":
                if let file = line.arguments.first { open?.identityFiles.append(file) }
            default:
                break
            }
            if let keyword = line.keyword, keyword != "host", keyword != "match",
               open?.values[keyword] == nil, let value = line.arguments.first {
                open?.values[keyword] = value
            }
        }
        close(at: lines.count)
        return hosts
    }
}
