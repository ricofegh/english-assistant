import SwiftUI

/// Asks for the Vercel AI Gateway key, checks it, and saves it to the Keychain.
struct APIKeySheet: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss
    var onSaved: () -> Void = {}

    @State private var key = ""
    @State private var checking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Paste your key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("The key is stored only in this iPhone's Keychain and sent only to ai-gateway.vercel.sh.")
                        Link("Open the Vercel dashboard to create a key (AI Gateway › API keys)", destination: URL(string: "https://vercel.com/dashboard")!)
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(Theme.alert) }
                }
            }
            .navigationTitle("Gateway API key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if checking {
                        ProgressView()
                    } else {
                        Button("Save key") { Task { await save() } }
                            .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }

    private func save() async {
        checking = true
        defer { checking = false }
        let candidate = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await GatewayClient(apiKey: { candidate }).credits()
            try settings.setSecret(candidate, for: .gatewayAPIKey)
            onSaved()
            dismiss()
        } catch GatewayError.invalidKey {
            error = "The Gateway rejected this key. Check that you copied all of it."
        } catch {
            self.error = "Couldn't check the key: \(error.localizedDescription)"
        }
    }
}
