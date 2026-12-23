import Foundation

enum LiveModel: String, Codable, CaseIterable {
    case openAI = "gpt-live-1.2"
    case duplex = "gemini-live-duplex-1"
    case gemini = "gemini-live-1"

    var name: String {
        switch self {
        case .openAI: return "GPT-Live 1.2"
        case .duplex: return "Gemini Live Duplex 1"
        case .gemini: return "Gemini Live 1"
        }
    }

    var detail: String {
        switch self {
        case .openAI: return "Full duplex with GPT-6.3 Astra for detailed visual questions."
        case .duplex: return "Full duplex. Talk over the assistant while it watches the scene. Beta."
        case .gemini: return "Turn-based voice and vision. Try this for short exchanges."
        }
    }

    var channel: String { self == .openAI ? "oai-events" : "events" }
    var closeEvent: [String: String] {
        self == .openAI ? ["type": "session.close"] : ["event_type": "interaction.complete"]
    }
}

enum LivePhase { case idle, connecting, active, ending }

/// The offer has one send-only video section. An answer can keep its port
/// while declining to receive video. Directions are from the peer's viewpoint.
enum LiveSDP {
    static func acceptsVideo(_ answer: String) -> Bool {
        var media = ""
        var accepts = true // SDP defaults to sendrecv unless overridden.
        for line in answer.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("m=") {
                if media == "m=video" { break }
                let fields = line.split(separator: " ")
                media = String(fields[0])
                if media == "m=video" {
                    guard fields.count >= 4, let port = UInt16(fields[1]), port != 0 else { return false }
                }
            } else if media.isEmpty || media == "m=video" {
                switch line {
                case "a=inactive", "a=sendonly": accepts = false
                case "a=recvonly", "a=sendrecv": accepts = true
                default: break
                }
            }
        }
        return media == "m=video" && accepts
    }
}

struct LiveIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// An origin, never an arbitrary URL with credentials, query, fragment or path.
// In debug builds only, permit a named Mac or private IPv4 on a trusted LAN.
struct BrokerOrigin {
    let url: URL

    init(_ text: String?) throws {
        guard let text,
              var parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host?.lowercased(), !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.path),
              (1...65535).contains(parts.port ?? 443) else {
            throw LiveIssue("Enter the broker origin, for example https://voice.example.com.")
        }
        var allowed = parts.scheme?.lowercased() == "https"
        #if DEBUG
        if parts.scheme?.lowercased() == "http" {
            let octets = host.components(separatedBy: ".")
            let ip = octets.compactMap { UInt8($0) }
            let local = octets.count == 4 && ip.count == 4 && ip.map { String($0) } == octets
                && (ip[0] == 10 || ip[0] == 127 || (ip[0] == 192 && ip[1] == 168)
                    || (ip[0] == 172 && (16...31).contains(ip[1])))
            allowed = host.hasSuffix(".local") || host == "localhost" || local
        }
        #endif
        parts.host = host
        parts.path = ""
        guard allowed, let url = parts.url else { throw LiveIssue("Use an HTTPS broker address.") }
        self.url = url
    }
}

enum LiveEvent {
    case ready
    case caption(TranscriptMessage)
    case displayCue(String?)
    case ended
    case failure(String)
}

/// Providers can emit simultaneous partials for two speakers. Maintain one
/// short row per active stream rather than assuming strict user/model turns.
struct LiveEvents {
    let model: LiveModel
    private var streams: [String: Bool] = [:]
    private var rows: [String: TranscriptMessage] = [:]
    private var lastEnd: [String: Double] = [:]
    // An absent candidate stays disqualified until the next utterance.
    // Wrapping a long caption into a new UI row never starts a fresh cue.
    private var candidates: [String: String] = [:]
    var openAICue: String? { candidates["session.output_transcript.delta"].flatMap(Self.cue) }

    init(_ model: LiveModel) { self.model = model }

    mutating func receive(_ data: Data) -> LiveEvent? {
        guard data.count <= 65_536,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json[model == .openAI ? "type" : "event_type"] as? String else { return nil }
        if type == "error" || type == "session.error" {
            return .failure("The provider stopped the call. Check model access and quota.")
        }
        if model == .openAI {
            switch type {
            case "session.started": return .ready
            case "session.closed": return .ended
            case "session.input_transcript.delta", "session.output_transcript.delta":
                guard let text = json["delta"] as? String else { return nil }
                return append(text, key: type, user: type == "session.input_transcript.delta",
                              start: json["start_ms"] as? Double, end: json["end_ms"] as? Double)
            default: return nil
            }
        }
        switch type {
        case "interaction.connected": return .ready
        case "interaction.completed", "interaction.cancelled": return .ended
        case "interaction.requires_reconnection":
            return .failure("Gemini needs a new connection. Start a new call to continue.")
        case "interaction.status_update":
            if let status = json["status"] as? String, ["failed", "cancelled", "completed"].contains(status) {
                return status == "failed" ? .failure("Gemini ended the session.") : .ended
            }
        default: break
        }
        guard let id = json["transcript_id"] as? String, !id.isEmpty, id.count <= 256 else { return nil }
        switch type {
        case "output.transcript.start":
            guard streams.count < 16, streams[id] == nil,
                  let speaker = json["source"] as? String, ["user", "model"].contains(speaker) else { return nil }
            streams[id] = speaker == "user"
            if speaker == "model" { candidates[id] = "" }
            rows[id] = nil
        case "output.transcript.delta":
            guard json["transcription_type"] as? String != "interim",
                  let user = streams[id], let text = json["text"] as? String else { return nil }
            return append(text, key: id, user: user)
        case "output.transcript.stop":
            let user = streams.removeValue(forKey: id)
            rows[id] = nil
            let candidate = candidates.removeValue(forKey: id)
            if user == false { return .displayCue(candidate.flatMap(Self.cue)) }
        default: break
        }
        return nil
    }

    private mutating func append(_ text: String, key: String, user: Bool,
                                 start: Double? = nil, end: Double? = nil) -> LiveEvent? {
        guard !text.isEmpty else { return nil }
        var row = rows[key]
        if let start, let previous = lastEnd[key], start - previous >= 900 { row = nil }
        if let end { lastEnd[key] = end }
        if model == .openAI && !user && row == nil { candidates[key] = "" }
        if let prefix = candidates[key] {
            let full = prefix + text
            candidates[key] = full.count <= 88 && full.split(whereSeparator: \.isWhitespace).count <= 12 ? full : nil
        }
        if let existing = row, existing.text.count >= 160,
           text.first?.isWhitespace == true || existing.text.last?.isWhitespace == true {
            row = nil
        }
        var updated = row ?? TranscriptMessage(role: user ? .user : .assistant, text: "", assistantName: model.name)
        updated.text = String((updated.text + text).suffix(512))
        rows[key] = updated
        return .caption(updated)
    }

    static func cue(_ text: String) -> String? {
        let clean = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        // Don't truncate negations or numbers into different advice. Long
        // replies belong on the phone, not on a moving athlete's display.
        guard !clean.isEmpty, clean.count <= 88, clean.split(separator: " ").count <= 12 else { return nil }
        return clean
    }
}
