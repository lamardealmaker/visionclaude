<h1 align="center">
<pre>
<span style="color:#FF9500">██╗   ██╗██╗███████╗██╗ ██████╗ ███╗   ██╗</span>
<span style="color:#FF9500">██║   ██║██║██╔════╝██║██╔═══██╗████╗  ██║</span>
<span style="color:#CC7700">██║   ██║██║███████╗██║██║   ██║██╔██╗ ██║</span>
<span style="color:#CC7700">╚██╗ ██╔╝██║╚════██║██║██║   ██║██║╚██╗██║</span>
<span style="color:#FFB74D"> ╚████╔╝ ██║███████║██║╚██████╔╝██║ ╚████║</span>
<span style="color:#FFB74D">  ╚═══╝  ╚═╝╚══════╝╚═╝ ╚═════╝ ╚═╝  ╚═══╝</span>

<span style="color:#FF9500"> ██████╗██╗      █████╗ ██╗   ██╗██████╗ ███████╗</span>
<span style="color:#FF9500">██╔════╝██║     ██╔══██╗██║   ██║██╔══██╗██╔════╝</span>
<span style="color:#CC7700">██║     ██║     ███████║██║   ██║██║  ██║█████╗  </span>
<span style="color:#CC7700">██║     ██║     ██╔══██║██║   ██║██║  ██║██╔══╝  </span>
<span style="color:#FFB74D">╚██████╗███████╗██║  ██║╚██████╔╝██████╔╝███████╗</span>
<span style="color:#FFB74D"> ╚═════╝╚══════╝╚═╝  ╚═╝ ╚═════╝ ╚═════╝ ╚══════╝</span>
</pre>
</h1>

<p align="center">
<b>Live voice and vision on iPhone and Meta glasses</b><br>
<sub>Built by <a href="https://github.com/mrdulasolutions">@mrdulasolutions</a></sub>
</p>

<p align="center">
<img src="https://img.shields.io/badge/Channel_Mode-Claude_Code_Direct-FF9500?style=flat-square&logo=anthropic&logoColor=white" />
<img src="https://img.shields.io/badge/iPhone-1080p_@_30fps-FF9500?style=flat-square&logo=apple&logoColor=white" />
<img src="https://img.shields.io/badge/Meta_DAT-1.2.0-FF9500?style=flat-square&logo=meta&logoColor=white" />
<img src="https://img.shields.io/badge/TTS-ElevenLabs_Flash-FF9500?style=flat-square" />
</p>

---

**VisionClaude** has two ways to talk. Choose a live model for a conversation about a changing scene, or keep Claude Code for a single snapshot and tools on your Mac. You choose the route. There is no automatic handoff.

## [Set up live voice and video](ClaudeVision/docs/LIVE.md)

| Assistant | When to choose it |
|---|---|
| GPT-Live 1.2 + GPT-6.3 Astra | Start here for visual questions and detailed follow-ups. |
| Gemini Live Duplex 1 | Try natural interruptions and overlapping speech. Beta. |
| Gemini Live 1 | Try short, turn-based exchanges. |
| Claude Code | Keep the original snapshot, skills and MCP workflow. Default for existing users. |

The live broker only sets up the connection. Media travels over WebRTC between the phone and the selected provider. Start voice explicitly, share the iPhone or glasses camera separately, and tap End when done. Provider usage can incur charges. See the [model evidence and architecture](ARCHITECTURE.md).

For practice, put the iPhone on a tripod to the side, select **iPhone Camera**, and turn on **Show short replies on Display**. Choose **Coach** and ask for one cue between reps. The phone can see your stance and finish while Meta Ray-Ban Display shows the cue. The glasses camera stays off. For a first-person view instead, select **Meta Ray-Ban**. [Compare the two setups](ClaudeVision/docs/LIVE.md#glasses-and-display).

## Set up the original Claude Code channel

### What You Need

| Requirement | How to Get It |
|---|---|
| Mac with Xcode 27 | For the iPhone build |
| Node.js 22+ | `brew install node` |
| Bun | `curl -fsSL https://bun.sh/install \| bash` |
| iPhone (iOS 17.2+) | Physical device, USB cable |
| Claude Code CLI | `npm install -g @anthropic-ai/claude-code` |

### Step 1: Clone and Setup

```bash
git clone https://github.com/lamardealmaker/visionclaude.git
cd visionclaude/ClaudeVision
./setup.sh
```

The interactive installer is for the original Claude setup. Live calls use the separate [live guide](ClaudeVision/docs/LIVE.md) and do not require this installer.

<p align="center">
<img src="ClaudeVision/docs/images/setup-screenshot.png" alt="VisionClaude Setup" width="500" />
</p>

### Step 2: Start the Channel

Add VisionClaude as an MCP server in your project's `.mcp.json`:

```json
{
  "mcpServers": {
    "visionclaude": {
      "command": "bun",
      "args": ["run", "/path/to/visionclaude/ClaudeVision/channel/server.ts"]
    }
  }
}
```

Then launch Claude Code with the channel enabled:

```bash
claude --dangerously-load-development-channels "server:visionclaude"
```

### Step 3: Get Your Token

Open the dashboard in your browser:

```
http://localhost:18790
```

You'll see your **Channel Token**, your **Mac's IP address**, and copy buttons for both. The dashboard also lets you send messages to your phone, configure ElevenLabs TTS, and monitor activity.

### Step 4: Connect Your Phone

Open the VisionClaude app on your iPhone, go to **Settings**, and enter:

| Setting | Value |
|---|---|
| **Host** | Your Mac's IP (shown on dashboard) |
| **Port** | `18790` |
| **Channel Token** | Copy from dashboard |

Tap **Connect**. You should see a green status indicator — you're now talking directly to your Claude Code session.

### Step 5: Start Talking

Tap the mic and ask “What am I looking at?” Claude gets a snapshot alongside your words. Only the Claude channel has access to tools configured in that session. Keep confirmation on for consequential actions.

---

## Claude channel features

### Vision
- **iPhone camera** — 1920x1080 (1080p) @ 30fps, continuous autofocus
- **Meta Ray-Ban glasses**: high-resolution camera stream requested at 15 fps via DAT. Model sampling and local camera rate are different.
- High-performance `CADisplayLink` renderer (smooth video, not snapshots)
- 85% JPEG quality for accurate text/brand/object identification

### Voice
- **STT**: Apple Speech Recognition, on-device when supported
- **TTS**: ElevenLabs Flash v2.5 with 10 selectable voices, or Apple TTS fallback
- Tap-to-interrupt: stop Claude mid-sentence
- Bluetooth mic routing for hands-free glasses operation
- Configurable from the web dashboard or iOS app settings

### Channel Dashboard (http://localhost:18790)

<p align="center">
<img src="ClaudeVision/docs/images/dashboard-screenshot.png" alt="VisionClaude Dashboard" width="500" />
</p>

- Retro terminal UI with live status monitoring
- Auto-detects and displays your Mac's IP
- One-click copy for token, IP, and all settings
- Send messages to your phone from your Mac
- Configure ElevenLabs API key directly
- Activity log showing all inbound/outbound messages
- Live client connection count

### Security
- **Shared secret token** — auto-generated, required for all connections
- Token stored at `~/.claude/channels/visionclaude/.channel-token` (owner-only permissions)
- Use the legacy channel only on a trusted LAN. It has a public health check and local dashboard endpoints. Never expose the dashboard or tool gateway directly to the internet.
- Override with `VISIONCLAUDE_TOKEN=your-custom-token` env var

### Tool permissions

Review tool permissions in Claude Code before letting a voice interaction make changes. Do not automatically approve actions based on text seen on camera. Live models have no access to the channel or tools.

---

## Optional Claude REST gateway

This separate REST service is for API clients. The iPhone assistant selector offers Claude Code and the three live models, not this REST server. Set an Anthropic key and a strong `GATEWAY_API_KEY` before running on a trusted network:

```bash
cd ClaudeVision/server
cp .env.example .env        # Add your ANTHROPIC_API_KEY
npm install && npm run build && npm start
```

Gateway Mode auto-discovers MCP servers from your Claude Desktop config and skills from your local repos. It uses the Claude API directly instead of going through Claude Code.

### Adding MCP Servers (Gateway Mode)

Edit `~/Library/Application Support/Claude/claude_desktop_config.json`:

**Local server:**
```json
{
  "mcpServers": {
    "slack": {
      "command": "npx",
      "args": ["-y", "@anthropic/mcp-slack"],
      "env": { "SLACK_BOT_TOKEN": "xoxb-your-token" }
    }
  }
}
```

**Remote server:**
```json
{
  "mcpServers": {
    "paysponge": {
      "url": "https://api.wallet.paysponge.com/mcp",
      "headers": { "Authorization": "Bearer your-api-key" }
    }
  }
}
```

Stop and restart the gateway after changing its configuration.

---

## Meta Ray-Ban glasses

Pair in Meta AI, register VisionClaude, and explicitly approve camera access. Choose **Meta Ray-Ban** in Camera Source. Regular glasses provide video and Bluetooth audio; display-capable glasses can also show short cards. See [glasses setup and field tests](ClaudeVision/docs/LIVE.md#glasses-and-display) and [Meta's iOS SDK](https://github.com/meta/meta-wearables-dat-ios).

By using the Wearables Device Access Toolkit, you agree to the [Meta Wearables Developer Terms](https://wearables.developer.meta.com/terms) and [Acceptable Use Policy](https://wearables.developer.meta.com/acceptable-use-policy).

---

## ElevenLabs Voices

Configure via the web dashboard (http://localhost:18790) or iOS app Settings.

| Voice | Style | Gender |
|---|---|---|
| Rachel | Calm & warm | Female |
| Drew | Well-rounded | Male |
| Clyde | Deep & strong | Male |
| Paul | Ground news | Male |
| Domi | Assertive | Female |
| Dave | British conversational | Male |
| Fin | Irish | Male |
| Sarah | Soft & young | Female |
| Antoni | Well-rounded | Male |
| Elli | Young & emotional | Female |

Uses `eleven_flash_v2_5` model for lowest latency.

---

## Architecture

See [ARCHITECTURE.md](ARCHITECTURE.md) for the WebRTC setup flow, media and tool boundaries, provider contracts and evaluation plan. Source lives under `ClaudeVision/ios`, `ClaudeVision/server` and `ClaudeVision/channel`.

---

## License

MIT

## Disclaimer

This project is not affiliated with, endorsed by, or officially connected to Anthropic, PBC, Meta Platforms, Inc., or ElevenLabs, Inc. Claude is a trademark of Anthropic. Meta, Ray-Ban, and the Meta Wearables Device Access Toolkit are trademarks of Meta Platforms, Inc. ElevenLabs is a trademark of ElevenLabs, Inc.

---

<p align="center">
Built by <a href="https://github.com/mrdulasolutions">@mrdulasolutions</a>
</p>
