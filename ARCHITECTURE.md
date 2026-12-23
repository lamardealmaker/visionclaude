# VisionClaude architecture

The iPhone makes an explicit choice between conversation and tools. A changing scene should not wait for an Apple Speech pause detector, JPEG upload, Claude Code turn and separate speech synthesizer. Those steps still make sense when a person wants to send one image to a computer that can act on it.

## Live mode

```text
Setup only
iPhone -- bearer + model + mode + SDP --> private Node broker :18791
iPhone <-- SDP answer ------------------ broker <--> selected provider API

After negotiation
iPhone microphone <========= WebRTC audio ========> model
iPhone or DAT camera -------- send-only video ----> model
iPhone transcript <====== ordered data channel ===> model
        |
        +--> short reply, if enabled --> DAT display card --> Dismiss
```

1. The user taps Start voice. The iPhone retrieves the broker credential for that origin from Keychain, requests microphone permission and creates a Unified Plan peer. It negotiates send-only video without opening a camera.
2. `server/src/live.ts` runs the broker separately from the REST gateway. `live-broker.ts` checks a dedicated bearer, validates the offer, chooses a fixed endpoint, and sends only supported fields. It applies a single 20-second provider deadline. A failed provider never falls back to a different data recipient.
3. [OpenAI WebRTC](https://developers.openai.com/api/docs/guides/voice-webrtc.md?api=live) uses `POST /v1/live/sessions` and `oai-events`. The phone waits for `session.started`. GPT-Live-1.2 can delegate a detailed question to GPT-6.3 Astra, which receives [sampled camera frames](https://developers.openai.com/api/docs/guides/live-delegation.md?delegation-mode=responses), not the entire video stream.
4. [Gemini Live Interactions](https://aistudio.google.com/docs/live-api/live-interactions) creates an interaction and exchanges SDP at `/v1beta/interactions/{id}:webrtc`. The phone waits for `interaction.connected` on `events`. Duplex uses medium thinking; Live 1 uses low. Both share the beta transport. No mid-call text or tool control is assumed.
5. A separate Share video action requests the chosen camera. Frames go from native pixel buffers to WebRTC, capped at six input frames per second to limit phone work. This is not a guarantee of network delivery or model sampling. Stopping video detaches the sender and stops capture. Previously received frames may still inform an answer.
6. Transcripts are in memory. Speaker-specific streams can overlap. The UI keeps 60 recent rows, skips interim Google deltas and does not send captions to Claude. A normal End disables transmission immediately, then waits up to two seconds for the final provider event. Background, interruption and startup cancellation close immediately. A disconnected call requires a new explicit start, including when Google requests reconnection. A new call does not resume context.

The broker sees SDP, which can contain network information, and the selected mode instructions. It does not proxy audio, video or captions. It requests `store: false` for live sessions. This is not a zero-retention agreement with either provider. Review the provider's terms before using real footage. The app does not record calls to files.

## Claude and tools

```text
Apple Speech or typed question + optional JPEG
  -> Bun channel :18790 (/ws or /upload)
  -> Claude Code with user-configured MCP permissions
  -> reply through channel -> Apple or optional ElevenLabs speech
```

MCP describes tool access. It is not a substitute for streaming media. The original channel is still the default. Switching assistants ends the active route and clears the local transcript. There is no automatic tool invocation from a live conversation. End a call, choose Claude Code, connect and explicitly make the tool request. No live transcript or camera history follows it.

The separate Node REST gateway uses `npm start`, defaults to [Claude Sonnet 5.6](https://platform.claude.com/docs/en/models/overview.md) unless overridden, and can discover MCP servers. It is not required for live mode and is not an iPhone picker option. It shares port 18790 with the channel by default; do not run both on that port.

The broker reads `.env.live`. The gateway reads `.env`. The gateway passes only the MCP SDK's default environment and each tool's explicit `env` settings to local tool processes. If a tool previously relied on inheriting a shell variable, configure it in that tool's local configuration instead.

[LiveKit](https://docs.livekit.io/agents/models/realtime/) is transport and agent infrastructure, not an alternative foundation model. A one-person call can use provider WebRTC directly. Reconsider LiveKit for a coach joining a second device, synchronized multi-camera rooms or a server-side participant. That would introduce a media processor, extra infrastructure and new consent decisions.

## Camera and Display

[Meta DAT for iOS](https://github.com/meta/meta-wearables-dat-ios/blob/main/CHANGELOG.md) supplies a single device session. The app waits for registration, an eligible device and a started session before attaching capabilities. Camera source and cue destination are independent choices:

| Camera source | Display off | Display on |
|---|---|---|
| iPhone Camera | No device session | Display only. Use a Display-capable selector. Do not request or attach the glasses camera. |
| Meta Ray-Ban | Glasses camera only | Glasses camera with optional Display on the same session. If unsupported, keep the camera. |

Turning off cues stops Display without ending the camera stream. In a live call, stopping video also tears down the optional Display session. A Display-only failure cannot switch the video source or stop iPhone capture.

Only short assistant replies qualify for a card: at most 12 words and 88 characters. For Gemini the phone waits for the transcript stop event. For GPT-Live, the app groups timed fragments by pauses and waits 950 ms for quiet. A pause is an estimate, not a final transcript. Wrapping a long reply onto another phone row never makes that row eligible. Cards clear on Dismiss or after eight seconds. Voice remains enabled. There is no gaze tracking, spatial overlay, motion analysis or video replay.

Glasses camera traffic can move the phone to the glasses' Wi-Fi network. Negotiate the live call first. If the phone then cannot reach the internet, check cellular service. A Mac reachable only on the original LAN may become unavailable to the original Claude channel. Display content uses Bluetooth LE.

## Why these models

These are external measurements, not results from this app. Different tasks and test harnesses do not form a single leaderboard.

| Evidence | Interpretation |
|---|---|
| [OpenAI streaming video evaluation](https://openai.com/index/introducing-gpt-live-1-2): ProactiveVideoQA PAUC@0.5 of 52.3 for GPT-Live-1.2 + Astra versus 37.7 for Gemini Live Duplex 1 at medium thinking. | First choice for details that change over time. Vendor comparison. |
| [Cekura real calls](https://benchmarks.cekura.ai/speech-to-speech/real-calls): median reply latency 1.34 s for Gemini Live 1, 1.88 s for GPT-Live 1.2 + Astra, 2.10 s for Gemini Live Duplex 1. | Try Gemini Live 1 for quick turns. These are voice tests, not glasses latency. |
| [Google Duplex guide](https://aistudio.google.com/docs/live-api/duplex): continuous speech overlap and one camera frame per second. [OpenAI RepCount-A](https://openai.com/index/introducing-gpt-live-1-2): 44.7% within one rep for GPT-Live-1.2 + Astra. | Coach visible setup and finish. Use a dedicated timer or sensor for measured pace, counts or fast mechanics. |

## Test on the actual devices

Use the same camera, lighting, mode, distance and network per comparison. Run five rounds per model, alternating order. Use adult volunteers and a non-sensitive scene. Record the time from the end of a question to the first audible answer separately from connection time. Score accuracy on a known label, a changed object and a held finish; interrupt mid-answer; note dropped media, wrong-speaker captions, and cost on the provider dashboard. Compare median and worst observed delays and count correct answers. Do not infer these timings from transcript arrival.

See the [setup and acceptance checklist](ClaudeVision/docs/LIVE.md) for hardware requirements, teardown checks and troubleshooting.
