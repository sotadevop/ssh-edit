import CryptoKit
import Foundation

/// The kinds of key the app offers. ED25519 is the modern default; post-quantum keys
/// only work with very new servers, and RSA is for old ones.
nonisolated enum KeyType: String, CaseIterable, Identifiable, Sendable {
    case ed25519, postQuantum, rsa

    var id: Self { self }

    var title: String {
        switch self {
        case .ed25519: "ED25519 (recommended)"
        case .postQuantum: "Post-Quantum ML-DSA-44 + Ed25519 (newest servers only)"
        case .rsa: "RSA 4096 (for older servers)"
        }
    }

    /// The types this Mac's ssh-keygen can make. Post-quantum keys need the OpenSSH that comes
    /// with macOS 27.2; older systems don't list them, so they aren't offered there.
    static let available: [KeyType] = {
        let ssh = Process()
        ssh.executableURL = URL(filePath: "/usr/bin/ssh")
        ssh.arguments = ["-Q", "key"]
        let output = Pipe()
        ssh.standardOutput = output
        ssh.standardError = FileHandle.nullDevice
        guard (try? ssh.run()) != nil else { return [.ed25519, .rsa] }
        let types = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ssh.waitUntilExit()
        let postQuantum = types.split(separator: "\n").contains("ssh-mldsa44-ed25519")
        return allCases.filter { $0 != .postQuantum || postQuantum }
    }()

    var arguments: [String] {
        switch self {
        case .ed25519: ["-t", "ed25519"]
        case .postQuantum: ["-t", "mldsa44-ed25519"]
        case .rsa: ["-t", "rsa", "-b", "4096"]
        }
    }
}

/// A key pair in the SSH folder, described only from its public ".pub" file.
nonisolated struct SSHKey: Identifiable, Hashable, Sendable {
    let name: String
    let privateURL: URL
    let publicURL: URL
    /// For example "ED25519" or "RSA".
    let type: String
    let comment: String
    /// "SHA256:…", the same text `ssh-keygen -l` and GitHub show.
    let fingerprint: String
    /// When the key was made, from the ".pub" file's date; used to sort by most recent.
    var created: Date?

    var id: String { name }

    var displayPath: String {
        (privateURL.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }
}

// Key files live next to the config, so they go through the same single component.
// The app never opens the private half of a key: it only renames it or moves it to
// the Trash as a file, and leaves creating and changing keys to Apple's ssh-keygen.
// The only key file the app reads itself is the public ".pub" file.
extension ConfigFileStore {
    enum KeyError: LocalizedError {
        case invalidName(String)
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .invalidName(let message): message
            case .failed(let message): message
            }
        }
    }

    private var keyFolder: URL { url.deletingLastPathComponent() }

    /// The folder ssh expands "~" to, used to match IdentityFile paths to key files.
    var homePath: String {
        FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    }

    /// Every key pair whose ".pub" file has a private file next to it.
    func keys() -> [SSHKey] {
        keyFiles().compactMap { file in
            let privateURL = keyFolder.appending(path: file.name)
            let publicURL = keyFolder.appending(path: file.name + ".pub")
            guard let text = try? String(contentsOf: publicURL, encoding: .utf8),
                  var key = Self.describe(publicKey: text, name: file.name, privateURL: privateURL, publicURL: publicURL)
            else { return nil }
            let attributes = try? FileManager.default.attributesOfItem(atPath: publicURL.path(percentEncoded: false))
            key.created = attributes?[.creationDate] as? Date
            return key
        }
    }

    /// Reads a ".pub" line like "ssh-ed25519 AAAA… comment". The fingerprint is the
    /// SHA-256 of the key data, written the way OpenSSH writes it.
    static func describe(publicKey text: String, name: String, privateURL: URL, publicURL: URL) -> SSHKey? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return nil }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return SSHKey(
            name: name, privateURL: privateURL, publicURL: publicURL,
            type: typeName(String(parts[0])),
            comment: parts.count > 2 ? String(parts[2]) : "",
            fingerprint: "SHA256:" + digest
        )
    }

    private static func typeName(_ algorithm: String) -> String {
        switch algorithm {
        case "ssh-ed25519": "ED25519"
        case "sk-ssh-ed25519@openssh.com": "ED25519 (security key)"
        case "ssh-mldsa44-ed25519": "ML-DSA-44 + Ed25519 (post-quantum)"
        case "ssh-rsa": "RSA"
        case "ssh-dss": "DSA (outdated)"
        case let other where other.hasPrefix("ecdsa-sha2-"): "ECDSA"
        case let other where other.hasPrefix("sk-ecdsa-sha2-"): "ECDSA (security key)"
        default: algorithm
        }
    }

    /// The public key text, for pasting into GitHub, Forgejo and similar.
    func publicKeyText(of key: SSHKey) throws -> String {
        do {
            return try String(contentsOf: key.publicURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            throw KeyError.failed("Couldn't read \(key.name).pub: \(error.localizedDescription)")
        }
    }

    /// Why `name` can't be a new key name, or nil if it can.
    func problem(withKeyName name: String) -> String? {
        if name.isEmpty { return "Enter a name." }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        if name.unicodeScalars.contains(where: { !allowed.contains($0) || !$0.isASCII }) {
            return "Use only letters, numbers, dots, dashes and underscores."
        }
        if name.hasPrefix(".") || name.hasPrefix("-") { return "The name can't start with a dot or a dash." }
        if name.hasSuffix(".pub") { return "Leave out .pub; it's added for you." }
        let files = FileManager.default
        for candidate in [name, name + ".pub"]
        where files.fileExists(atPath: keyFolder.appending(path: candidate).path(percentEncoded: false)) {
            return "A file named \(candidate) already exists."
        }
        return nil
    }

    /// Renames both files of the key, then saves the config with its IdentityFile lines
    /// updated. If any step fails, the steps already done are undone.
    func renameKey(_ key: SSHKey, to newName: String, config: SSHConfig?, original: SSHConfig?) throws {
        if let problem = problem(withKeyName: newName) { throw KeyError.invalidName(problem) }
        let files = FileManager.default
        let newPrivate = keyFolder.appending(path: newName)
        let newPublic = keyFolder.appending(path: newName + ".pub")

        do {
            try files.moveItem(at: key.privateURL, to: newPrivate)
        } catch {
            throw KeyError.failed("Couldn't rename \(key.name): \(error.localizedDescription)")
        }
        do {
            try files.moveItem(at: key.publicURL, to: newPublic)
        } catch {
            try? files.moveItem(at: newPrivate, to: key.privateURL)
            throw KeyError.failed("Couldn't rename \(key.name).pub, so nothing was changed: \(error.localizedDescription)")
        }
        if let config, let original, config != original {
            do {
                try save(config, replacing: original)
            } catch {
                try? files.moveItem(at: newPublic, to: key.publicURL)
                try? files.moveItem(at: newPrivate, to: key.privateURL)
                throw error
            }
        }
    }

    // MARK: - Creating keys and changing them, done by Apple's ssh-keygen

    /// Why a key comment can't be used, or nil if it can. It ends up on one line of the .pub file.
    static func problem(withComment comment: String) -> String? {
        if comment.contains(where: { $0.isNewline || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }) {
            return "Line breaks and control characters aren't allowed."
        }
        if comment.count > 200 { return "Keep the comment under 200 characters." }
        return nil
    }

    /// Whether the key needs a passphrase. ssh-keygen tries an empty one; the app never
    /// sees the key itself.
    func isPassphraseProtected(_ key: SSHKey) -> Bool {
        let result = try? runKeygen(["-y", "-P", "", "-f", key.privateURL.path(percentEncoded: false)], input: "")
        return result?.status != 0
    }

    /// Creates a new key pair next to the config. An empty passphrase means none.
    func createKey(named name: String, type: KeyType, comment: String, passphrase: String) throws -> SSHKey {
        if let problem = problem(withKeyName: name) { throw KeyError.invalidName(problem) }
        if let problem = Self.problem(withComment: comment) { throw KeyError.invalidName(problem) }
        try FileManager.default.createDirectory(at: keyFolder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let privateURL = keyFolder.appending(path: name)
        try runKeygenOrThrow(["-q"] + type.arguments + ["-C", comment, "-f", privateURL.path(percentEncoded: false)],
                             input: [passphrase, passphrase], action: "create the key")
        guard let key = keys().first(where: { $0.name == name }) else {
            throw KeyError.failed("ssh-keygen finished, but the new key wasn't found.")
        }
        return key
    }

    /// Changes the comment in both key files. ssh-keygen needs the passphrase to rewrite the private file.
    func setComment(_ comment: String, of key: SSHKey, passphrase: String) throws {
        if let problem = Self.problem(withComment: comment) { throw KeyError.invalidName(problem) }
        try runKeygenOrThrow(["-c", "-C", comment, "-f", key.privateURL.path(percentEncoded: false)],
                             input: [passphrase], action: "change the comment")
    }

    /// Sets a new passphrase; an empty one removes it. `old` is nil for a key without one.
    func changePassphrase(of key: SSHKey, from old: String?, to new: String) throws {
        try runKeygenOrThrow(["-p", "-f", key.privateURL.path(percentEncoded: false)],
                             input: (old.map { [$0] } ?? []) + [new, new], action: "change the passphrase")
    }

    private func runKeygenOrThrow(_ arguments: [String], input: [String], action: String) throws {
        let result = try runKeygen(arguments, input: input.map { $0 + "\n" }.joined())
        guard result.status == 0 else {
            if result.message.contains("incorrect passphrase") {
                throw KeyError.failed("The passphrase is wrong, so nothing was changed.")
            }
            let detail = result.message.split(separator: "\n").last.map(String.init) ?? "No message."
            throw KeyError.failed("ssh-keygen couldn't \(action): \(detail)")
        }
    }

    /// Runs ssh-keygen with passphrases sent through a pipe, never on the command line,
    /// so they don't show up in the list of running programs. Nothing is logged.
    private func runKeygen(_ arguments: [String], input: String) throws -> (status: Int32, message: String) {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/ssh-keygen")
        process.arguments = arguments
        // Without these, ssh-keygen could ask a separate helper program instead of reading the pipe.
        var environment = ProcessInfo.processInfo.environment
        environment["DISPLAY"] = nil
        environment["SSH_ASKPASS"] = nil
        environment["SSH_ASKPASS_REQUIRE"] = nil
        process.environment = environment

        let stdin = Pipe(), errors = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        do {
            try process.run()
        } catch {
            throw KeyError.failed("Couldn't run ssh-keygen: \(error.localizedDescription)")
        }
        stdin.fileHandleForWriting.write(Data(input.utf8))
        try? stdin.fileHandleForWriting.close()

        // Making a large RSA key can take a moment, but nothing here should hang for good.
        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeout)
        let output = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }

    /// Moves both files of the key to the Trash, where the user can put them back.
    func trashKey(_ key: SSHKey) throws {
        let files = FileManager.default
        do {
            try files.trashItem(at: key.publicURL, resultingItemURL: nil)
            try files.trashItem(at: key.privateURL, resultingItemURL: nil)
        } catch {
            throw KeyError.failed("Couldn't move \(key.name) to the Trash: \(error.localizedDescription)")
        }
    }

    /// File names and change dates in the SSH folder. If this is the same as last time,
    /// nothing changed outside the app and there's no need to read anything again.
    func folderStamp() -> [String] {
        let files = FileManager.default
        let names = (try? files.contentsOfDirectory(atPath: keyFolder.path(percentEncoded: false))) ?? []
        return names.sorted().map { name in
            let path = keyFolder.appending(path: name).path(percentEncoded: false)
            let date = (try? files.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            return "\(name) \(date?.timeIntervalSince1970 ?? 0)"
        }
    }
}
