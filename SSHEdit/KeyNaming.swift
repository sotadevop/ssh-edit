import SwiftUI

/// Suggests names and comments for new keys from the user's own patterns,
/// like "{host}_{device}" -> "web_laptop" and "{account}@{device}" -> "sam@laptop".
enum KeyNaming {
    static let patternKey = "keyNamePattern"
    static let commentKey = "keyCommentPattern"
    static let deviceKey = "keyDeviceName"
    static let defaultPattern = "{host}_{device}"
    /// The same shape ssh-keygen uses when it isn't given a comment.
    static let defaultCommentPattern = "{account}@{device}"

    static let namePresets: [(pattern: String, title: String)] = [
        ("{host}_{device}", "Host and Mac"),
        ("{host}_{user}_{device}", "Host, Login Name and Mac"),
        ("{host}_{device}_{year}", "Host, Mac and Year"),
    ]
    static let commentPresets: [(pattern: String, title: String)] = [
        ("{account}@{device}", "Mac Account and Mac"),
        ("{device}", "Mac Only"),
        ("{host}_{device}", "Host and Mac"),
    ]

    /// The Mac's name without the owner part: "Sam's MacBook Pro" becomes "macbook-pro".
    static var defaultDevice: String {
        let words = (Host.current().localizedName ?? "mac")
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .filter { !$0.hasSuffix("'s") && !$0.hasSuffix("’s") }
        return sanitized(words.joined(separator: "-")).nonEmpty ?? "mac"
    }

    static func name(pattern: String, host: String, user: String, device: String, year: Int,
                     account: String = NSUserName()) -> String {
        sanitized(fill(pattern, host: host, user: user, device: device, year: year, account: account))
    }

    /// Comments may hold spaces and "@"; only separators left over from empty placeholders go.
    static func comment(pattern: String, host: String, user: String, device: String, year: Int,
                        account: String = NSUserName()) -> String {
        var text = fill(pattern, host: host, user: user, device: device, year: year, account: account)
            .replacingOccurrences(of: "\n", with: " ")
        for pair in ["__", "--", "@@"] {
            while text.contains(pair) { text = text.replacingOccurrences(of: pair, with: String(pair.first!)) }
        }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: " ._-@"))
    }

    /// Suggestions from the patterns in Settings, for a key made for `host`.
    static func suggestedName(host: String, user: String) -> String {
        name(pattern: stored(patternKey) ?? defaultPattern, host: host, user: user, device: device, year: currentYear)
    }

    static func suggestedComment(host: String, user: String) -> String {
        comment(pattern: stored(commentKey) ?? defaultCommentPattern, host: host, user: user,
                device: device, year: currentYear)
    }

    private static var device: String { stored(deviceKey) ?? defaultDevice }

    private static func stored(_ key: String) -> String? {
        UserDefaults.standard.string(forKey: key)?.nonEmpty
    }

    private static func fill(_ pattern: String, host: String, user: String, device: String, year: Int,
                             account: String) -> String {
        pattern
            .replacingOccurrences(of: "{host}", with: host)
            .replacingOccurrences(of: "{user}", with: user)
            .replacingOccurrences(of: "{account}", with: account)
            .replacingOccurrences(of: "{device}", with: device)
            .replacingOccurrences(of: "{year}", with: String(year))
    }

    /// Keeps only characters that are safe in a file name and in the config,
    /// and drops separators left over from empty placeholders.
    static func sanitized(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let mapped = String(String.UnicodeScalarView(text.unicodeScalars.map {
            $0.isASCII && allowed.contains($0) ? $0 : "-"
        }))
        var result = mapped
        for pair in ["--", "__"] {
            while result.contains(pair) { result = result.replacingOccurrences(of: pair, with: String(pair.first!)) }
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
    }

    static var currentYear: Int { Calendar.current.component(.year, from: .now) }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// The app's Settings window (⌘,).
struct SettingsView: View {
    @AppStorage(KeyNaming.patternKey) private var pattern = KeyNaming.defaultPattern
    @AppStorage(KeyNaming.commentKey) private var commentPattern = KeyNaming.defaultCommentPattern
    @AppStorage(KeyNaming.deviceKey) private var device = KeyNaming.defaultDevice

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $device, prompt: Text(KeyNaming.defaultDevice))
                    .autocorrectionDisabled()
            } header: {
                Text("This Mac")
            } footer: {
                Text("A short name for this computer. It goes into new key names and comments, so later you can tell which Mac a key belongs to.")
                    .foregroundStyle(.secondary)
            }

            PatternSection(
                title: "New Key Names", label: "Suggested Name", pattern: $pattern,
                presets: KeyNaming.namePresets,
                example: { KeyNaming.name(pattern: $0, host: "web", user: "admin", device: device, year: KeyNaming.currentYear) },
                explanation: "When you create a key, SSHEdit fills in a file name like this. You can still type another name each time."
            )

            PatternSection(
                title: "New Key Comments", label: "Suggested Comment", pattern: $commentPattern,
                presets: KeyNaming.commentPresets,
                example: { KeyNaming.comment(pattern: $0, host: "web", user: "admin", device: device, year: KeyNaming.currentYear) },
                explanation: "The comment is a label stored inside the public key. GitHub, Forgejo and servers show it next to the key, so it helps you tell keys apart. It isn't secret: anyone you give the public key to can read it."
            )
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A choice of ready-made patterns, with "Custom" for writing your own.
private struct PatternSection: View {
    let title: String
    let label: String
    @Binding var pattern: String
    let presets: [(pattern: String, title: String)]
    let example: (String) -> String
    let explanation: String
    @State private var customChosen = false

    private static let customTag = "\u{0}custom"

    private var isCustom: Bool { customChosen || !presets.contains { $0.pattern == pattern } }

    var body: some View {
        Section {
            Picker(label, selection: choice) {
                ForEach(presets, id: \.pattern) { preset in
                    Text("\(preset.title)  (\(example(preset.pattern)))").tag(preset.pattern)
                }
                Divider()
                Text("Custom").tag(Self.customTag)
            }
            if isCustom {
                TextField("Pattern", text: $pattern, prompt: Text(presets[0].pattern))
                    .autocorrectionDisabled()
                LabeledContent("Example") {
                    Text(example(pattern).nonEmpty ?? "–")
                        .font(.system(.body, design: .monospaced))
                }
            }
        } header: {
            Text(title)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(explanation)
                if isCustom {
                    Text("Use any text plus these placeholders: {host} host name, {user} login name on the server, {account} your Mac account name, {device} this Mac, {year} this year.")
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private var choice: Binding<String> {
        Binding {
            isCustom ? Self.customTag : pattern
        } set: { new in
            customChosen = new == Self.customTag
            if !customChosen { pattern = new }
        }
    }
}
