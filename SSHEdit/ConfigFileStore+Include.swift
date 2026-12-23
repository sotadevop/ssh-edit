import Foundation

/// A config file pulled in by an `Include` line. Shown read-only.
nonisolated struct IncludedFile: Identifiable, Equatable, Sendable {
    let url: URL
    let config: SSHConfig

    var id: String { url.path(percentEncoded: false) }

    var displayPath: String {
        (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }
}

extension ConfigFileStore {
    /// ssh's own limit for Includes inside Includes.
    private static let maxIncludeDepth = 16

    /// Reads the files the config includes, the way ssh finds them: "~" is the home folder,
    /// a relative path is inside the SSH folder, and "*" and "?" match several files.
    func includedFiles(of config: SSHConfig) -> [IncludedFile] {
        var found: [IncludedFile] = []
        var seen: Set<String> = [url.resolvingSymlinksInPath().path(percentEncoded: false)]
        collect(config.includePatterns, depth: 1, into: &found, seen: &seen)
        return found
    }

    private func collect(_ patterns: [String], depth: Int, into found: inout [IncludedFile], seen: inout Set<String>) {
        guard depth <= Self.maxIncludeDepth else { return }
        for pattern in patterns {
            for file in matchingFiles(pattern) {
                let key = file.resolvingSymlinksInPath().path(percentEncoded: false)
                guard !seen.contains(key), mayRead(file),
                      let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8)
                else { continue }
                seen.insert(key)
                let included = IncludedFile(url: file, config: SSHConfig(text: text))
                found.append(included)
                collect(included.config.includePatterns, depth: depth + 1, into: &found, seen: &seen)
            }
        }
    }

    private func matchingFiles(_ pattern: String) -> [URL] {
        var path = pattern
        if path.hasPrefix("~/") {
            path = homePath + "/" + path.dropFirst(2)
        } else if !path.hasPrefix("/") {
            path = url.deletingLastPathComponent().appending(path: path).path(percentEncoded: false)
        }
        var result = glob_t()
        defer { globfree(&result) }
        guard glob(path, 0, nil, &result) == 0 else { return [] }
        return (0..<Int(result.gl_pathc)).compactMap { index in
            result.gl_pathv[index].map { URL(filePath: String(cString: $0)) }
        }
        .sorted { $0.path(percentEncoded: false) < $1.path(percentEncoded: false) }
    }

    /// An Include like "~/.ssh/*" would also match keys. The app never opens a private key,
    /// so it skips anything that looks like one, or like another SSH file that isn't a config.
    private func mayRead(_ file: URL) -> Bool {
        let name = file.lastPathComponent
        let files = FileManager.default
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: file.path(percentEncoded: false), isDirectory: &isFolder), !isFolder.boolValue
        else { return false }
        if name.hasSuffix(".pub") || name.hasPrefix("id_") || name.hasPrefix("known_hosts")
            || name == "authorized_keys" || name.contains(".backup-") {
            return false
        }
        // A file with a ".pub" partner is the private half of a key pair.
        let partner = file.deletingLastPathComponent().appending(path: name + ".pub")
        return !files.fileExists(atPath: partner.path(percentEncoded: false))
    }
}
