import { config } from "dotenv";
import { createLiveBroker } from "./live-broker.js";

// Deliberately separate from the Claude gateway. No tool discovery or MCP
// subprocesses, no client-supplied URLs, no media handling, no auth bypass.
config({ path: ".env.live" });
const port = Number(process.env.LIVE_PORT || 18791);
const host = process.env.LIVE_HOST || "127.0.0.1";
if (!Number.isInteger(port) || port < 1 || port > 65535) {
  throw new Error("Set LIVE_PORT to a valid port.");
}

const app = createLiveBroker({
  token: process.env.LIVE_TOKEN?.trim() || "",
  openai: process.env.OPENAI_API_KEY?.trim(),
  gemini: process.env.GEMINI_API_KEY?.trim(),
});
const server = app.listen(port, host, () => {
  console.log(`VisionClaude signaling on ${host}:${port}. Use TLS for network access.`);
});
server.requestTimeout = 15_000;
server.headersTimeout = 10_000;
for (const signal of ["SIGINT", "SIGTERM"]) {
  process.once(signal, () => server.close());
}
