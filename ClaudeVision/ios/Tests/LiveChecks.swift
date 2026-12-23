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
        precondition(config.wsURL?.absoluteString == "ws://old.local:18790/ws")
        precondition(config.baseURL?.absoluteString == "http://old.local:18790")
        var edited = config
        for badHost in ["", "mac.local:18790", "http://mac.local", "mac.local/", "user@host", "some name"] {
            edited.gatewayHost = badHost
            precondition(edited.wsURL == nil && edited.baseURL == nil)
        }
        edited.gatewayHost = "192.168.1.9"
        precondition(edited.wsURL?.absoluteString == "ws://192.168.1.9:18790/ws")
        for badPort in [-1, 0, 65_536] {
            edited.gatewayPort = badPort
            precondition(edited.wsURL == nil && edited.baseURL == nil)
        }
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

        let peer = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=sendrecv\r\n"
        let video = "m=video 9 UDP/TLS/RTP/SAVPF 99\r\n"
        let data = "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=sendrecv\r\n"
        precondition(LiveSDP.acceptsVideo(peer + video + "a=recvonly\r\n" + data))
        precondition(LiveSDP.acceptsVideo("v=0\na=inactive\n" + video + "a=recvonly\n"))
        for answer in [peer + data, peer + "m=video 0 UDP/TLS/RTP/SAVPF 99\r\n",
                       peer + video + "a=inactive\r\n" + data,
                       peer + video + "a=sendonly\n", "v=0\na=inactive\n" + video] {
            precondition(!LiveSDP.acceptsVideo(answer))
        }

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
        _ = gpt("output_transcript.delta", String(repeating: "long ", count: 42) + "never", 3500)
        _ = gpt("output_transcript.delta", " jump.", 3750)
        precondition(oa.openAICue == nil, "A wrapped transcript tail must not become a cue")
        _ = gpt("output_transcript.delta", "Stay here.", 5050)
        precondition(oa.openAICue == "Stay here.")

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
            guard case .displayCue("Eyes up.") = google("output.transcript.stop", "a") else {
                fatalError("Only completed assistant utterances should reach Display")
            }
            precondition(google("output.transcript.stop", "b") == nil)
            precondition(google("output.transcript.delta", "a", "late") == nil)
            _ = google("output.transcript.start", "c")
            _ = google("output.transcript.delta", "c", String(repeating: "not ", count: 50))
            _ = google("output.transcript.delta", "c", " that.")
            guard case .displayCue(nil) = google("output.transcript.stop", "c") else {
                fatalError("The end of a long Gemini answer was shown out of context")
            }
            precondition(model.channel == "events" && model.closeEvent["event_type"] == "interaction.complete")
        }
        precondition(LiveEvents.cue("  Feet\n under hips.  ") == "Feet under hips.")
        precondition(LiveEvents.cue(" ") == nil)
        precondition(LiveEvents.cue(String(repeating: "word ", count: 13)) == nil)
        precondition(LiveEvents.cue(String(repeating: "a", count: 89)) == nil)
        print("Passed: migration, safe URLs, video negotiation, overlapping captions, lifecycle and whole-utterance cues")
    }
}
