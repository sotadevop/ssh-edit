import Foundation

extension SSHConfig {
    /// Hosts whose IdentityFile points at the key file at `keyPath`.
    nonisolated func hosts(usingKeyAt keyPath: String, home: String) -> [HostEntry] {
        let target = Self.normalized(keyPath, home: home)
        return hosts.filter { host in
            host.identityFiles.contains { Self.normalized($0, home: home) == target }
        }
    }

    /// Points every IdentityFile line for the key at `keyPath` to `newName` in the
    /// same folder. Only the file name changes, so "~/.ssh/..." stays written that way.
    nonisolated mutating func renameIdentityFiles(from keyPath: String, toName newName: String, home: String) {
        let target = Self.normalized(keyPath, home: home)
        for index in lines.indices where lines[index].keyword == "identityfile" {
            let line = lines[index]
            guard let value = line.arguments.first, Self.normalized(value, home: home) == target else { continue }
            let folder = value.lastIndex(of: "/").map { String(value[...$0]) } ?? ""
            lines[index] = ConfigLine(
                text: line.valuePrefix + HostField.identityFile.encoded(folder + newName) + line.commentSuffix,
                ending: line.ending
            )
        }
        hosts = SSHConfig.findHosts(in: lines)
    }

    /// Expands "~" and "%d" (both mean the home folder to ssh) so differently written
    /// paths to the same file compare equal.
    private nonisolated static func normalized(_ path: String, home: String) -> String {
        var expanded = path
        for prefix in ["~/", "%d/"] where expanded.hasPrefix(prefix) {
            expanded = home + "/" + expanded.dropFirst(prefix.count)
        }
        return (expanded as NSString).standardizingPath
    }
}
