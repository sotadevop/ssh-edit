import Foundation
import Testing
@testable import SSHEdit

// Made-up data in a throwaway folder; the real config is never opened.

struct IncludeMatchTests {
    @Test func readsMatchBlocks() {
        let config = SSHConfig(text: """
        Host web
            HostName web.example.com

        Match host db user admin
            ForwardAgent no
            Port=2200

        Host *
            Compression yes

        """)
        let blocks = config.matchBlocks
        #expect(blocks.count == 1)
        #expect(blocks[0].conditions == "host db user admin")
        #expect(blocks[0].settings.map(\.keyword) == ["ForwardAgent", "Port"])
        #expect(blocks[0].settings.map(\.value) == ["no", "2200"])
        #expect(config.hosts.map(\.title) == ["web", "*"], "a Match block is not a host")
    }

    @Test func findsIncludedFilesButNeverKeys() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SSHEditIncludeTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let parts = folder.appending(path: "config.d")
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)

        let config = folder.appending(path: "config")
        try Data("Include config.d/*\nInclude config\n\nHost web\n    HostName 192.0.2.10\n".utf8).write(to: config)
        try Data("Host db\n    HostName 192.0.2.20\nInclude nested\n".utf8).write(to: parts.appending(path: "work"))
        try Data("Host backup\n    HostName 192.0.2.30\n".utf8).write(to: folder.appending(path: "nested"))
        // Look like keys: must be skipped, never read.
        try Data("not a config".utf8).write(to: parts.appending(path: "laptop"))
        try Data("ssh-ed25519 AAAA laptop".utf8).write(to: parts.appending(path: "laptop.pub"))
        try Data("not a config".utf8).write(to: parts.appending(path: "id_example"))

        let store = ConfigFileStore(url: config)
        let files = store.includedFiles(of: try #require(try store.load()))

        #expect(files.map(\.url.lastPathComponent) == ["work", "nested"],
                "includes inside includes are followed, the config itself and key files are not")
        #expect(files.flatMap { $0.config.hosts.map(\.title) } == ["db", "backup"])
    }
}

struct AllHostsTests {
    @Test func createsHostStarAtTheEndOnlyOnce() throws {
        var config = SSHConfig(text: "Host web\n    HostName web.example.com\n")
        let id = config.allHostsBlock()
        try config.set(.serverAliveInterval, to: "60", inHost: id)
        #expect(config.text == "Host web\n    HostName web.example.com\n\nHost *\n    ServerAliveInterval 60\n")
        #expect(config.allHostsBlock() == id, "an existing Host * is reused")
    }
}
