import Foundation

/// The settings the app can change. Editing is limited to this list on purpose:
/// none of them runs a command, and the app must never create options that do,
/// like ProxyCommand. ProxyJump is ssh's built-in way to hop through a host.
nonisolated enum HostField: CaseIterable, Sendable {
    case hostName, user, port, identityFile
    case useKeychain, addKeysToAgent, identitiesOnly, compression, forwardAgent
    case serverAliveInterval, connectTimeout, proxyJump

    /// Spelling used when the app adds a new line.
    var keyword: String {
        switch self {
        case .hostName: "HostName"
        case .user: "User"
        case .port: "Port"
        case .identityFile: "IdentityFile"
        case .useKeychain: "UseKeychain"
        case .addKeysToAgent: "AddKeysToAgent"
        case .identitiesOnly: "IdentitiesOnly"
        case .compression: "Compression"
        case .forwardAgent: "ForwardAgent"
        case .serverAliveInterval: "ServerAliveInterval"
        case .connectTimeout: "ConnectTimeout"
        case .proxyJump: "ProxyJump"
        }
    }

    /// Settings shown as on/off switches: on writes "yes", off removes the line,
    /// which falls back to ssh's default of "no", or to what Host * says.
    var isSwitch: Bool {
        switch self {
        case .useKeychain, .addKeysToAgent, .identitiesOnly, .compression, .forwardAgent: true
        default: false
        }
    }

    /// Why a value can't be saved, or nil if it is fine. Empty means "remove the setting".
    func problem(with value: String) -> String? {
        guard !value.isEmpty else { return nil }
        // A line break or "#" could smuggle a second setting or hide the rest of the line.
        if value.contains(where: { $0.isNewline || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }) {
            return "Line breaks and control characters aren't allowed."
        }
        if value.contains(where: { "\"'\\#".contains($0) }) {
            return "Quotes, backslashes and # aren't allowed."
        }
        switch self {
        case .hostName, .user:
            if value.contains(where: \.isWhitespace) { return "Spaces aren't allowed." }
        case .port:
            return number(value, in: 1...65535)
        case .serverAliveInterval, .connectTimeout:
            return number(value, in: 1...86400)
        case .proxyJump:
            // [user@]host[:port], several separated by commas; nothing that could be a command.
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_@:,[]%"))
            if value.unicodeScalars.contains(where: { !allowed.contains($0) }) {
                return "Use a host name like jump.example.com or user@jump:2222."
            }
        case .identityFile, .useKeychain, .addKeysToAgent, .identitiesOnly, .compression, .forwardAgent:
            break
        }
        return nil
    }

    private func number(_ value: String, in range: ClosedRange<Int>) -> String? {
        guard value.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(value), range.contains(number) else {
            return "Use a number from \(range.lowerBound) to \(range.upperBound)."
        }
        return nil
    }

    /// How the value is written into the file; paths with spaces need quotes for ssh.
    func encoded(_ value: String) -> String {
        value.contains(where: \.isWhitespace) ? "\"\(value)\"" : value
    }
}

nonisolated enum EditError: LocalizedError, Equatable {
    case hostNotFound
    case invalidValue(String)

    var errorDescription: String? {
        switch self {
        case .hostNotFound: "This host is no longer in the file. Reload and try again."
        case .invalidValue(let message): message
        }
    }
}

extension SSHConfig {
    /// Sets, adds or removes one setting in one Host block. Only that line changes;
    /// every other line, including comments and unknown options, stays as it was.
    nonisolated mutating func set(_ field: HostField, to value: String, inHost hostID: HostEntry.ID) throws {
        if let message = field.problem(with: value) { throw EditError.invalidValue(message) }
        guard let host = hosts.first(where: { $0.id == hostID }) else { throw EditError.hostNotFound }

        let keyword = field.keyword.lowercased()
        let settings = host.lineRange.dropFirst()
        let existing = settings.first { lines[$0].keyword == keyword }

        switch (existing, value.isEmpty) {
        case (let index?, true):
            remove(lineAt: index)
        case (let index?, false):
            let line = lines[index]
            lines[index] = ConfigLine(text: line.valuePrefix + field.encoded(value) + line.commentSuffix, ending: line.ending)
        case (nil, false):
            insert(field.keyword + " " + field.encoded(value), into: host)
        case (nil, true):
            return
        }
        hosts = SSHConfig.findHosts(in: lines)
    }

    private mutating func remove(lineAt index: Int) {
        // Keep "no newline at the end of the file" if the removed line was the last one.
        if lines[index].ending.isEmpty, index > 0 {
            lines[index - 1].ending = ""
        }
        lines.remove(at: index)
    }

    /// Adds the line after the block's last setting, so blank lines and comments
    /// that lead into the next block stay where they are.
    private mutating func insert(_ text: String, into host: HostEntry) {
        let firstSetting = host.lineRange.dropFirst().first { lines[$0].keyword != nil }
        let indent = firstSetting.map { String(lines[$0].text.prefix { $0 == " " || $0 == "\t" }) } ?? defaultIndent
        insertLines([indent + text], at: lastSetting(of: host) + 1)
    }

    /// The block's last line that holds a setting (or the Host line itself).
    private func lastSetting(of host: HostEntry) -> Int {
        host.lineRange.last { lines[$0].keyword != nil } ?? host.lineRange.lowerBound
    }

    /// The file's own line ending, so added lines match it.
    private var lineEnding: String {
        lines.first { !$0.ending.isEmpty }?.ending ?? "\n"
    }

    /// The indentation the file already uses for settings, or four spaces.
    private var defaultIndent: String {
        lines.lazy
            .filter { $0.keyword != nil && $0.keyword != "host" && $0.keyword != "match" }
            .map { String($0.text.prefix { $0 == " " || $0 == "\t" }) }
            .first { !$0.isEmpty } ?? "    "
    }

    private mutating func insertLines(_ texts: [String], at index: Int) {
        let ending = lineEnding
        var newLines = texts.map { ConfigLine(text: $0, ending: ending) }
        if index == lines.count, let last = lines.indices.last, lines[last].ending.isEmpty {
            // Adding after a final line without a newline: give that line one and keep
            // the file's "no newline at the end" on the new last line instead.
            lines[last].ending = ending
            newLines[newLines.count - 1].ending = ""
        }
        lines.insert(contentsOf: newLines, at: index)
    }
}

// MARK: - Adding, deleting and duplicating hosts

extension SSHConfig {
    /// Options that make ssh run a program. The app never writes these, so
    /// duplicating a host leaves them out.
    nonisolated static let commandKeywords: Set<String> = [
        "proxycommand", "localcommand", "permitlocalcommand", "knownhostscommand", "remotecommand",
    ]

    /// Why `name` can't be used for a new host, or nil if it can.
    nonisolated func problem(withNewName name: String) -> String? {
        if name.isEmpty { return "Enter a name." }
        if let problem = Self.problem(withName: name) { return problem }
        let lowered = name.lowercased()
        if hosts.contains(where: { $0.patterns.contains { $0.lowercased() == lowered } }) {
            return "A host with this name already exists."
        }
        return nil
    }

    /// Why `names` can't become the names of a host, or nil if they can. The host's own
    /// current names don't count as taken, so "web" can become "web web-old".
    nonisolated func problem(withNames names: [String], forHost hostID: HostEntry.ID) -> String? {
        if names.isEmpty { return "Enter a name." }
        if Set(names.map { $0.lowercased() }).count != names.count { return "Each name can only appear once." }
        let others = hosts.filter { $0.id != hostID }
        for name in names {
            if let problem = Self.problem(withName: name) { return problem }
            if others.contains(where: { $0.patterns.contains { $0.lowercased() == name.lowercased() } }) {
                return "Another host is already called \(name)."
            }
        }
        return nil
    }

    /// Rules for one name, shared by adding and renaming.
    private nonisolated static func problem(withName name: String) -> String? {
        if let problem = HostField.user.problem(with: name) { return problem }
        if name.contains(where: { "*?!,".contains($0) }) {
            return "Wildcards like * and ? are for rules, not single hosts."
        }
        return nil
    }

    /// Gives a single host new names. Only the Host line changes, and a comment at its end stays.
    /// Rules for several hosts (with * or ?) aren't renamed here: that would change which hosts they cover.
    nonisolated mutating func renameHost(_ hostID: HostEntry.ID, to names: [String]) throws {
        guard let host = hosts.first(where: { $0.id == hostID }) else { throw EditError.hostNotFound }
        if host.isPattern { throw EditError.invalidValue("Rules for several hosts can't be renamed.") }
        if let problem = problem(withNames: names, forHost: hostID) { throw EditError.invalidValue(problem) }
        let line = lines[hostID]
        lines[hostID] = ConfigLine(text: line.valuePrefix + names.joined(separator: " ") + line.commentSuffix,
                                   ending: line.ending)
        hosts = SSHConfig.findHosts(in: lines)
    }

    /// Other hosts whose ProxyJump goes through one of `names`; they break if those names go away.
    nonisolated func hostsJumping(through names: [String], except hostID: HostEntry.ID) -> [HostEntry] {
        let wanted = Set(names.map { $0.lowercased() })
        return hosts.filter { host in
            guard host.id != hostID, let jumps = host.value(for: "proxyjump") else { return false }
            return jumps.split(separator: ",").contains { wanted.contains(Self.jumpHost($0).lowercased()) }
        }
    }

    /// The host part of one ProxyJump hop: [ssh://][user@]host[:port], or [host]:port.
    private nonisolated static func jumpHost(_ hop: Substring) -> String {
        var rest = hop.trimmingCharacters(in: .whitespaces)
        if rest.lowercased().hasPrefix("ssh://") { rest.removeFirst(6) }
        if let at = rest.lastIndex(of: "@") { rest = String(rest[rest.index(after: at)...]) }
        if rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
            return String(rest[rest.index(after: rest.startIndex)..<close])
        }
        return String(rest.prefix { $0 != ":" })
    }

    /// Adds a new Host block and returns its id. It goes before the first catch-all
    /// block ("Host *" or "Match all"), because ssh uses the first value it finds and
    /// settings placed after a catch-all would be silently overridden by it.
    @discardableResult
    nonisolated mutating func addHost(named name: String, hostName: String) throws -> HostEntry.ID {
        if let problem = problem(withNewName: name) { throw EditError.invalidValue(problem) }
        if let problem = HostField.hostName.problem(with: hostName) { throw EditError.invalidValue(problem) }

        var block = ["Host " + name]
        if !hostName.isEmpty { block.append(defaultIndent + "HostName " + hostName) }

        let start: Int
        if var index = lines.firstIndex(where: \.isCatchAll) {
            // Keep comments that introduce the catch-all attached to it.
            while index > 0, lines[index - 1].isComment { index -= 1 }
            insertLines(block + [""], at: index)
            start = index
        } else {
            if let last = lines.last, !last.text.trimmingCharacters(in: .whitespaces).isEmpty {
                block.insert("", at: 0)
            }
            start = lines.count + (block.first == "" ? 1 : 0)
            insertLines(block, at: lines.count)
        }
        hosts = SSHConfig.findHosts(in: lines)
        return start
    }

    /// The "Host *" block for settings that apply to every host, added at the very end of the
    /// file if there is none yet: ssh uses the first value it finds, so at the end it only fills
    /// in what a host doesn't set itself.
    nonisolated mutating func allHostsBlock() -> HostEntry.ID {
        if let existing = hosts.first(where: { $0.patterns == ["*"] }) { return existing.id }
        var block = ["Host *"]
        if let last = lines.last, !last.text.trimmingCharacters(in: .whitespaces).isEmpty {
            block.insert("", at: 0)
        }
        let start = lines.count + (block.first == "" ? 1 : 0)
        insertLines(block, at: lines.count)
        hosts = SSHConfig.findHosts(in: lines)
        return start
    }

    /// Removes a Host block from its Host line to its last setting, plus one blank
    /// line so no double gap is left. A comment that introduces the next block stays.
    nonisolated mutating func deleteHost(_ hostID: HostEntry.ID) throws {
        guard let host = hosts.first(where: { $0.id == hostID }) else { throw EditError.hostNotFound }
        let start = host.lineRange.lowerBound
        var end = lastSetting(of: host) + 1
        let previousIsBlank = start == 0 || lines[start - 1].isBlank
        if end < lines.count, lines[end].isBlank, previousIsBlank {
            end += 1
        }
        let removedLastLine = end == lines.count && lines[end - 1].ending.isEmpty
        lines.removeSubrange(start..<end)
        if removedLastLine, start > 0 {
            lines[start - 1].ending = ""
        }
        hosts = SSHConfig.findHosts(in: lines)
    }

    /// Copies a Host block under a new name, right after the original. Returns the new
    /// host's id and the keywords that were left out because they run commands.
    nonisolated mutating func duplicateHost(_ hostID: HostEntry.ID, as name: String) throws -> (id: HostEntry.ID, skipped: [String]) {
        guard let host = hosts.first(where: { $0.id == hostID }) else { throw EditError.hostNotFound }
        if let problem = problem(withNewName: name) { throw EditError.invalidValue(problem) }

        let source = host.lineRange.lowerBound...lastSetting(of: host)
        var copy = [lines[source.lowerBound].valuePrefix + name]
        var skipped: [String] = []
        for index in source.dropFirst() {
            let line = lines[index]
            if let keyword = line.keyword, SSHConfig.commandKeywords.contains(keyword) {
                skipped.append(line.writtenKeyword)
            } else {
                copy.append(line.text)
            }
        }

        insertLines([""] + copy, at: source.upperBound + 1)
        hosts = SSHConfig.findHosts(in: lines)
        return (source.upperBound + 2, skipped)
    }
}

private extension ConfigLine {
    var isBlank: Bool { text.allSatisfy { $0 == " " || $0 == "\t" } }
    var isComment: Bool { keyword == nil && !isBlank }

    /// "Host *" and "Match all" apply to every connection.
    var isCatchAll: Bool {
        (keyword == "host" && arguments == ["*"]) || (keyword == "match" && arguments.first?.lowercased() == "all")
    }
}
