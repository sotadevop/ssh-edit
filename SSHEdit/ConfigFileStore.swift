import Foundation

/// A key the user can pick for IdentityFile: its name and the path ssh should use.
nonisolated struct KeyFile: Hashable, Sendable {
    let name: String
    let path: String
}

/// The only part of the app that touches the disk. Keeping all file access here
/// means turning on the App Sandbox later only changes this file.
nonisolated struct ConfigFileStore: Sendable {
    let url: URL

    enum LoadError: LocalizedError {
        case notUTF8
        case notRoundTripSafe
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .notUTF8:
                "The file is not plain UTF-8 text, so SSHEdit leaves it alone."
            case .notRoundTripSafe:
                "SSHEdit can't read this file without changing it, so it leaves it alone."
            case .unreadable(let reason):
                reason
            }
        }
    }

    enum SaveError: LocalizedError {
        case changedOnDisk
        case checkFailed(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .changedOnDisk:
                "The file was changed outside SSHEdit since it was loaded. Reload, then make your change again."
            case .checkFailed(let message):
                "ssh rejected the new version, so nothing was saved.\n\(message)"
            case .writeFailed(let reason):
                "Saving failed, the file was not changed. \(reason)"
            }
        }
    }

    /// Dated backups kept next to the config; older ones are deleted.
    static let backupsToKeep = 10

    /// The user's config, or in debug builds a test file named by SSHEDIT_CONFIG_PATH,
    /// so checks can run on fake data without opening the real config.
    static var standard: ConfigFileStore {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["SSHEDIT_CONFIG_PATH"], !path.isEmpty {
            return ConfigFileStore(url: URL(filePath: path))
        }
        // Tests run inside the app, so its window would otherwise open the real config.
        if environment["XCTestConfigurationFilePath"] != nil {
            return ConfigFileStore(url: FileManager.default.temporaryDirectory.appending(path: "SSHEdit-no-config-during-tests"))
        }
        #endif
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ConfigFileStore(url: home.appending(path: ".ssh/config"))
    }

    /// Path for display, with the home folder shortened to "~".
    var displayPath: String {
        (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }

    /// Keys next to the config, found only by the names of their ".pub" files.
    /// This listing reads folder names only; `keys()` also reads the public halves.
    func keyFiles() -> [KeyFile] {
        let folder = url.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names
            .filter { $0.hasSuffix(".pub") }
            .map { String($0.dropLast(4)) }
            // Offer a key only if its private half is there (checked by name, not opened).
            .filter { FileManager.default.fileExists(atPath: folder.appending(path: $0).path(percentEncoded: false)) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { name in
                let path = folder.appending(path: name).path(percentEncoded: false)
                return KeyFile(name: name, path: (path as NSString).abbreviatingWithTildeInPath)
            }
    }

    /// Returns nil when the file doesn't exist yet, which is normal on a fresh Mac.
    func load() throws -> SSHConfig? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw LoadError.unreadable(error.localizedDescription)
        }

        guard let text = String(data: data, encoding: .utf8) else { throw LoadError.notUTF8 }
        let config = SSHConfig(text: text)
        // Saving relies on unedited lines coming back unchanged, so refuse
        // anything (like a byte order mark) that wouldn't survive the trip.
        guard Data(config.text.utf8) == data else { throw LoadError.notRoundTripSafe }
        return config
    }

    /// Replaces the file with `config`. Order matters: refuse if the file changed since
    /// `original` was loaded, back it up, write a temp file, let ssh check it, and only
    /// then swap it in with one atomic rename. Any failure leaves the file untouched.
    func save(_ config: SSHConfig, replacing original: SSHConfig, now: Date = .now) throws {
        // Follow a symlink (e.g. into a dotfiles folder) so the link itself is kept.
        let target = url.resolvingSymlinksInPath()
        let folder = target.deletingLastPathComponent()
        let name = target.lastPathComponent
        let files = FileManager.default

        guard let current = try? Data(contentsOf: target), current == Data(original.text.utf8) else {
            throw SaveError.changedOnDisk
        }

        try backUp(current, in: folder, named: name, at: now)

        // Same folder as the target, so the final rename is atomic.
        let temp = folder.appending(path: ".\(name).sshedit-\(UUID().uuidString)")
        defer { try? files.removeItem(at: temp) }
        guard files.createFile(atPath: temp.path(percentEncoded: false), contents: Data(config.text.utf8),
                               attributes: [.posixPermissions: 0o600]) else {
            throw SaveError.writeFailed("Couldn't write a temporary file in \(folder.path(percentEncoded: false)).")
        }

        try check(temp, shownAs: name)

        guard rename(temp.path(percentEncoded: false), target.path(percentEncoded: false)) == 0 else {
            throw SaveError.writeFailed(String(cString: strerror(errno)))
        }
    }

    /// Writes an owner-only copy named like "config.backup-20261216-134501" and prunes old ones.
    /// Also used for known_hosts, so both files keep the same kind of backups.
    func backUp(_ data: Data, in folder: URL, named name: String, at date: Date) throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let prefix = "\(name).backup-"
        let files = FileManager.default

        var backup = folder.appending(path: prefix + formatter.string(from: date))
        var counter = 2
        while files.fileExists(atPath: backup.path(percentEncoded: false)) {
            backup = folder.appending(path: prefix + formatter.string(from: date) + "-\(counter)")
            counter += 1
        }
        guard files.createFile(atPath: backup.path(percentEncoded: false), contents: data,
                               attributes: [.posixPermissions: 0o600]) else {
            throw SaveError.writeFailed("Couldn't write the backup, so nothing was saved.")
        }

        // Timestamps sort by name, so everything before the newest ones is old.
        let backups = (try? files.contentsOfDirectory(atPath: folder.path(percentEncoded: false)))?
            .filter { $0.hasPrefix(prefix) }
            .sorted() ?? []
        for old in backups.dropLast(Self.backupsToKeep) {
            try? files.removeItem(at: folder.appending(path: old))
        }
    }

    /// Lets ssh itself parse the file. `-G` prints the resolved settings and exits
    /// without connecting; canonicalization is off so it doesn't look up hostnames.
    private func check(_ file: URL, shownAs name: String) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/ssh")
        process.arguments = ["-G", "-F", file.path(percentEncoded: false),
                             "-o", "CanonicalizeHostname=no", "sshedit-check.invalid"]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw SaveError.checkFailed("Couldn't run ssh: \(error.localizedDescription)")
        }
        // A "Match exec" command in the config could hang; don't wait forever.
        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
        let output = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()

        guard process.terminationStatus == 0, process.terminationReason == .exit else {
            let message = String(decoding: output, as: UTF8.self)
                .replacingOccurrences(of: file.path(percentEncoded: false), with: name)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw SaveError.checkFailed(message.isEmpty ? "ssh stopped without a message." : message)
        }
    }
}
