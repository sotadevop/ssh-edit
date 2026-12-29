import Foundation

/// Which sidebar group a host goes in: an online service like GitHub, or one of the user's
/// own machines. Only the sidebar uses this; it never changes the config file.
nonisolated enum HostKind: String, Codable, Sendable {
    case service
    case device

    /// Hosting sites that people reach over ssh to push code, not to log in to a shell.
    /// A subdomain counts too, so "ssh.github.com" is GitHub.
    static let knownServices = [
        "github.com", "gitlab.com", "bitbucket.org", "codeberg.org", "gitea.com",
        "sr.ht", "dev.azure.com", "visualstudio.com", "huggingface.co",
    ]

    /// The group SSHEdit picks on its own. User "git" is how every code host is reached,
    /// self-hosted ones like Forgejo too, so it counts as a service whatever the address.
    static func guess(for host: HostEntry) -> HostKind {
        if host.user?.lowercased() == "git" { return .service }
        let address = (host.hostName ?? host.patterns.first ?? "").lowercased()
        let isKnown = knownServices.contains { address == $0 || address.hasSuffix("." + $0) }
        return isKnown ? .service : .device
    }
}

/// The groups the user picked by hand, by host name, saved in the app's settings.
/// A host without a choice follows `HostKind.guess(for:)`.
nonisolated struct HostKindChoices: RawRepresentable, Equatable {
    static let storageKey = "hostKinds"

    private(set) var chosen: [String: HostKind] = [:]

    init() {}

    init?(rawValue: String) {
        guard let decoded = try? JSONDecoder().decode([String: HostKind].self, from: Data(rawValue.utf8)) else {
            return nil
        }
        chosen = decoded
    }

    var rawValue: String {
        guard let data = try? JSONEncoder().encode(chosen) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    func kind(of host: HostEntry) -> HostKind {
        chosen[host.title] ?? HostKind.guess(for: host)
    }

    /// Picking the group SSHEdit would pick anyway clears the choice, so the host follows
    /// its settings again if they change later.
    mutating func move(_ host: HostEntry, to kind: HostKind) {
        chosen[host.title] = kind == HostKind.guess(for: host) ? nil : kind
    }

    /// Keeps a hand-picked group when the host gets a new name in SSHEdit.
    mutating func rename(_ oldTitle: String, to newTitle: String) {
        guard let kind = chosen.removeValue(forKey: oldTitle) else { return }
        chosen[newTitle] = kind
    }
}
