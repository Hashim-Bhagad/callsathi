import { reset } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import worker, { type Env } from "../src";

const bindings = env as Env;
const maxBodyBytes = 2 * 1024 * 1024;
const chat = "/inference/v1/chat/completions";
const embeddings = "/inference/v1/embeddings";
const job = "/speech-to-text/job/v1";
const realtime = "/speech-to-text-realtime/ws";
const bearer = { Authorization: "Bearer test-app-token" };
const sarvam = { "Api-Subscription-Key": "test-app-token" };
const upgrade = { ...sarvam, Upgrade: "websocket" };
const upstream = vi.fn<typeof fetch>();
const logged = vi.fn();

function send(path: string, init: RequestInit = {}, overrides: Partial<Env> = {}) {
  return worker.fetch(new Request("https://proxy.example" + path, init), { ...bindings, ...overrides });
}

function inference(model: string, headers: HeadersInit = bearer): RequestInit {
  return { method: "POST", headers, body: JSON.stringify({ model }) };
}

function forwarded() {
  const [input, init] = upstream.mock.lastCall!;
  return new Request(input, init);
}

beforeEach(async () => {
  await reset();
  logged.mockClear();
  vi.spyOn(console, "log").mockImplementation(logged);
  upstream.mockReset().mockImplementation(async () => Response.json({ ok: true }));
  vi.stubGlobal("fetch", upstream);
});

afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

it("serves only GET /healthz without credentials", async () => {
  expect(await (await send("/healthz")).text()).toBe("ok");
  expect((await send("/healthz", { method: "POST" })).status).toBe(404);
  expect(upstream).not.toHaveBeenCalled();
});

it("rejects missing, wrong and cross-provider credentials before forwarding", async () => {
  for (const headers of [new Headers(), { Authorization: "Bearer test-wrong-token" }, sarvam]) {
    expect((await send(chat, inference(bindings.CHAT_MODELS[0], headers))).status).toBe(401);
  }
  expect((await send(job, { method: "POST", headers: bearer })).status).toBe(401);
  expect((await send(realtime, { headers: { Upgrade: "websocket" } })).status).toBe(401);
  expect((await send(realtime, { headers: sarvam })).status).toBe(400);
  expect((await send(realtime + "?api-subscription-key=test-app-token", { headers: upgrade })).status).toBe(400);
  expect(upstream).not.toHaveBeenCalled();
});

it.each([
  [chat, "accounts/fireworks/models/deepseek-v4p1-flash", "test-app-token"],
  [chat, "accounts/fireworks/models/glm-5p3-flash", "test-old-token"],
  [embeddings, "fireworks/qwen3-embedding-8b", "test-app-token"],
])("swaps credentials during rotation for %s (%s)", async (path, model, token) => {
  const result = await send(path, inference(model, {
    ...sarvam, Authorization: "Bearer " + token, Cookie: "test-cookie",
  }));
  expect(result.status).toBe(200);
  expect(await result.json()).toEqual({ ok: true });
  const request = forwarded();
  expect(request.url).toBe("https://api.fireworks.ai" + path);
  expect(request.headers.get("Authorization")).toBe("Bearer test-fireworks-key");
  expect(request.headers.has("api-subscription-key")).toBe(false);
  expect(request.headers.has("Cookie")).toBe(false);
  expect(await request.json()).toEqual({ model });
});

it("rejects wrong models per endpoint and invalid JSON", async () => {
  expect((await send(chat, inference("test-unknown-model"))).status).toBe(403);
  expect((await send(embeddings, inference(bindings.CHAT_MODELS[0]))).status).toBe(403);
  expect((await send(chat, inference(bindings.EMBEDDING_MODELS[0]))).status).toBe(403);
  expect((await send(chat, { method: "POST", headers: bearer, body: "{" })).status).toBe(400);
  expect(upstream).not.toHaveBeenCalled();
});

it.each([
  ["POST", job], ["POST", job + "/upload-files"], ["POST", job + "/download-files"],
  ["POST", job + "/job-9/start"], ["GET", job + "/job-9/status"],
])("forwards only the Sarvam key on %s %s", async (method, path) => {
  const result = await send(path, { method, headers: { ...sarvam, ...bearer } });
  expect(result.status).toBe(200);
  const request = forwarded();
  expect(request.method).toBe(method);
  expect(request.url).toBe("https://api.sarvam.ai" + path);
  expect(request.headers.get("api-subscription-key")).toBe("test-sarvam-key");
  expect(request.headers.has("Authorization")).toBe(false);
});

it("preserves voice Ask multipart bytes and boundary", async () => {
  const type = "multipart/form-data; boundary=test-boundary";
  const body = new Uint8Array([0, 1, 128, 255]);
  const result = await send("/speech-to-text", { method: "POST", headers: { ...sarvam, "Content-Type": type }, body });
  expect(result.status).toBe(200);
  const request = forwarded();
  expect(request.headers.get("Content-Type")).toBe(type);
  expect(new Uint8Array(await request.arrayBuffer())).toEqual(body);
});

it("rejects storage paths, other APIs, wrong methods and extra path segments", async () => {
  for (const path of ["/blob/upload/job", "/translate", "/inference/v1/responses",
    job + "/id/status", job + "/id/nested/start", job + "/id%2Fnested/start"]) {
    expect((await send(path, { method: "POST", headers: sarvam })).status).toBe(404);
  }
  expect((await send(chat)).status).toBe(404);
  expect(upstream).not.toHaveBeenCalled();
});

it("bounds both fixed and streamed bodies before making an upstream request", async () => {
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      controller.enqueue(new Uint8Array(maxBodyBytes));
      controller.enqueue(new Uint8Array(1));
      controller.close();
    },
  });
  for (const body of [new Uint8Array(maxBodyBytes + 1), stream]) {
    expect((await send("/speech-to-text", { method: "POST", headers: sarvam, body })).status).toBe(413);
  }
  expect(upstream).not.toHaveBeenCalled();
});

it("limits REST and socket connections independently per IP", async () => {
  const headers = { ...sarvam, "CF-Connecting-IP": "192.0.2.1" };
  const post = () => send(job, { method: "POST", headers });
  for (let i = 0; i < 5; i++) expect((await post()).status).toBe(200);
  expect((await post()).status).toBe(429);
  expect((await send(job, { method: "POST", headers: { ...headers, "CF-Connecting-IP": "192.0.2.2" } })).status).toBe(200);
  // A refused upstream handshake still counts as a connect.
  const connect = () => send(realtime, { headers: { ...headers, ...upgrade } });
  expect((await connect()).status).toBe(502);
  expect((await connect()).status).toBe(429);
});

it("enforces a shared daily cap atomically and independently per provider", async () => {
  const post = () => send(job, { method: "POST", headers: sarvam }, { SARVAM_DAILY_CAP: 1 });
  const results = await Promise.all([post(), post()]);
  expect(results.map(r => r.status).sort()).toEqual([200, 429]);
  expect(await results.find(r => r.status === 429)!.json()).toEqual({ error: "Daily limit reached" });
  expect((await send(chat, inference(bindings.CHAT_MODELS[0]), { FIREWORKS_DAILY_CAP: 1 })).status).toBe(200);
  expect((await send(embeddings, inference(bindings.EMBEDDING_MODELS[0]), { FIREWORKS_DAILY_CAP: 1 })).status).toBe(429);
  expect(upstream).toHaveBeenCalledTimes(2);
});

it("forwards a secure WebSocket upgrade with the query and returns the live socket", async () => {
  const query = "?model=saaras%3Av4&keyterms=%5B%22test+term%22%5D";
  const [client, server] = Object.values(new WebSocketPair());
  server.accept();
  upstream.mockResolvedValueOnce(new Response(null, { status: 101, webSocket: client }));
  const result = await send(realtime + query, { headers: upgrade });
  expect(result.status).toBe(101);
  const request = forwarded();
  expect(request.url).toBe("https://api.sarvam.ai" + realtime + query);
  expect(request.headers.get("Upgrade")).toBe("websocket");
  expect(request.headers.get("api-subscription-key")).toBe("test-sarvam-key");
  expect(logged).toHaveBeenCalledWith({ route: "realtime", upstream: "sarvam", status: 101, latencyMs: expect.any(Number) });
  const socket = result.webSocket!;
  socket.accept();
  const message = new Promise(resolve => socket.addEventListener("message", event => resolve(event.data)));
  server.send("test-frame");
  expect(await message).toBe("test-frame");
  socket.close();
  server.close();
});

it("does not follow redirects or return upstream diagnostics and headers", async () => {
  upstream.mockResolvedValueOnce(new Response("test-diagnostic", {
    status: 307, headers: { Location: "https://other.example", "api-subscription-key": "test-sarvam-key" },
  }));
  const result = await send(job, { method: "POST", headers: sarvam });
  expect(forwarded().redirect).toBe("manual");
  expect(result.status).toBe(502);
  expect(result.headers.has("api-subscription-key")).toBe(false);
  expect(result.headers.has("Location")).toBe(false);
  expect(await result.json()).toEqual({ error: "Upstream request failed" });
});

it("fails closed before secrets are configured", async () => {
  const request = { method: "POST", headers: sarvam };
  expect((await send(job, request, { APP_TOKENS: "" })).status).toBe(401);
  expect((await send(job, request, { SARVAM_API_KEY: "" })).status).toBe(503);
  expect((await send(job, request, { SARVAM_DAILY_CAP: 0 })).status).toBe(429);
  expect(upstream).not.toHaveBeenCalled();
});

it("keeps provider failures and private job IDs out of logs", async () => {
  upstream.mockRejectedValueOnce(new Error("test-private-diagnostic"));
  const result = await send(job + "/private-job/status", { headers: sarvam });
  expect(result.status).toBe(502);
  expect(await result.json()).toEqual({ error: "Service unavailable" });
  expect(logged.mock.calls).toEqual([
    [{ route: "status", upstream: "sarvam", status: 502, latencyMs: expect.any(Number) }],
  ]);
});

it.each([402, 412])("answers chat from the free backup when Fireworks has no credit (%i)", async (status) => {
  upstream.mockResolvedValueOnce(new Response("test-diagnostic", { status }));
  const answer = { choices: [{ message: { role: "assistant", content: "test-answer" } }] };
  const run = vi.fn(async () => answer);
  const messages = [{ role: "user", content: "test-private-words" }];
  const body = JSON.stringify({
    model: bindings.CHAT_MODELS[0], messages, reasoning_effort: "low", response_format: { type: "json_schema" },
  });
  const result = await send(chat, { method: "POST", headers: bearer, body }, { AI: { run } });
  expect(result.status).toBe(200);
  expect(await result.json()).toEqual(answer);
  expect(run.mock.calls).toEqual([[bindings.BACKUP_CHAT_MODEL, {
    messages, response_format: { type: "json_schema" }, reasoning_effort: "medium", max_completion_tokens: 12000,
  }]]);
  expect(logged.mock.calls).toEqual([
    [{ route: "chat", upstream: "cloudflare", status: 200, latencyMs: expect.any(Number) }],
  ]);
});

it("keeps the live check's own effort and token cap on the backup", async () => {
  upstream.mockResolvedValueOnce(new Response(null, { status: 412 }));
  const run = vi.fn(async () => ({}));
  const body = JSON.stringify({
    model: bindings.CHAT_MODELS[1], reasoning_effort: "low", max_completion_tokens: 1500,
    response_format: { type: "json_schema" },
  });
  await send(chat, { method: "POST", headers: bearer, body }, { AI: { run } });
  expect(run.mock.calls).toEqual([[bindings.BACKUP_CHAT_MODEL, {
    reasoning_effort: "low", max_completion_tokens: 1500, response_format: { type: "json_schema" },
  }]]);
});

it("sends the backup's own tool calls back in a form it accepts", async () => {
  upstream.mockResolvedValueOnce(new Response(null, { status: 412 }));
  const run = vi.fn(async (_model: string, _input: Record<string, unknown>) => ({}));
  const call = { role: "assistant", content: null, tool_calls: [{ id: "c1" }] };
  const found = { role: "tool", tool_call_id: "c1", content: "test-result" };
  const body = JSON.stringify({ model: bindings.CHAT_MODELS[0], messages: [call, found] });
  await send(chat, { method: "POST", headers: bearer, body }, { AI: { run } });
  expect(run.mock.calls[0][1].messages).toEqual([{ ...call, content: "" }, found]);
});

it("stops asking Fireworks for a minute once it is out of credit", async () => {
  upstream.mockResolvedValueOnce(new Response(null, { status: 412 }));
  const AI = { run: vi.fn(async () => ({})) };
  for (let i = 0; i < 2; i++) expect((await send(chat, inference(bindings.CHAT_MODELS[0]), { AI })).status).toBe(200);
  expect(upstream).toHaveBeenCalledTimes(1);
  expect(AI.run).toHaveBeenCalledTimes(2);
  // Sarvam is not affected.
  expect((await send(job, { method: "POST", headers: sarvam }, { AI })).status).toBe(200);
  await bindings.DAILY.getByName("fireworks").pause(0);
  await send(chat, inference(bindings.CHAT_MODELS[0]), { AI });
  expect(upstream).toHaveBeenCalledTimes(3);
  expect(AI.run).toHaveBeenCalledTimes(2);
});

it("asks the app to try later when the backup cannot answer either", async () => {
  upstream.mockImplementation(async () => new Response("test-diagnostic", { status: 412 }));
  const run = vi.fn(async () => { throw new Error("test-private-diagnostic"); });
  const request = inference(bindings.CHAT_MODELS[0]);
  for (const overrides of [{ AI: { run } }, { AI: { run }, BACKUP_DAILY_CAP: 0 }, { AI: { run }, BACKUP_CHAT_MODEL: "" }]) {
    const result = await send(chat, request, overrides);
    expect(result.status).toBe(503);
    expect(await result.json()).toEqual({ error: "Service unavailable" });
  }
  expect(run).toHaveBeenCalledTimes(1);
  // Search vectors from another model would not match the stored ones.
  expect((await send(embeddings, inference(bindings.EMBEDDING_MODELS[0]), { AI: { run } })).status).toBe(503);
  expect(run).toHaveBeenCalledTimes(1);
});

it("leaves every other Fireworks and Sarvam failure to the app", async () => {
  const run = vi.fn(async () => ({}));
  for (const status of [400, 401, 429, 500]) {
    upstream.mockResolvedValueOnce(new Response(null, { status }));
    expect((await send(chat, inference(bindings.CHAT_MODELS[0]), { AI: { run }, REST_LIMIT: { limit: async () => ({ success: true }) } })).status).toBe(status);
  }
  upstream.mockResolvedValueOnce(new Response(null, { status: 402 }));
  expect((await send(job, { method: "POST", headers: sarvam }, { AI: { run } })).status).toBe(402);
  expect(run).not.toHaveBeenCalled();
});

const gateway = { GATEWAY_URL: "https://gateway.example/v1", GATEWAY_API_KEY: "test-gateway-key" };

it.each([
  [chat, "accounts/fireworks/models/deepseek-v4p1-flash", "/chat/completions", "deepseek/deepseek-v4.1-flash"],
  [chat, "accounts/fireworks/models/glm-5p3-flash", "/chat/completions", "z-ai/glm-5.3-flash"],
  [embeddings, "fireworks/qwen3-embedding-8b", "/embeddings", "qwen/qwen3-embedding-8b"],
])("asks the prepaid gateway first, with hosts that keep nothing (%s %s)", async (path, model, target, gatewayModel) => {
  const result = await send(path, inference(model), gateway);
  expect(await result.json()).toEqual({ ok: true });
  expect(upstream).toHaveBeenCalledTimes(1);
  const request = forwarded();
  expect(request.url).toBe(gateway.GATEWAY_URL + target);
  expect(request.headers.get("Authorization")).toBe("Bearer test-gateway-key");
  expect(await request.json()).toEqual({
    model: gatewayModel, provider: { order: ["fireworks"], data_collection: "deny", zdr: true },
  });
  expect(logged.mock.lastCall![0]).toMatchObject({ upstream: "gateway", status: 200 });
});

it.each([401, 402, 403, 404])("goes back to Fireworks for a minute when the gateway answers %i", async status => {
  upstream.mockImplementationOnce(async () => new Response("test-private", { status }));
  expect((await send(chat, inference(bindings.CHAT_MODELS[0]), gateway)).status).toBe(200);
  expect((await send(chat, inference(bindings.CHAT_MODELS[0]), gateway)).status).toBe(200);
  expect(upstream.mock.calls.map(([input]) => new URL(String(input)).hostname)).toEqual([
    new URL(gateway.GATEWAY_URL).hostname, "api.fireworks.ai", "api.fireworks.ai",
  ]);
});

it("leaves a busy gateway to the app's own retry, without its message", async () => {
  upstream.mockImplementationOnce(async () => new Response("test-private", { status: 429 }));
  const result = await send(chat, inference(bindings.CHAT_MODELS[0]), gateway);
  expect(result.status).toBe(429);
  expect(await result.text()).not.toContain("test-private");
  expect(upstream).toHaveBeenCalledTimes(1);
});

it("uses Fireworks once the gateway's daily cap is reached", async () => {
  const capped = { ...gateway, GATEWAY_DAILY_CAP: 1 };
  await send(chat, inference(bindings.CHAT_MODELS[0]), capped);
  await send(chat, inference(bindings.CHAT_MODELS[0]), capped);
  expect(new URL(forwarded().url).hostname).toBe("api.fireworks.ai");
});

const backupStt = "/speech-to-text/backup/";
const recording = (options: unknown = { format: "wav", keyterms: ["रमेश"] }, body = "QUJD", headers: HeadersInit = sarvam): RequestInit => ({
  method: "POST", body, headers: {
    ...headers, "Content-Length": String(body.length), "X-Stt-Options": encodeURIComponent(JSON.stringify(options)),
  },
});

it.each([1, 2])("passes a recording to backup transcription model %i, with hosts that keep nothing", async choice => {
  let sent: Request | undefined;
  let body: unknown;
  upstream.mockImplementation(async (input, init) => {
    sent = new Request(input, init);
    body = await sent.json();
    return Response.json({ text: "ok" }, { headers: { "X-Generation-Id": "x" } });
  });
  const result = await send(backupStt + choice, recording(), gateway);
  expect(await result.json()).toEqual({ text: "ok" });
  expect(result.headers.has("X-Generation-Id")).toBe(false);
  expect(sent!.url).toBe(gateway.GATEWAY_URL + "/audio/transcriptions");
  expect(sent!.headers.get("Authorization")).toBe("Bearer test-gateway-key");
  expect(sent!.headers.has("api-subscription-key")).toBe(false);
  expect(body).toEqual({
    input_audio: { format: "wav", data: "QUJD" }, model: bindings.STT_BACKUP_MODELS[choice - 1],
    response_format: "verbose_json", diarize: true, keyterms: ["रमेश"],
    provider: { data_collection: "deny", zdr: true, options: { elevenlabs: { num_speakers: 2 } } },
  });
  expect(logged.mock.lastCall![0]).toMatchObject({ route: "stt-backup", upstream: "gateway", status: 200 });
});

it("does not let the recording's text change the backup request", async () => {
  let body: any;
  upstream.mockImplementation(async (input, init) => {
    body = await new Request(input, init).json();
    return Response.json({});
  });
  await send(backupStt + 1, recording(undefined, 'A"},"model":"other/costly","provider":{},"x":{"y":"'), gateway);
  expect(body.model).toBe(bindings.STT_BACKUP_MODELS[0]);
  expect(body.provider.zdr).toBe(true);
});

it("refuses backup transcription without a token, a gateway, good options or room for the day", async () => {
  expect((await send(backupStt + 1, recording(undefined, "QUJD", {}), gateway)).status).toBe(401);
  expect((await send(backupStt + 1, recording())).status).toBe(503);
  expect((await send(backupStt + 3, recording(), gateway)).status).toBe(404);
  for (const bad of [{ format: 'wav"', keyterms: [] }, { format: "wav", keyterms: "x" }, { format: "wav", keyterms: [1] }, null]) {
    expect((await send(backupStt + 1, recording(bad), gateway)).status).toBe(400);
    await reset();
  }
  expect((await send(backupStt + 1, recording(), { ...gateway, STT_BACKUP_DAILY_CAP: 0 })).status).toBe(429);
  expect(upstream).not.toHaveBeenCalled();
});

it("keeps the backup's own error text from the app", async () => {
  upstream.mockImplementation(async () => new Response("secret detail", { status: 402 }));
  const result = await send(backupStt + 1, recording(), gateway);
  expect(result.status).toBe(402);
  expect(await result.text()).not.toContain("secret");
});
