import Foundation
import Testing
@testable import SSHEdit

// Made-up servers in a throwaway folder. The config points UserKnownHostsFile there,
// so the real known_hosts is never read or changed.

/// The public half of a key made only for these tests.
private let serverKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMpoIexOGPDJXEKHC4xDp+vhmnMPXIYGceULCK9BD48I"

struct KnownHostsTests {
    private let folder: URL
    private let config: URL
    private let knownHosts: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "SSHEditKnownHostsTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        config = folder.appending(path: "fake_config")
        knownHosts = folder.appending(path: "known_hosts")
        try write(config, """
        Host web
            HostName 192.0.2.10
            Port 2222
        Host db
            HostName 192.0.2.11
        Host git
            HostName git.example.com
            HostKeyAlias example-git
        Host throwaway
            HostName 192.0.2.99
            UserKnownHostsFile /dev/null
        Host *
            UserKnownHostsFile \(knownHosts.path(percentEncoded: false))

        """)
        try write(knownHosts, """
        # servers for testing
        [192.0.2.10]:2222 \(serverKey)
        192.0.2.11 \(serverKey)
        example-git \(serverKey)

        """)
    }

    private func write(_ url: URL, _ text: String) throws {
        try Data(text.utf8).write(to: url)
    }

    private func contents(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private var store: ConfigFileStore { ConfigFileStore(url: config) }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func findsTheServerUnderItsPort() throws {
        defer { cleanUp() }
        let identity = try store.serverIdentity(of: "web")
        #expect(identity.name == "[192.0.2.10]:2222")
        #expect(identity.files == [knownHosts.resolvingSymlinksInPath()])
    }

    @Test func usesHostKeyAliasWithoutThePort() throws {
        defer { cleanUp() }
        #expect(try store.serverIdentity(of: "git").name == "example-git")
    }

    @Test func reportsAServerSSHHasNotSavedYet() throws {
        defer { cleanUp() }
        try write(config, "Host new\n    HostName 192.0.2.50\n    UserKnownHostsFile \(knownHosts.path(percentEncoded: false))\n")
        let identity = try store.serverIdentity(of: "new")
        #expect(identity.name == "192.0.2.50")
        #expect(!identity.isSaved)
    }

    @Test func ignoresAHostThatRemembersNothing() throws {
        defer { cleanUp() }
        #expect(try !store.serverIdentity(of: "throwaway").isSaved)
    }

    @Test func refusesANameThatLooksLikeAnOption() throws {
        defer { cleanUp() }
        #expect(throws: ConfigFileStore.KnownHostsError.self) { try store.serverIdentity(of: "-oProxyCommand=true") }
    }

    @Test func forgetsOnlyThatServerAndBacksUpFirst() throws {
        defer { cleanUp() }
        let before = try contents(knownHosts)
        let mode = try FileManager.default.attributesOfItem(atPath: knownHosts.path())[.posixPermissions] as? Int
        try store.forget(store.serverIdentity(of: "web"))

        #expect(try contents(knownHosts) == """
        # servers for testing
        192.0.2.11 \(serverKey)
        example-git \(serverKey)

        """)
        #expect(try !store.serverIdentity(of: "web").isSaved)
        #expect(try store.serverIdentity(of: "db").isSaved)

        let backups = try FileManager.default.contentsOfDirectory(atPath: folder.path())
            .filter { $0.hasPrefix("known_hosts.backup-") }
        #expect(backups.count == 1)
        #expect(try contents(folder.appending(path: backups[0])) == before)
        let backupMode = try FileManager.default.attributesOfItem(atPath: folder.appending(path: backups[0]).path())[.posixPermissions] as? Int
        #expect(backupMode == 0o600)
        // known_hosts isn't secret; ssh-keygen keeps whatever permissions the user's file had.
        #expect(try FileManager.default.attributesOfItem(atPath: knownHosts.path())[.posixPermissions] as? Int == mode)
    }

    @Test func findsAndForgetsScrambledNames() throws {
        defer { cleanUp() }
        // HashKnownHosts stores names scrambled, as macOS can be set up to do.
        let hash = Process()
        hash.executableURL = URL(filePath: "/usr/bin/ssh-keygen")
        hash.arguments = ["-H", "-f", knownHosts.path(percentEncoded: false)]
        hash.standardOutput = FileHandle.nullDevice
        hash.standardError = FileHandle.nullDevice
        try hash.run()
        hash.waitUntilExit()
        #expect(try !contents(knownHosts).contains("192.0.2.11"))

        let identity = try store.serverIdentity(of: "db")
        #expect(identity.isSaved)
        try store.forget(identity)
        #expect(try !store.serverIdentity(of: "db").isSaved)
        #expect(try store.serverIdentity(of: "web").isSaved)
    }

    @Test func keepsASymlinkedKnownHostsALink() throws {
        defer { cleanUp() }
        let real = folder.appending(path: "dotfiles-known_hosts")
        try FileManager.default.moveItem(at: knownHosts, to: real)
        try FileManager.default.createSymbolicLink(at: knownHosts, withDestinationURL: real)

        try store.forget(store.serverIdentity(of: "web"))

        let type = try FileManager.default.attributesOfItem(atPath: knownHosts.path())[.type] as? FileAttributeType
        #expect(type == .typeSymbolicLink)
        #expect(try !contents(real).contains("2222"))
    }
}

struct HostKindTests {
    private func host(_ name: String, hostName: String? = nil, user: String? = nil) -> HostEntry {
        HostEntry(id: 0, patterns: [name], hostName: hostName, user: user, identityFiles: [], lineRange: 0..<1)
    }

    @Test func sortsCodeHostsIntoServices() {
        #expect(HostKind.guess(for: host("github.com")) == .service)
        #expect(HostKind.guess(for: host("gh", hostName: "ssh.github.com")) == .service)
        #expect(HostKind.guess(for: host("forge", hostName: "git.example.com", user: "git")) == .service)
    }

    @Test func sortsEverythingElseIntoDevices() {
        #expect(HostKind.guess(for: host("printer", hostName: "192.0.2.20", user: "admin")) == .device)
        #expect(HostKind.guess(for: host("lookalike", hostName: "notgithub.com")) == .device)
    }

    @Test func remembersAMoveAndForgetsItWhenItMatchesTheGuess() throws {
        let server = host("web", hostName: "192.0.2.10")
        var choices = HostKindChoices()
        choices.move(server, to: .service)
        #expect(choices.kind(of: server) == .service)

        let restored = try #require(HostKindChoices(rawValue: choices.rawValue))
        #expect(restored.kind(of: server) == .service)

        choices.move(server, to: .device)
        #expect(choices.chosen.isEmpty)
    }

    @Test func keepsAPickedGroupWhenTheHostIsRenamed() {
        var choices = HostKindChoices()
        choices.move(host("web", hostName: "192.0.2.10"), to: .service)
        choices.rename("web", to: "www")
        #expect(choices.kind(of: host("www", hostName: "192.0.2.10")) == .service)
        #expect(choices.chosen["web"] == nil)
    }
}
