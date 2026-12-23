# Live voice and vision setup

For a first run, use the iPhone camera with GPT-Live 1.2. You need an iPhone running iOS 17.2 or later, a Mac with Xcode and Node.js 22, and API access for the provider you choose. Claude Code, MCP, Bun, Apple Speech recognition, ElevenLabs and LiveKit are not required for a live call.

## Run the private broker

On the Mac, from the repository root:

```bash
cd ClaudeVision/server
npm ci
cp -n .env.live.example .env.live
chmod 600 .env.live
openssl rand -hex 32
```

Put the random value in `LIVE_TOKEN` in the untracked `.env.live`. Use a dedicated token, not a channel token or an API key. Don't put these values in the Claude gateway's `.env` or export them in your shell profile. Add at least one provider key to `.env.live`:

| Variable | What it unlocks |
|---|---|
| `OPENAI_API_KEY` | [GPT-Live-1.2](https://developers.openai.com/api/docs/models/gpt-live-1.2.md) with [GPT-6.3 Astra](https://developers.openai.com/api/docs/guides/live-delegation.md?delegation-mode=responses) delegation. Your project needs access to both. |
| `GEMINI_API_KEY` | [Gemini Live 1 and Gemini Live Duplex 1](https://aistudio.google.com/docs/live-api/live-interactions) through the v1beta Live Interactions API. |

Choose one way for the phone to reach the broker:

- **HTTPS, recommended:** Leave `LIVE_HOST=127.0.0.1` and `LIVE_PORT=18791`. Put a private HTTPS reverse proxy with a trusted certificate in front of that address. Forward only `GET /live/models` and `POST /live/session`, preserving Authorization. Enter the HTTPS origin on the phone, with no path, query or credentials. Redirects are rejected.
- **Local Debug build:** On a trusted personal network only, set `LIVE_HOST` to your Mac's LAN address. For example, if the Mac is at `192.168.1.20`, enter `http://192.168.1.20:18791` on your phone. A Mac's `.local` hostname also works if resolvable. Allow inbound connections from your phone. Plain HTTP exposes the broker token, mode instructions and signaling to the network. Release builds require HTTPS.

Start the broker and keep it running for new calls:

```bash
npm run live
```

This is a single-owner service. A holder of the broker token can initiate billable sessions. There is a six-starts-per-minute limit, not a spending cap. Set provider budget alerts and limits, and rotate `LIVE_TOKEN` if anyone else obtains it. Never expose the Mac's Claude channel, dashboard or REST gateway as the live broker.

## Connect the iPhone

1. Open `ClaudeVision/ios/ClaudeVision.xcodeproj` in Xcode 27. Swift Package Manager resolves [WebRTC 159](https://github.com/stasel/WebRTC) and [Meta DAT 1.2](https://github.com/meta/meta-wearables-dat-ios). Set your team and a unique bundle identifier. Build for your iPhone. For phone-only testing with a team that cannot sign the Wi-Fi entitlements, clear Code Signing Entitlements locally; restore them for glasses.
2. In Settings, choose an **Assistant**. Enter the live broker address and **LIVE_TOKEN**, then tap **Check & save**. This checks the broker's configured models and saves the token for that origin in the phone's Keychain. It makes no provider call and does not verify quota, entitlement or a key's validity.
3. Tap **Done**, select the mode, then tap **Start voice**. Allow microphone access. Ask a question. Wait for **Mic on**, then tap **Share video** and allow camera access. The selected provider now receives the camera view. Mute and Stop video are independent. Mute does not end billing.
4. Tap **End** to stop the call. The phone also closes live calls on background or audio interruption. To use your Mac's tools, choose **Claude Code** in Settings and connect separately. [Claude channel setup](../../README.md#set-up-the-original-claude-code-channel) uses a different port and token.

## Glasses and Display

1. Pair the glasses in Meta AI. For a development build use Developer Mode. For distribution set `META_APP_ID`, `CLIENT_TOKEN` and your Apple signing team from your own [Wearables developer account](https://wearables.developer.meta.com/). Do not commit your values. Keep Hotspot Configuration and Access Wi-Fi Information enabled for glasses video.
2. In VisionClaude Settings, select **Meta Ray-Ban**. Tap **Connect Glasses via Meta AI**, approve registration and use **Allow glasses camera in Meta AI** if prompted. Do this before starting a call. Allow Bluetooth and Local Network access on the phone.
3. On a Display model, optionally turn on **Show short replies on Display**. Choose **Coach**, start voice, then share video. Accept the glasses Wi-Fi prompt. Open the hinges and keep the phone connected to the internet. Regular Ray-Bans do not render cards.
4. Hold a stance or finish and ask, “Give me one cue for the next rep.” A short assistant caption can appear after a pause. Dismiss the card or let it clear after eight seconds. Long replies stay on the phone and in audio. The card is not a silent mode. No video clips are saved.

The glasses camera can switch the phone off the original LAN. Start the live call before sharing the glasses camera. If it drops, check cellular data or try the phone camera. A local Mac may be unreachable until the phone rejoins its network. If prompted to update the glasses firmware or DAT app, do so in Meta AI. See [Meta's camera and Display samples](https://github.com/meta/meta-wearables-dat-ios/tree/main/samples).

## Device checklist

Use a consenting adult and a non-sensitive scene. Get permission before streaming anyone's voice or image. The broker requests non-stored live sessions, not a guarantee of zero provider retention. Check privacy and usage terms before use with students.

- **Voice:** Verify each provisioned model starts only after a tap. Interrupt a spoken reply. Check both speakers' captions and the selected audio route. Turn the mic off and verify the provider hears nothing new.
- **Video:** Ask about a printed word, change it, then stop sharing. Verify the camera indicator clears. Previously sent images may remain in the model's context. Deny camera permission and confirm voice still works.
- **Glasses:** Repeat with regular and Display glasses. Check one short card, Dismiss, timeout and a long reply. Stop and quickly restart video. Confirm Display failure does not stop the camera. In Claude Code, turn off Display while a card is visible and verify the next reply stays off the lens. Check the headset route after the Wi-Fi change.
- **End:** Cancel while connecting, background during video, and interrupt audio. Check the phone's capture indicators clear, the call does not restart and there is no automatic switch to Claude. Confirm provider usage and charges in the actual project.
- **Legacy:** Switch back to Claude Code and check one snapshot, one spoken reply and a permission-gated tool request. No live transcript should follow the switch.

If setup works but a call fails, check the provider project, model access and quota on the broker. If signaling succeeds and media never starts, try another network. There is no bundled TURN relay. [Architecture, benchmark sources and A/B procedure](../../ARCHITECTURE.md).
