import Foundation
import Testing
@testable import SSHEdit

// All data here is made up (example.com, 192.0.2.x); tests never touch the real config.

private let sample = """
# Fake config for tests only
Include ~/.ssh/extra/*

Host web web-alias
    HostName 192.0.2.10
    User deploy
    Port 2222
    IdentityFile ~/.ssh/id_web
    IdentityFile "~/.ssh/my key"
    User ignored-second-value

Host=db
\tHostName = db.example.com   # trailing comment
  ForwardAgent no

Match host *.example.com
    User matched

Host *
    ServerAliveInterval 60

"""

struct SSHConfigTests {
    @Test func unchangedFileComesBackIdentical() {
        #expect(SSHConfig(text: sample).text == sample)
    }

    @Test func findsHostsInOrder() {
        #expect(SSHConfig(text: sample).hosts.map(\.title) == ["web web-alias", "db", "*"])
    }

    @Test func firstValueWinsLikeSSH() {
        let web = SSHConfig(text: sample).hosts[0]
        #expect(web.hostName == "192.0.2.10")
        #expect(web.user == "deploy")
        #expect(web.port == "2222")
    }

    @Test func collectsAllIdentityFilesIncludingQuoted() {
        #expect(SSHConfig(text: sample).hosts[0].identityFiles == ["~/.ssh/id_web", "~/.ssh/my key"])
    }

    @Test func readsEqualsSyntaxAndDropsTrailingComment() {
        let db = SSHConfig(text: sample).hosts[1]
        #expect(db.hostName == "db.example.com")
        #expect(db.user == nil, "a User in the following Match block must not leak into db")
    }

    @Test func matchBlockEndsHostBlock() {
        let config = SSHConfig(text: sample)
        let matchLine = config.lines.firstIndex { $0.keyword == "match" }
        #expect(config.hosts[1].lineRange.upperBound == matchLine)
    }

    @Test func wildcardHostIsAPattern() {
        let hosts = SSHConfig(text: sample).hosts
        #expect(hosts[2].isPattern)
        #expect(!hosts[0].isPattern)
    }

    @Test func countsIncludes() {
        #expect(SSHConfig(text: sample).includeCount == 1)
    }

    @Test func keepsWindowsLineEndingsAndMissingFinalNewline() {
        let text = "Host a\r\n  HostName a.example.com\r\nHost b\r\n  Port 22"
        let config = SSHConfig(text: text)
        #expect(config.text == text)
        #expect(config.hosts.map(\.hostName) == ["a.example.com", nil])
    }

    @Test(arguments: ["", "\n\n# only comments\n"])
    func noHostsInEmptyOrCommentOnlyFile(text: String) {
        let config = SSHConfig(text: text)
        #expect(config.hosts.isEmpty)
        #expect(config.text == text)
    }

    @Test func keywordsAreCaseInsensitive() {
        #expect(SSHConfig(text: "HOST Mixed\n  hOsTnAmE 192.0.2.5\n").hosts.first?.hostName == "192.0.2.5")
    }
}

struct ConfigFileStoreTests {
    /// A fresh folder per test, removed afterwards, so tests can't leave files behind.
    private func withTempFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SSHEditTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    @Test func appNeverOpensRealConfigDuringTests() {
        #expect(!ConfigFileStore.standard.url.path().hasSuffix("/.ssh/config"))
    }

    @Test func loadsFakeFile() throws {
        try withTempFolder { folder in
            let file = folder.appending(path: "fake_config")
            try Data(sample.utf8).write(to: file)
            let config = try ConfigFileStore(url: file).load()
            #expect(config?.hosts.count == 3)
        }
    }

    @Test func missingFileIsNotAnError() throws {
        try withTempFolder { folder in
            let config = try ConfigFileStore(url: folder.appending(path: "missing")).load()
            #expect(config == nil)
        }
    }

    @Test func refusesInvalidText() throws {
        try withTempFolder { folder in
            let file = folder.appending(path: "binary")
            try Data([0x48, 0x6F, 0xFF, 0xFE]).write(to: file)
            #expect(throws: ConfigFileStore.LoadError.self) { try ConfigFileStore(url: file).load() }
        }
    }

    @Test func refusesFileThatWouldChangeOnSave() throws {
        try withTempFolder { folder in
            // A byte order mark would be dropped when writing back, so the store must refuse it.
            let file = folder.appending(path: "bom")
            try (Data([0xEF, 0xBB, 0xBF]) + Data("Host x\n".utf8)).write(to: file)
            #expect(throws: ConfigFileStore.LoadError.self) { try ConfigFileStore(url: file).load() }
        }
    }
}
