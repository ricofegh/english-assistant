import Foundation
import Observation

@MainActor
@Observable
final class SettingsStore {
    private static let defaultsKey = "settings.v1"

    var settings: AppSettings {
        didSet { save() }
    }

    /// Bumped whenever a secret changes so views reading `hasGatewayKey` refresh.
    private(set) var secretsVersion = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = decoded
        } else {
            settings = AppSettings()
        }
    }

    private let defaults: UserDefaults

    private func save() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    // MARK: Secrets

    var hasGatewayKey: Bool {
        _ = secretsVersion
        return KeychainStore.read(.gatewayAPIKey) != nil
    }

    func secret(_ key: SecretKey) -> String? {
        _ = secretsVersion
        return KeychainStore.read(key)
    }

    func setSecret(_ value: String?, for key: SecretKey) throws {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            KeychainStore.delete(key)
        } else {
            try KeychainStore.write(trimmed, for: key)
        }
        secretsVersion += 1
    }

    /// "••••1a2b", for showing which key is saved without revealing it.
    func maskedSecret(_ key: SecretKey) -> String? {
        guard let value = secret(key) else { return nil }
        return "••••" + value.suffix(4)
    }
}
