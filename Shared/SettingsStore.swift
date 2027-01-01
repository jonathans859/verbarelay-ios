import Foundation
import Security
import VerbaRelayKit

/// Everything the app remembers. Kept as one item in the Keychain, because the share
/// extension needs it too, and the Keychain is shared between them without an App Group
/// (see the entitlements).
struct AppSettings: Codable, Equatable {
    var serverURL = ""
    var token = ""
    /// Language code such as "de"; empty detects the language.
    var language = ""
    /// Transcribe on the phone when the server can't be used.
    var deviceFallback = true
    /// Fix punctuation with Apple Intelligence before showing the text.
    var polish = true
    /// Keep transcripts and recordings in the history.
    var keepHistory = true
    /// Playback speed of recordings.
    var playbackRate = 1.0
    /// The server computer that should transcribe (its id); empty lets the server choose.
    var peerID = ""
    /// That computer's name, to show it while it is offline.
    var peerName = ""
    /// Use another computer when the chosen one is busy or offline.
    var peerFallback = true
    /// How many recordings of a batch are uploaded and transcribed at the same time.
    var parallelTranscriptions = 1

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        serverURL = try container.decodeIfPresent(String.self, forKey: .serverURL) ?? ""
        token = try container.decodeIfPresent(String.self, forKey: .token) ?? ""
        language = try container.decodeIfPresent(String.self, forKey: .language) ?? ""
        deviceFallback = try container.decodeIfPresent(Bool.self, forKey: .deviceFallback) ?? true
        polish = try container.decodeIfPresent(Bool.self, forKey: .polish) ?? true
        keepHistory = try container.decodeIfPresent(Bool.self, forKey: .keepHistory) ?? true
        playbackRate = try container.decodeIfPresent(Double.self, forKey: .playbackRate) ?? 1.0
        peerID = try container.decodeIfPresent(String.self, forKey: .peerID) ?? ""
        peerName = try container.decodeIfPresent(String.self, forKey: .peerName) ?? ""
        peerFallback = try container.decodeIfPresent(Bool.self, forKey: .peerFallback) ?? true
        parallelTranscriptions = ParallelLimit.clamped(
            try container.decodeIfPresent(Int.self, forKey: .parallelTranscriptions) ?? 1)
    }

    var config: ServerConfig? {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, case .success(let url) = ServerConfig.normalizedURL(serverURL) else {
            return nil
        }
        return ServerConfig(baseURL: url, token: token)
    }

    /// Whether a recording can be transcribed at all: on the server or on the phone.
    var canTranscribe: Bool { config != nil || deviceFallback }

    var options: TranscriptionOptions {
        let code = language.trimmingCharacters(in: .whitespacesAndNewlines)
        return TranscriptionOptions(
            language: code.isEmpty ? nil : code, peer: peerID.isEmpty ? nil : peerID, peerFallback: peerFallback)
    }
}

enum SettingsStore {
    static let service = "com.jonathan859.verbarelay"
    static let account = "settings"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func load() -> AppSettings {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return AppSettings() }
        return settings
    }

    /// Writes go to the first access group in the entitlements, the shared one, so the
    /// extension can read them. No access group is named here on purpose.
    @discardableResult
    static func save(_ settings: AppSettings) -> Bool {
        guard let data = try? JSONEncoder().encode(settings) else { return false }
        SecItemDelete(baseQuery as CFDictionary)
        var item = baseQuery
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
