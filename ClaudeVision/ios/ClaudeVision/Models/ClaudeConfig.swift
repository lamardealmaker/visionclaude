import Foundation

struct ClaudeConfig: Codable {
    var gatewayHost: String = ""
    var gatewayPort: Int = 18790
    var videoFrameInterval: TimeInterval = 1.0
    var videoJPEGQuality: Double = 0.85
    var speechPauseThreshold: TimeInterval = 1.5
    var elevenLabsAPIKey: String = ""
    var elevenLabsVoiceId: String = "21m00Tcm4TlvDq8ikWAM" // Rachel (default)
    var channelToken: String = ""
    // Optional fields keep profiles saved by the Claude-only build readable.
    // nil means Claude Code. The separate broker credential lives in Keychain.
    var liveModel: LiveModel?
    var liveBroker: String?
    var displayCues: Bool?
    var useGlasses: Bool?

    // A saved setting may be incomplete, including during automatic retries.
    // The Host field accepts only a hostname or IPv4 address, not a URL or host:port.
    private func gatewayURL(scheme: String, path: String = "") -> URL? {
        guard (1...65535).contains(gatewayPort), (1...253).contains(gatewayHost.utf8.count),
              gatewayHost.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) }),
              !gatewayHost.hasPrefix("."), !gatewayHost.contains("..") else { return nil }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = gatewayHost
        comps.port = gatewayPort
        comps.path = path
        return comps.url
    }

    var baseURL: URL? { gatewayURL(scheme: "http") }
    var wsURL: URL? { gatewayURL(scheme: "ws", path: "/ws") }

    // MARK: - Persistence

    private static let storageKey = "ClaudeConfig"

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    static func load() -> ClaudeConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let config = try? JSONDecoder().decode(ClaudeConfig.self, from: data) else {
            return ClaudeConfig()
        }
        return config
    }
}
