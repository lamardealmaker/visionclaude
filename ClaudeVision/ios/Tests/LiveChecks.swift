import Foundation

// Built with swiftc on macOS or Linux. No provider keys, SDK or devices needed.
@main
struct LiveChecks {
    static func main() throws {
        let oldProfile = """
        {"gatewayHost":"old.local","gatewayPort":18790,"videoFrameInterval":1.0,
         "videoJPEGQuality":0.75,"speechPauseThreshold":1.25,"elevenLabsAPIKey":"",
         "elevenLabsVoiceId":"voice","channelToken":"channel-example"}
        """
        var config = try JSONDecoder().decode(ClaudeConfig.self, from: Data(oldProfile.utf8))
        precondition(config.liveModel == nil && config.gatewayHost == "old.local")
        precondition(config.wsURL.absoluteString == "ws://old.local:18790/ws")
        config.liveModel = .duplex
        let restored = try JSONDecoder().decode(ClaudeConfig.self, from: JSONEncoder().encode(config))
        precondition(restored.liveModel == .duplex)

        let origin = try BrokerOrigin(" https://VOICE.example.org:8443/ ")
        precondition(origin.url.absoluteString == "https://voice.example.org:8443")
        for url in ["http://voice.example.org", "https://u:p@example.org", "https://example.org?token=abc",
                    "https://host/path", "ws://example.org", "https://example.org:100000",
                    "http://172.33.0.1", "http://192.168.1.1.example.org", "http://010.0.0.1"] {
            precondition((try? BrokerOrigin(url)) == nil, "Should not accept \(url)")
        }
        #if DEBUG
        precondition((try? BrokerOrigin("http://mac.local:18791")) != nil)
        precondition((try? BrokerOrigin("http://192.168.0.11:18791")) != nil)
        #else
        precondition((try? BrokerOrigin("http://mac.local:18791")) == nil)
        #endif

        var oa = LiveEvents(.openAI)
        func gpt(_ type: String, _ delta: String = "", _ time: Int = 0) -> LiveEvent? {
            let payload: [String: Any] = ["type": "session." + type, "delta": delta, "start_ms": time, "end_ms": time + 200]
            return oa.receive(try! JSONSerialization.data(withJSONObject: payload))
        }
        guard case .ready = gpt("started"),
              case .caption(let one) = gpt("output_transcript.delta", "Hold", 100),
              case .caption(let question) = gpt("input_transcript.delta", "How?", 200),
              case .caption(let two) = gpt("output_transcript.delta", " steady.", 310),
              case .caption(let next) = gpt("output_transcript.delta", "Again.", 1900),
              case .ended = gpt("closed") else { fatalError("Missing GPT-Live event") }
        precondition(question.role == .user && one.role == .assistant && question.id != one.id)
        precondition(two.text == "Hold steady." && one.id == two.id && two.id != next.id)
        precondition(next.assistantName == "GPT-Live 1.2")
        precondition(oa.receive(Data("not JSON".utf8)) == nil)
        precondition(oa.receive(Data(repeating: 0, count: 65_537)) == nil)
        precondition(LiveModel.openAI.closeEvent["type"] == "session.close")

        for model in [LiveModel.duplex, .gemini] {
            var events = LiveEvents(model)
            func google(_ type: String, _ id: String = "", _ part: String = "", _ interim: Bool = false) -> LiveEvent? {
                let payload = ["event_type": type, "transcript_id": id, "source": id == "b" ? "user" : "model",
                               "transcription_type": interim ? "interim" : "final", "text": part]
                return events.receive(try! JSONEncoder().encode(payload))
            }
            precondition(google("output.transcript.start", "a") == nil)
            precondition(google("output.transcript.start", "b") == nil)
            precondition(google("output.transcript.delta", "b", "bad", true) == nil)
            guard case .ready = google("interaction.connected"),
                  case .caption(let first) = google("output.transcript.delta", "a", "Eyes"),
                  case .caption(let reply) = google("output.transcript.delta", "b", "OK"),
                  case .caption(let last) = google("output.transcript.delta", "a", " up."),
                  case .failure = google("interaction.requires_reconnection"),
                  case .ended = google("interaction.completed") else { fatalError("Missing Gemini event") }
            precondition(first.id == last.id && last.text == "Eyes up." && last.assistantName == model.name)
            precondition(reply.role == .user && reply.text == "OK" && reply.id != first.id)
            precondition(google("output.transcript.stop", "a") == nil)
            precondition(google("output.transcript.delta", "a", "late") == nil)
            precondition(model.channel == "events" && model.closeEvent["event_type"] == "interaction.complete")
        }
        precondition(LiveEvents.cue("  Feet\n under hips.  ") == "Feet under hips.")
        precondition(LiveEvents.cue(" ") == nil)
        precondition(LiveEvents.cue(String(repeating: "word ", count: 13)) == nil)
        precondition(LiveEvents.cue(String(repeating: "a", count: 89)) == nil)
        print("Passed: migration, broker origins, overlapping captions, lifecycle events and cue limits")
    }
}
