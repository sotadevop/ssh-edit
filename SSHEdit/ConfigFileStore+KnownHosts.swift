import Foundation

/// What ssh remembers about one server's identity, the record behind the
/// "REMOTE HOST IDENTIFICATION HAS CHANGED" warning.
nonisolated struct ServerIdentity: Equatable, Sendable {
    /// The name ssh files the server under: its address, "[address]:port" when the port
    /// isn't 22, or the HostKeyAlias.
    let name: String
    /// The known_hosts files that hold an entry for `name`; empty if ssh hasn't saved it yet.
    let files: [URL]

    var isSaved: Bool { !files.isEmpty }
}

nonisolated extension ConfigFileStore {
    enum KnownHostsError: LocalizedError {
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .failed(let reason): reason
            }
        }
    }

    /// Asks ssh where and under which name it keeps `alias`'s identity, then looks for it
    /// there. Both steps only read files; nothing connects to the server.
    func serverIdentity(of alias: String) throws -> ServerIdentity {
        // A name starting with "-" would reach ssh as an option instead of a host.
        guard !alias.isEmpty, !alias.hasPrefix("-") else { throw KnownHostsError.failed("SSHEdit can't look up this host name.") }

        let result = try run("/usr/bin/ssh", ["-G", "-F", url.path(percentEncoded: false),
                                              "-o", "CanonicalizeHostname=no", alias])
        guard result.status == 0 else {
            throw KnownHostsError.failed("ssh couldn't read the settings for \(alias).")
        }
        var settings: [String: String] = [:]
        for line in result.output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2 { settings[parts[0]] = parts[1] }
        }

        let name: String
        if let hostKeyAlias = settings["hostkeyalias"] {
            name = hostKeyAlias
        } else if let address = settings["hostname"] {
            let port = settings["port"] ?? "22"
            name = port == "22" ? address : "[\(address)]:\(port)"
        } else {
            throw KnownHostsError.failed("ssh didn't say which address \(alias) uses.")
        }

        // ssh has already filled in "~" and "%u" here. /dev/null means "remember nothing".
        let files = (settings["userknownhostsfile"] ?? "")
            .split(separator: " ")
            .map(String.init)
            .filter { $0 != "/dev/null" && $0 != "none" }
            .map { URL(filePath: $0).resolvingSymlinksInPath() }
        return ServerIdentity(name: name, files: try files.filter { try contains(name, in: $0) })
    }

    /// Backs up each known_hosts file that has the server, then lets ssh-keygen remove its
    /// lines. ssh-keygen rewrites the file through a temp file and keeps every other line,
    /// and refuses a file it can't fully read instead of damaging it.
    func forget(_ identity: ServerIdentity, now: Date = .now) throws {
        for file in identity.files {
            let data: Data
            do {
                data = try Data(contentsOf: file)
            } catch {
                throw KnownHostsError.failed("Couldn't read \(file.lastPathComponent): \(error.localizedDescription)")
            }
            try backUp(data, in: file.deletingLastPathComponent(), named: file.lastPathComponent, at: now)

            let result = try run("/usr/bin/ssh-keygen", ["-R", identity.name, "-f", file.path(percentEncoded: false)])
            let stillThere = try contains(identity.name, in: file)
            guard result.status == 0, !stillThere else {
                let message = result.errors.trimmingCharacters(in: .whitespacesAndNewlines)
                throw KnownHostsError.failed("ssh-keygen couldn't remove \(identity.name) from \(file.lastPathComponent). \(message)")
            }
        }
    }

    private func contains(_ name: String, in file: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return false }
        // ssh-keygen also finds names that are stored scrambled (HashKnownHosts).
        let result = try run("/usr/bin/ssh-keygen", ["-F", name, "-f", file.path(percentEncoded: false)])
        switch result.status {
        case 0: return true
        case 1: return false
        default: throw KnownHostsError.failed("ssh-keygen couldn't read \(file.lastPathComponent).")
        }
    }

    private func run(_ tool: String, _ arguments: [String]) throws -> (status: Int32, output: String, errors: String) {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw KnownHostsError.failed("Couldn't run \(URL(filePath: tool).lastPathComponent): \(error.localizedDescription)")
        }
        // A "Match exec" command in the config could hang; don't wait forever.
        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
        // Read stderr on the side so neither pipe can fill up and stall the tool.
        nonisolated(unsafe) var errorData = Data()
        let reader = DispatchWorkItem { errorData = errors.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(execute: reader)
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        reader.wait()
        process.waitUntilExit()
        timeout.cancel()
        return (process.terminationStatus, String(decoding: outputData, as: UTF8.self),
                String(decoding: errorData, as: UTF8.self))
    }
}
