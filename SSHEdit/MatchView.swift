import SwiftUI

/// A Match block, shown read-only: when it applies and what it sets.
struct MatchDetail: View {
    let block: MatchBlock

    var body: some View {
        Form {
            Section {
                Text(block.conditions)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            } header: {
                Text("Applies When")
            } footer: {
                Text("A Match rule works like a host entry, but its settings only apply when these conditions are true, for example for one host name, one user, or when a command succeeds.")
                    .foregroundStyle(.secondary)
            }
            Section {
                if block.settings.isEmpty {
                    Text("No settings.").foregroundStyle(.secondary)
                } else {
                    ForEach(Array(block.settings.enumerated()), id: \.offset) { _, setting in
                        LabeledContent(setting.keyword) {
                            Text(setting.value).textSelection(.enabled)
                        }
                    }
                }
            } header: {
                Text("Settings")
            } footer: {
                Text("SSHEdit shows Match rules but doesn't change them, because a condition can run a command. Edit them in a text editor.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Match")
    }
}

#Preview {
    MatchDetail(block: MatchBlock(id: 0, conditions: "host web user admin",
                                  settings: [.init(keyword: "ForwardAgent", value: "no")]))
}
