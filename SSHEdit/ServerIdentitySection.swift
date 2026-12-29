import SwiftUI

/// The host page's way to look up and forget what ssh remembers about a server.
struct ServerIdentityActions {
    let lookUp: () async throws -> ServerIdentity
    let forget: (ServerIdentity) async throws -> Void
}

/// Shows whether ssh has saved this server's identity, and fixes the
/// "REMOTE HOST IDENTIFICATION HAS CHANGED" warning by forgetting the old one.
struct ServerIdentitySection: View {
    let actions: ServerIdentityActions
    @State private var state: LookUp = .loading
    @State private var asksToForget = false
    @State private var justForgot = false
    @State private var error: String?

    private enum LookUp {
        case loading
        case found(ServerIdentity)
        case failed(String)
    }

    var body: some View {
        Section {
            switch state {
            case .loading:
                LabeledContent("Saved Identity") { ProgressView().controlSize(.small) }
            case .failed(let message):
                LabeledContent("Saved Identity") { Text(message).foregroundStyle(.secondary) }
            case .found(let identity):
                LabeledContent("Saved Identity", value: identity.isSaved ? "Saved as \(identity.name)" : "Not saved")
                if identity.isSaved {
                    Button("Forget Server Identity…", role: .destructive) { asksToForget = true }
                        .confirmationDialog("Forget the saved identity of \(identity.name)?",
                                            isPresented: $asksToForget, titleVisibility: .visible) {
                            Button("Forget", role: .destructive) { forget(identity) }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Only do this if you know why the identity changed, for example because the server was reinstalled or replaced. If you don't know why, don't connect: someone could be listening in. SSHEdit backs up known_hosts first.")
                        }
                }
            }
        } header: {
            Text("Server Identity")
        } footer: {
            Text(footer)
                .foregroundStyle(.secondary)
        }
        .task { await lookUp() }
        .alert("Couldn't Forget the Server Identity",
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private var footer: String {
        if justForgot {
            return "Forgotten. The next time you connect, ssh shows the server's new fingerprint and asks you to confirm it."
        }
        if case .found(let identity) = state, !identity.isSaved {
            return "ssh asks you to confirm the server the first time you connect, then remembers it in known_hosts."
        }
        return "ssh remembers each server in known_hosts and warns you if it ever answers with a different identity."
    }

    private func lookUp() async {
        do {
            state = .found(try await actions.lookUp())
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func forget(_ identity: ServerIdentity) {
        Task {
            do {
                try await actions.forget(identity)
                justForgot = true
            } catch {
                self.error = error.localizedDescription
            }
            await lookUp()
        }
    }
}
