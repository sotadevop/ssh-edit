import Foundation

/// A setting that weakens security, with a plain-language reason. Warnings only
/// explain; the app never changes these settings on its own.
nonisolated struct ConfigWarning: Hashable, Sendable {
    /// The keyword as written in the file, e.g. "ForwardAgent".
    let setting: String
    let reason: String
}

extension SSHConfig {
    nonisolated func warnings(for host: HostEntry) -> [ConfigWarning] {
        lines[host.lineRange].compactMap { line in
            guard let keyword = line.keyword,
                  let reason = SSHConfig.risk(of: keyword, arguments: line.arguments) else { return nil }
            return ConfigWarning(setting: line.writtenKeyword, reason: reason)
        }
    }

    private nonisolated static func risk(of keyword: String, arguments: [String]) -> String? {
        let value = arguments.first?.lowercased() ?? ""
        switch keyword {
        case "forwardagent" where value != "no":
            return "The server can use your SSH keys while you're connected. Only use this with servers you fully trust."
        case "proxycommand", "localcommand", "knownhostscommand":
            return "Runs a program on your Mac when you connect. Make sure you know what it does."
        case "permitlocalcommand" where value == "yes":
            return "Allows LocalCommand to run programs on your Mac."
        case "stricthostkeychecking" where value == "no" || value == "off":
            return "Doesn't check that the server is really the one you expect, so an impostor could go unnoticed."
        case "userknownhostsfile" where arguments.contains("/dev/null"):
            return "Forgets every server's identity, so an impostor could go unnoticed."
        case "forwardx11trusted" where value == "yes":
            return "Gives the server broad access to your screen and keyboard."
        case "gssapidelegatecredentials" where value == "yes":
            return "Hands your login credentials on to the server."
        case "hostkeyalgorithms", "pubkeyacceptedalgorithms", "pubkeyacceptedkeytypes",
             "casignaturealgorithms", "ciphers", "kexalgorithms", "macs":
            return allowsOutdatedAlgorithms(value)
                ? "Allows outdated encryption that is no longer considered safe."
                : nil
        default:
            return nil
        }
    }

    /// A leading "-" removes algorithms, which only makes things stricter.
    private nonisolated static func allowsOutdatedAlgorithms(_ value: String) -> Bool {
        guard !value.hasPrefix("-") else { return false }
        let outdated = ["ssh-rsa", "ssh-dss", "ssh-rsa-cert-v01@openssh.com", "ssh-dss-cert-v01@openssh.com"]
        let weakParts = ["3des", "arcfour", "blowfish", "cast128", "group1-sha1", "hmac-md5", "hmac-sha1-96"]
        let names = value.trimmingCharacters(in: CharacterSet(charactersIn: "+^")).split(separator: ",").map(String.init)
        return names.contains { name in
            outdated.contains(name) || weakParts.contains { name.contains($0) }
        }
    }
}

extension ConfigLine {
    /// The keyword with the spelling used in the file, e.g. "ProxyCommand".
    nonisolated var writtenKeyword: String {
        String(valuePrefix.drop { $0 == " " || $0 == "\t" }.prefix { $0 != " " && $0 != "\t" && $0 != "=" })
    }
}
