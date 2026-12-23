import Foundation
import Testing
@testable import SSHEdit

// Made-up data only (example.com, 192.0.2.x). Keys are throwaway ones made in a temp folder.

struct InheritanceTests {
    @Test func wildcardsMatchLikeSSH() {
        #expect(SSHConfig.wildcard("*", matches: "web"))
        #expect(SSHConfig.wildcard("web*", matches: "WEB-1"))
        #expect(SSHConfig.wildcard("db?", matches: "db1"))
        #expect(!SSHConfig.wildcard("db?", matches: "db12"))
        #expect(!SSHConfig.patterns(["*", "!web"], match: "web"))
        #expect(SSHConfig.patterns(["*", "!web"], match: "db"))
    }

    @Test func hostShowsValuesFromHostStar() {
        let config = SSHConfig(text: """
        Compression yes

        Host web
            HostName 192.0.2.10
            Port 2222

        Match host web
            User ignored

        Host *
            Port 2200
            ServerAliveInterval 60
            IdentityFile ~/.ssh/id_example

        """)
        let inherited = config.inheritedValues(for: config.hosts[0])
        #expect(inherited["serveraliveinterval"] == InheritedValue(value: "60", source: "Host *", overridesOwn: false))
        #expect(inherited["identityfile"]?.value == "~/.ssh/id_example")
        #expect(inherited["compression"]?.source == "the top of the file")
        #expect(inherited["port"] == nil, "the host's own port comes first, so it wins")
        #expect(inherited["user"] == nil, "Match blocks can't be judged without ssh")
    }

    @Test func earlierBlockOverridesTheHostsOwnValue() {
        let config = SSHConfig(text: "Host *\n    Port 2200\n\nHost web\n    Port 2222\n")
        let web = config.hosts[1]
        #expect(config.inheritedValues(for: web)["port"] == InheritedValue(value: "2200", source: "Host *", overridesOwn: true))
    }

    @Test func switchFollowsInheritedValueAndWritesOnlyWhatDiffers() {
        let config = SSHConfig(text: "Host web\n    HostName 192.0.2.10\n\nHost *\n    Compression yes\n")
        var draft = HostDraft(config.hosts[0])
        let inherited = config.inheritedValues(for: config.hosts[0])["compression"]?.value
        #expect(draft.isOn(.compression, inherited: inherited))

        draft.set(.compression, on: false, inherited: inherited)
        #expect(draft[.compression] == "no", "turning off an inherited yes needs its own line")
        draft.set(.compression, on: true, inherited: inherited)
        #expect(draft[.compression] == "", "back on means no line, Host * already says yes")
    }
}

@MainActor
struct KeyTests {
    private let folder: URL
    private let configURL: URL
    private let store: ConfigFileStore

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "SSHEditKeyTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        configURL = folder.appending(path: "fake_config")
        store = ConfigFileStore(url: configURL)
    }

    private func path(_ name: String) -> String { folder.appending(path: name).path(percentEncoded: false) }

    /// A real, throwaway key without a passphrase, so fingerprints can be checked against ssh-keygen.
    private func makeKey(_ name: String) throws {
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "test@example.com", "-f", path(name)])
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    @Test func listsKeysWithTheFingerprintSSHShows() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try makeKey("id_test")
        let keys = store.keys()
        #expect(keys.map(\.name) == ["id_test"])
        #expect(keys.first?.type == "ED25519")
        #expect(keys.first?.comment == "test@example.com")

        let expected = try run("/usr/bin/ssh-keygen", ["-l", "-E", "sha256", "-f", path("id_test.pub")])
            .split(separator: " ")[1]
        #expect(keys.first?.fingerprint == String(expected))
        #expect(try store.publicKeyText(of: keys[0]).hasPrefix("ssh-ed25519 "))
    }

    @Test func renameMovesBothFilesAndUpdatesEveryHost() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try makeKey("id_old")
        let original = """
        Host web
            HostName 192.0.2.10
            IdentityFile \(path("id_old")) # main key

        Host db
            IdentityFile \(path("id_other"))

        """
        try Data(original.utf8).write(to: configURL)

        let model = ConfigModel(store: store)
        model.reload()
        let key = try #require(model.sshKeys.first)
        #expect(model.hosts(using: key).map(\.title) == ["web"])

        try model.renameKey(key, to: "id_new")

        let files = FileManager.default
        #expect(!files.fileExists(atPath: path("id_old")) && !files.fileExists(atPath: path("id_old.pub")))
        #expect(files.fileExists(atPath: path("id_new")) && files.fileExists(atPath: path("id_new.pub")))
        let saved = try String(contentsOf: configURL, encoding: .utf8)
        #expect(saved == original.replacingOccurrences(of: path("id_old"), with: path("id_new")))
    }

    @Test func renameKeepsTildePathsAndComments() {
        var config = SSHConfig(text: "Host web\n  IdentityFile ~/.ssh/id_old # main\n  IdentityFile %d/.ssh/id_old\n")
        config.renameIdentityFiles(from: "/home/example/.ssh/id_old", toName: "id_new", home: "/home/example")
        #expect(config.text == "Host web\n  IdentityFile ~/.ssh/id_new # main\n  IdentityFile %d/.ssh/id_new\n")
    }

    @Test func keyNamesAreChecked() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try makeKey("id_taken")
        #expect(store.problem(withKeyName: "id_free") == nil)
        #expect(store.problem(withKeyName: "id_taken") != nil)
        #expect(store.problem(withKeyName: "../id") != nil)
        #expect(store.problem(withKeyName: "-oProxyCommand") != nil)
        #expect(store.problem(withKeyName: "id.pub") != nil)
        #expect(throws: ConfigFileStore.KeyError.self) {
            try store.renameKey(store.keys()[0], to: "id_taken", config: nil, original: nil)
        }
    }

    @Test func failedConfigSaveUndoesTheRename() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try makeKey("id_old")
        try Data("Host web\n    IdentityFile \(path("id_old"))\n".utf8).write(to: configURL)
        let model = ConfigModel(store: store)
        model.reload()
        let key = try #require(model.sshKeys.first)
        let pending = try #require(model.previewKeyRename(key, to: "id_new"))

        // Someone else edits the file in the meantime, so the safe save refuses.
        try Data("Host web\n    IdentityFile \(path("id_old"))\n    User changed\n".utf8).write(to: configURL)
        #expect(throws: ConfigFileStore.SaveError.self) {
            try store.renameKey(key, to: "id_new", config: pending.edited, original: pending.original)
        }
        #expect(FileManager.default.fileExists(atPath: path("id_old")))
        #expect(FileManager.default.fileExists(atPath: path("id_old.pub")))
        #expect(!FileManager.default.fileExists(atPath: path("id_new")))
    }
}

struct TerminalTests {
    private func host(_ patterns: [String]) -> HostEntry {
        HostEntry(id: 0, patterns: patterns, identityFiles: [], lineRange: 0..<1)
    }

    @Test func onlyPlainNamesAreOpened() {
        #expect(TerminalLauncher.alias(for: host(["web-1.example.com"])) == "web-1.example.com")
        #expect(TerminalLauncher.alias(for: host(["-oProxyCommand=x"])) == nil)
        #expect(TerminalLauncher.alias(for: host(["we b"])) == nil)
        #expect(!TerminalLauncher.canOpen(host(["*"])))
    }
}
