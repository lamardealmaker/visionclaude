import assert from "node:assert/strict";
import { once } from "node:events";
import { test, type TestContext } from "node:test";
import { createLiveBroker } from "../src/live-broker.js";

const token = "test-".repeat(10);
const keys = { token, openai: "openai-test-key", gemini: "google-test-key" };
const sdp = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nm=video 9 UDP/TLS/RTP/SAVPF 99\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n";
const answer = sdp + "a=setup:active\r\n";
const offer = { model: "gpt-live-1.2", sdp, mode: "Focus on footwork." };

async function fixture(t: TestContext, replies: Response[] = [], config = keys) {
  const requests: { url: string; headers: Headers; body: any; redirect?: string }[] = [];
  const app = createLiveBroker(config, async (url, options) => {
    requests.push({
      url: String(url), headers: new Headers(options?.headers),
      body: JSON.parse(String(options?.body)), redirect: options?.redirect,
    });
    return replies.shift() ?? new Response("no fixture", { status: 500 });
  });
  const server = app.listen(0, "127.0.0.1");
  await once(server, "listening");
  t.after(() => { server.close(); });
  const address = server.address();
  assert(address && typeof address !== "string");
  const base = "http://127.0.0.1:" + address.port;
  const headers = { Authorization: "Bearer " + token, "Content-Type": "application/json" };
  function post(body: unknown = offer) {
    return fetch(base + "/live/session", {
      method: "POST", headers, body: typeof body === "string" ? body : JSON.stringify(body),
    });
  }
  return { post, base, headers, requests };
}

test("startup refuses weak, reused or missing credentials", () => {
  for (const config of [{ ...keys, token: "" }, { ...keys, token: token + "é" },
                        { ...keys, token: token + " " }, { ...keys, openai: token }, { token }]) {
    assert.throws(() => createLiveBroker(config));
  }
});

test("both endpoints require a bearer token before parsing any data", async t => {
  const { requests, base } = await fixture(t);
  for (const route of ["models", "session"]) {
    const res = await fetch(base + "/live/" + route + "?token=" + token, {
      method: route === "session" ? "POST" : "GET",
      headers: { Authorization: "Bearer " + "0".repeat(token.length) },
    });
    assert.equal(res.status, 401);
    assert.equal(res.headers.get("Cache-Control"), "no-store");
  }
  assert.equal(requests.length, 0);
});

test("availability probe is free and never falls back to a different provider", async t => {
  const { post, base, headers, requests } = await fixture(t, [], { ...keys, openai: "" });
  const result = await fetch(base + "/live/models", { headers });
  assert.deepEqual(await result.json(), { models: ["gemini-live-duplex-1", "gemini-live-1"] });
  assert.equal((await post()).status, 503);
  assert.equal(requests.length, 0);
});

test("rejects malformed, oversized and unapproved offers", async t => {
  const { post, requests } = await fixture(t);
  for (const body of ["{", {}, { ...offer, sdp: "v=0" }, { ...offer, mode: 7 },
                      { ...offer, mode: "a".repeat(4097) }, { ...offer, model: "another" }]) {
    assert.equal((await post(body)).status, 400);
  }
  assert.equal((await post({ ...offer, sdp: sdp.repeat(1000) })).status, 413);
  assert.equal(requests.length, 0);
});

test("OpenAI exchanges one offer, fixes Astra delegation and only returns SDP", async t => {
  const { post, requests } = await fixture(t, [
    Response.json({ session: { id: "private" }, transport: { sdp: answer } }, { status: 201 }),
  ]);
  const result = await post({ ...offer, tools: ["ignored"], url: "ignored", store: true });
  assert.equal(result.status, 201);
  assert.deepEqual(await result.json(), { sdp: answer });
  assert.equal(requests.length, 1);
  const [{ url, headers, body, redirect }] = requests;
  assert.equal(url, "https://api.openai.com/v1/live/sessions");
  assert.equal(headers.get("authorization"), "Bearer " + keys.openai);
  assert.equal(headers.has("x-goog-api-key"), false);
  assert.equal(redirect, "error");
  assert.deepEqual(body.transport, { type: "webrtc", sdp });
  assert.equal(body.session.model, offer.model);
  assert.equal(body.session.store, false);
  assert.equal(body.session.delegation.type, "responses");
  assert.equal(body.session.delegation.responses.model, "gpt-6.3-astra");
  assert.equal(body.session.delegation.responses.tools, undefined);
  assert.match(body.session.instructions, /footwork/);
});

for (const [model, level] of [["gemini-live-duplex-1", "medium"], ["gemini-live-1", "low"]]) {
  test(model + " creates an interaction before the WebRTC exchange", async t => {
    const { post, requests } = await fixture(t, [
      Response.json({ id: "abc=123" }), Response.json({ answer_sdp: answer, secret: "ignored" }),
    ]);
    const response = await post({ ...offer, model });
    assert.equal(response.status, 201);
    assert.deepEqual(await response.json(), { sdp: answer });
    assert.equal(requests.length, 2);
    const [create, connect] = requests;
    for (const r of requests) {
      assert.equal(r.headers.get("x-goog-api-key"), keys.gemini);
      assert.equal(r.headers.has("authorization"), false);
      assert.equal(r.redirect, "error");
    }
    assert.equal(create.url, "https://generativelanguage.googleapis.com/v1beta/interactions");
    assert.equal(create.body.model, model);
    assert.equal(create.body.store, false);
    assert.match(create.body.system_instruction, /footwork/);
    assert.equal(create.body.generation_config.thinking_level, level);
    assert.equal(connect.url, create.url + "/abc%3D123:webrtc");
    assert.deepEqual(connect.body, { offer_sdp: sdp });
  });
}

test("bad responses are redacted and repeated session starts are capped", async t => {
  const { post, requests } = await fixture(t, [
    new Response("sensitive", { status: 401 }), new Response("sensitive", { status: 429 }),
    Response.json({ transport: { sdp: "invalid" } }), Response.json({}),
  ]);
  for (const [i, status] of [502, 429, 502, 502, 502, 502, 429].entries()) {
    const res = await post(i === 3 ? { ...offer, model: "gemini-live-1" } : offer);
    assert.equal(res.status, status);
    assert.doesNotMatch(await res.text(), /sensitive|test-key/);
  }
  assert.equal(requests.length, 6);
});

test("leaving during setup cancels the in-flight provider request", { timeout: 4000 }, async t => {
  let started!: () => void;
  const pending = new Promise<void>(resolve => { started = resolve; });
  let aborted!: () => void;
  const cancelled = new Promise<void>(resolve => { aborted = resolve; });
  const app = createLiveBroker(keys, async (_url, options) => {
    const signal = options?.signal;
    assert(signal);
    started();
    await once(signal, "abort");
    aborted();
    throw new Error("aborted");
  });
  const server = app.listen(0, "127.0.0.1");
  await once(server, "listening");
  t.after(() => { server.close(); server.closeAllConnections(); });
  const address = server.address();
  assert(address && typeof address !== "string");
  const controller = new AbortController();
  const response = fetch("http://127.0.0.1:" + address.port + "/live/session", {
    method: "POST", signal: controller.signal, body: JSON.stringify(offer),
    headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
  });
  await pending;
  controller.abort();
  await assert.rejects(response, { name: "AbortError" });
  await cancelled;
});
