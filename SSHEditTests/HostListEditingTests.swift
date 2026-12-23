import Foundation
import Testing
@testable import SSHEdit

// Made-up data only (example.com, 192.0.2.x).

private let sample = """
# Fake config for tests only
Host web
    HostName 192.0.2.10
    User deploy

Host jump
    HostName jump.example.com
    ProxyCommand nc %h %p
    LocalCommand echo connected
    PermitLocalCommand yes
    Port 2200

# defaults for everything
Host *
    ServerAliveInterval 60

"""

struct AddHostTests {
    @Test func goesBeforeHostStarAndItsComment() throws {
        var config = SSHConfig(text: sample)
        let id = try config.addHost(named: "db", hostName: "192.0.2.30")
        #expect(config.text == sample.replacingOccurrences(
            of: "# defaults for everything",
            with: "Host db\n    HostName 192.0.2.30\n\n# defaults for everything"))
        #expect(config.hosts.first { $0.id == id }?.hostName == "192.0.2.30")
    }

    @Test func appendsAtTheEndWithoutCatchAll() throws {
        var config = SSHConfig(text: "Host a\n  HostName a.example.com")
        try config.addHost(named: "b", hostName: "")
        #expect(config.text == "Host a\n  HostName a.example.com\n\nHost b")
    }

    @Test func worksOnAnEmptyFile() throws {
        var config = SSHConfig(text: "")
        let id = try config.addHost(named: "first", hostName: "192.0.2.1")
        #expect(config.text == "Host first\n    HostName 192.0.2.1\n")
        #expect(config.hosts.map(\.id) == [id])
    }

    @Test func goesBeforeMatchAll() throws {
        var config = SSHConfig(text: "Host a\n\nMatch all\n  User x\n")
        try config.addHost(named: "b", hostName: "")
        #expect(config.text == "Host a\n\nHost b\n\nMatch all\n  User x\n")
    }

    @Test(arguments: ["", "two words", "web", "WEB", "*.example.com", "a?b", "!neg", "evil\nProxyCommand x", "a#b"])
    func refusesBadOrDuplicateNames(name: String) {
        var config = SSHConfig(text: sample)
        #expect(throws: EditError.self) { try config.addHost(named: name, hostName: "") }
        #expect(config.text == sample)
    }

    @Test func refusesBadAddress() {
        var config = SSHConfig(text: sample)
        #expect(throws: EditError.self) { try config.addHost(named: "db", hostName: "x\nProxyCommand y") }
    }
}

struct DeleteHostTests {
    @Test func removesTheBlockButKeepsTheNextComment() throws {
        var config = SSHConfig(text: sample)
        try config.deleteHost(config.hosts[1].id)
        #expect(config.text == """
        # Fake config for tests only
        Host web
            HostName 192.0.2.10
            User deploy

        # defaults for everything
        Host *
            ServerAliveInterval 60

        """)
        #expect(config.hosts.map(\.title) == ["web", "*"])
    }

    @Test func removingTheLastBlockKeepsMissingFinalNewline() throws {
        var config = SSHConfig(text: "Host a\n  Port 22\n\nHost b\n  Port 23")
        try config.deleteHost(config.hosts[1].id)
        #expect(config.text == "Host a\n  Port 22\n")
        #expect(config.hosts.map(\.title) == ["a"])
    }

    @Test func removingTheOnlyHostLeavesTheRest() throws {
        var config = SSHConfig(text: "# header\nHost a\n  Port 22\n")
        try config.deleteHost(config.hosts[0].id)
        #expect(config.text == "# header\n")
    }
}

struct DuplicateHostTests {
    @Test func copiesRightBelowUnderTheNewName() throws {
        var config = SSHConfig(text: sample)
        let result = try config.duplicateHost(config.hosts[0].id, as: "web2")
        #expect(config.text == sample.replacingOccurrences(
            of: "    User deploy\n",
            with: "    User deploy\n\nHost web2\n    HostName 192.0.2.10\n    User deploy\n"))
        #expect(result.skipped.isEmpty)
        #expect(config.hosts.first { $0.id == result.id }?.title == "web2")
    }

    @Test func neverCopiesCommandOptions() throws {
        var config = SSHConfig(text: sample)
        let result = try config.duplicateHost(config.hosts[1].id, as: "jump2")
        let copy = config.hosts.first { $0.id == result.id }!
        let copiedKeywords = config.lines[copy.lineRange].compactMap(\.keyword)

        #expect(result.skipped == ["ProxyCommand", "LocalCommand", "PermitLocalCommand"])
        #expect(copiedKeywords == ["host", "hostname", "port"])
        #expect(copy.port == "2200")
        // The original keeps everything.
        #expect(config.text.components(separatedBy: "ProxyCommand").count == 2)
    }

    @Test func refusesExistingName() {
        var config = SSHConfig(text: sample)
        #expect(throws: EditError.self) { try config.duplicateHost(config.hosts[0].id, as: "jump") }
        #expect(config.text == sample)
    }

    @Test func savedCopyPassesTheSSHCheck() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SSHEditDuplicateTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "fake_config")
        let text = "Host web\n    HostName 192.0.2.10\n\nHost *\n    ServerAliveInterval 60\n"
        try Data(text.utf8).write(to: file)

        let original = SSHConfig(text: text)
        var edited = original
        _ = try edited.duplicateHost(original.hosts[0].id, as: "web2")
        try edited.addHost(named: "db", hostName: "192.0.2.30")
        try edited.deleteHost(edited.hosts.first { $0.title == "web" }!.id)
        try ConfigFileStore(url: file).save(edited, replacing: original)

        let saved = try ConfigFileStore(url: file).load()
        #expect(saved?.hosts.map(\.title) == ["web2", "db", "*"])
    }
}
