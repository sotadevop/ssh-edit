import Foundation

/// A setting a host gets from somewhere else in the file, such as `Host *`.
nonisolated struct InheritedValue: Equatable, Sendable {
    let value: String
    /// Where it comes from, as the user would recognize it: "Host *" or "the top of the file".
    let source: String
    /// The other block comes first in the file, so ssh uses it even though the host sets its own.
    let overridesOwn: Bool
}

extension SSHConfig {
    /// Settings that apply to `host` from other blocks, keyed by lowercased keyword.
    ///
    /// ssh reads the file top to bottom and keeps the first value it finds for each
    /// setting, from every block whose patterns match the name you typed. Match blocks
    /// and included files can't be judged without running ssh, so they are left out.
    nonisolated func inheritedValues(for host: HostEntry) -> [String: InheritedValue] {
        guard let name = host.patterns.first(where: { !Self.isWildcard($0) }) else { return [:] }

        var result: [String: InheritedValue] = [:]
        var decided: Set<String> = []
        var block: (source: String, applies: Bool, isOwn: Bool)? = ("the top of the file", true, false)

        for (index, line) in lines.enumerated() {
            guard let keyword = line.keyword else { continue }
            switch keyword {
            case "host":
                let patterns = line.arguments
                block = ("Host " + patterns.joined(separator: " "),
                         Self.patterns(patterns, match: name),
                         index == host.id)
                continue
            case "match":
                block = nil
                continue
            case "include":
                continue
            default:
                break
            }
            guard let current = block, current.applies, !decided.contains(keyword),
                  let value = line.arguments.first else { continue }
            decided.insert(keyword)
            if current.isOwn { continue }

            // ssh tries every IdentityFile, so an earlier one adds to the host's key instead of replacing it.
            let ownValue = keyword == "identityfile" ? nil : host.value(for: keyword)
            if keyword == "identityfile", !host.identityFiles.isEmpty { continue }
            result[keyword] = InheritedValue(value: value, source: current.source, overridesOwn: ownValue != nil)
        }
        return result
    }

    private nonisolated static func isWildcard(_ pattern: String) -> Bool {
        pattern.contains("*") || pattern.contains("?") || pattern.hasPrefix("!")
    }

    /// A Host line applies when any pattern matches and no "!" pattern does.
    nonisolated static func patterns(_ patterns: [String], match name: String) -> Bool {
        var matched = false
        for pattern in patterns {
            if pattern.hasPrefix("!") {
                if wildcard(String(pattern.dropFirst()), matches: name) { return false }
            } else if wildcard(pattern, matches: name) {
                matched = true
            }
        }
        return matched
    }

    /// "*" matches any run of characters and "?" exactly one, ignoring case like ssh does for host names.
    nonisolated static func wildcard(_ pattern: String, matches name: String) -> Bool {
        let p = Array(pattern.lowercased()), n = Array(name.lowercased())
        var pi = 0, ni = 0, starP = -1, starN = 0
        while ni < n.count {
            if pi < p.count, p[pi] == "?" || p[pi] == n[ni] {
                pi += 1; ni += 1
            } else if pi < p.count, p[pi] == "*" {
                starP = pi; starN = ni; pi += 1
            } else if starP >= 0 {
                pi = starP + 1; starN += 1; ni = starN
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}
