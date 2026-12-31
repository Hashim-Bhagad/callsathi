import { DurableObject } from "cloudflare:workers";
import {
  InvalidField, type ResearchSlots, maxResearchRequestBytes, maxTavilyResponseBytes, parseResearch, readCapped, researchQuery,
  researchVersion, secondsToUtcMidnight, sourcesOf, tavilyBody, tavilyTimeoutMs, tavilyUrl,
} from "./research";

export interface Env {
  APP_TOKENS: string;
  FIREWORKS_API_KEY: string;
  SARVAM_API_KEY: string;
  CHAT_MODELS: string[];
  EMBEDDING_MODELS: string[];
  FIREWORKS_DAILY_CAP: number;
  SARVAM_DAILY_CAP: number;
  GATEWAY_API_KEY?: string;
  GATEWAY_URL?: string;
  GATEWAY_MODELS: Record<string, string>;
  GATEWAY_DAILY_CAP: number;
  STT_BACKUP_MODELS: string[];
  STT_BACKUP_DAILY_CAP: number;
  BACKUP_CHAT_MODEL: string;
  BACKUP_DAILY_CAP: number;
  TAVILY_API_KEY?: string;
  TAVILY_DAILY_CAP: number;
  AI: { run(model: string, input: Record<string, unknown>): Promise<unknown> };
  REST_LIMIT: RateLimit;
  SOCKET_LIMIT: RateLimit;
  DAILY: DurableObjectNamespace<DailyCounter>;
}

// One object per provider. The check and increment are a single SQLite statement.
export class DailyCounter extends DurableObject {
  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    ctx.storage.sql.exec("CREATE TABLE IF NOT EXISTS usage (day TEXT PRIMARY KEY, requests INTEGER NOT NULL)");
  }

  // In memory only: a restart just asks the provider again.
  private pausedUntil = 0;

  pause(ms: number) {
    this.pausedUntil = Date.now() + ms;
  }

  paused(): boolean {
    return Date.now() < this.pausedUntil;
  }

  take(cap: number): boolean {
    if (!Number.isSafeInteger(cap) || cap <= 0) return false;
    const day = new Date().toISOString().slice(0, 10);
    const rows = this.ctx.storage.sql.exec(
      `INSERT INTO usage VALUES (?, 1)
       ON CONFLICT(day) DO UPDATE SET requests = requests + 1 WHERE requests < ?
       RETURNING requests`,
      day, cap,
    );
    return rows.toArray().length === 1;
  }
}

function routeFor(method: string, path: string) {
  if (method === "GET") {
    if (path === "/healthz") return "health";
    if (path === "/speech-to-text-realtime/ws") return "realtime";
    if (/^\/speech-to-text\/job\/v1\/[\w-]+\/status$/.test(path)) return "status";
  }
  if (method === "POST") {
    if (path === "/inference/v1/chat/completions") return "chat";
    if (path === "/inference/v1/embeddings") return "embeddings";
    if (path === "/speech-to-text") return "voice";
    if (path === "/research/search") return "research";
    if (/^\/speech-to-text\/backup\/[12]$/.test(path)) return "stt-backup";
    if (path === "/speech-to-text/job/v1") return "create";
    if (path === "/speech-to-text/job/v1/upload-files") return "upload";
    if (path === "/speech-to-text/job/v1/download-files") return "download";
    if (/^\/speech-to-text\/job\/v1\/[\w-]+\/start$/.test(path)) return "start";
  }
  return "unknown";
}

type Route = ReturnType<typeof routeFor>;
type Provider = "fireworks" | "sarvam";
const encoder = new TextEncoder();
// SarvamRealtimeTranscriber.buildUri sends its credential only in a header.
const realtimeParams = new Set([
  "model", "mode", "language_code", "encoding", "sample_rate", "return_timestamps", "keyterms",
]);

async function authenticated(request: Request, provider: Provider, tokens: string) {
  const token = provider === "fireworks"
    ? request.headers.get("Authorization")?.match(/^Bearer ([^\s,]+)$/i)?.[1]
    : request.headers.get("api-subscription-key");
  if (!token || !tokens) return false;

  // Fixed-size digests allow unequal token lengths. Always compare every entry.
  const digest = (value: string) => crypto.subtle.digest("SHA-256", encoder.encode(value));
  const supplied = await digest(token);
  let matched = 0;
  for (const value of tokens.split(",")) {
    const expected = await digest(value.trim());
    matched |= Number(crypto.subtle.timingSafeEqual(supplied, expected));
  }
  return matched !== 0;
}

// Includes multipart overhead for voice Ask. Batch recordings use signed URLs.
const maxBodyBytes = 2 * 1024 * 1024;

async function readBody(request: Request, limit = maxBodyBytes) {
  if (Number(request.headers.get("content-length")) > limit) return null;
  const chunks: Uint8Array[] = [];
  let size = 0;
  if (request.body) {
    for await (const chunk of request.body) {
      size += chunk.byteLength;
      if (size > limit) return null;
      chunks.push(chunk);
    }
  }
  return new Blob(chunks);
}

function error(status: number, message: string) {
  return Response.json({ error: message }, { status, headers: { "Cache-Control": "no-store" } });
}

function researchError(status: number, message: string, code: string, extra: Record<string, string> = {}, retryAfter?: number) {
  const headers: Record<string, string> = { "Cache-Control": "no-store" };
  if (retryAfter) headers["Retry-After"] = String(retryAfter);
  return Response.json({ error: message, code, ...extra }, { status, headers });
}

// Tavily refuses the key (401, 403) or the plan's credit is used up (432,
// 433). Search pauses until the next UTC day, or until the DailyCounter
// restarts and the next search asks again.
const tavilyCannot = new Set([401, 403, 432, 433]);

/**
 * One structured public price search. The app sends validated slots, never
 * call text; the query is rebuilt here from the same rules. Only bounded
 * source rows come back. No cache: every answer goes to the one caller.
 */
async function researchSearch(request: Request, env: Env) {
  if (!await authenticated(request, "fireworks", env.APP_TOKENS)) return researchError(401, "Unauthorized", "unauthorized");
  const key = request.headers.get("CF-Connecting-IP") ?? "unknown";
  if (!(await env.REST_LIMIT.limit({ key })).success) return researchError(429, "Too many requests", "rate_limited", {}, 60);

  const bytes = await readBody(request, maxResearchRequestBytes);
  if (!bytes) return researchError(413, "Request too large", "too_large");
  let query: string;
  let slots: ResearchSlots;
  try {
    slots = parseResearch(JSON.parse(await bytes.text()));
    query = researchQuery(slots);
  } catch (e) {
    return researchError(400, "Invalid field", "invalid", { field: e instanceof InvalidField ? e.field : "body" });
  }

  const usage = env.DAILY.getByName("tavily");
  if (!env.TAVILY_API_KEY || await usage.paused()) return researchError(503, "Search unavailable", "disabled");
  // Every request that may reach Tavily counts, retries included.
  if (!await usage.take(env.TAVILY_DAILY_CAP)) {
    return researchError(429, "Daily limit reached", "daily_limit", {}, secondsToUtcMidnight());
  }

  const checkedAt = new Date().toISOString();
  let response: Response;
  try {
    response = await fetch(tavilyUrl, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${env.TAVILY_API_KEY}` },
      body: JSON.stringify(tavilyBody(query)),
      redirect: "manual", cache: "no-store", signal: AbortSignal.timeout(tavilyTimeoutMs),
    });
  } catch {
    return researchError(504, "Upstream request failed", "upstream");
  }
  if (tavilyCannot.has(response.status)) {
    await response.body?.cancel();
    await usage.pause(secondsToUtcMidnight() * 1000);
    return researchError(503, "Search unavailable", "disabled");
  }
  if (!response.ok) {
    await response.body?.cancel();
    return researchError(502, "Upstream request failed", "upstream", {}, response.status === 429 ? 60 : undefined);
  }
  const text = await readCapped(response.body, maxTavilyResponseBytes, response.headers.get("content-length"));
  let results: unknown;
  try {
    if (text === null) throw 0;
    results = JSON.parse(text)?.results;
  } catch {
    return researchError(502, "Upstream request failed", "upstream");
  }
  return Response.json(
    { v: researchVersion, status: "ok", query, checkedAt, sources: sourcesOf(results, slots) },
    { headers: { "Cache-Control": "no-store" } },
  );
}

// Fireworks answers these when its account has no credit left or is suspended.
const outOfCredit = new Set([402, 412]);
// Asking it again costs about half a second, and Ask has 8 s for all its steps.
const retryFireworksMs = 60_000;

// The gateway's answers when its key is refused, its credit is used up, or no
// host meets the privacy rule below. Fireworks is asked instead.
const gatewayCannot = new Set([401, 402, 403, 404]);

/** The same request on the prepaid gateway (OpenRouter's format), or null when it cannot take it. */
async function askGateway(env: Env, route: Route, request: Record<string, unknown>) {
  const model = env.GATEWAY_MODELS[String(request.model)];
  if (!env.GATEWAY_URL || !env.GATEWAY_API_KEY || !model) return null;
  const usage = env.DAILY.getByName("gateway");
  if (await usage.paused() || !await usage.take(env.GATEWAY_DAILY_CAP)) return null;
  const response = await fetch(env.GATEWAY_URL + (route === "chat" ? "/chat/completions" : "/embeddings"), {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${env.GATEWAY_API_KEY}` },
    // Only hosts that say they neither keep the text nor train on it. Fireworks
    // first: the prompts were tuned there, and the cheaper hosts took twice as
    // long and sometimes used all their tokens without an answer.
    body: JSON.stringify({ ...request, model, provider: { order: ["fireworks"], data_collection: "deny", zdr: true } }),
    redirect: "manual", cache: "no-store",
  });
  if (gatewayCannot.has(response.status)) {
    await response.body?.cancel();
    await usage.pause(retryFireworksMs);
    return null;
  }
  // Never pass back its headers, redirects or diagnostic error bodies.
  if (!response.ok) return error(response.status >= 400 ? response.status : 502, "Upstream request failed");
  return new Response(response.body, {
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
}

// What the gateway takes in one request: 24 MiB of audio, as base64. At 16 kHz
// that is 13 minutes of the app's own WAV, and far more of a dialer's m4a.
const maxBackupAudio = 32 * 1024 * 1024;
const audioFormats = new Set(["wav", "m4a", "mp3", "aac", "ogg", "flac", "webm"]);

/**
 * One recording to one of the two backup transcription models. The app asks
 * here only after Sarvam could not take the Call. The body is the recording in
 * base64, and it is passed on as it arrives: a Worker has no room to hold it.
 */
async function backupTranscript(request: Request, env: Env, url: URL) {
  const model = env.STT_BACKUP_MODELS[Number(url.pathname.slice(-1)) - 1];
  if (!env.GATEWAY_URL || !env.GATEWAY_API_KEY || !model) return error(503, "Service unavailable");
  const length = Number(request.headers.get("content-length"));
  if (!request.body || !Number.isSafeInteger(length) || length <= 0) return error(411, "Length required");
  if (length > maxBackupAudio) return error(413, "Request too large");
  let format: string;
  let keyterms: string[];
  try {
    const options = JSON.parse(decodeURIComponent(request.headers.get("x-stt-options") ?? ""));
    format = options.format;
    keyterms = options.keyterms;
    if (!audioFormats.has(format) || !Array.isArray(keyterms) || keyterms.length > 100
      || keyterms.some(term => typeof term !== "string")) throw 0;
  } catch {
    return error(400, "Unsupported parameter");
  }
  if (!await env.DAILY.getByName("stt-backup").take(env.STT_BACKUP_DAILY_CAP)) return error(429, "Daily limit reached");

  // The fields after the audio are ours. A body with quotes of its own can
  // break the JSON but not change them: the last one of a repeated key counts.
  const head = encoder.encode(`{"input_audio":{"format":"${format}","data":"`);
  const tail = encoder.encode(`"},${JSON.stringify({
    model, response_format: "verbose_json", diarize: true,
    ...(keyterms.length ? { keyterms } : {}),
    provider: { data_collection: "deny", zdr: true, options: { elevenlabs: { num_speakers: 2 } } },
  }).slice(1)}`);
  const body = new FixedLengthStream(head.byteLength + length + tail.byteLength);
  const send = async (audio: ReadableStream<Uint8Array>) => {
    let writer = body.writable.getWriter();
    await writer.write(head);
    writer.releaseLock();
    await audio.pipeTo(body.writable, { preventClose: true });
    writer = body.writable.getWriter();
    await writer.write(tail);
    await writer.close();
  };
  const sent = send(request.body);
  sent.catch(() => {}); // A cut upload fails the fetch below.
  const response = await fetch(env.GATEWAY_URL + "/audio/transcriptions", {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${env.GATEWAY_API_KEY}` },
    body: body.readable, redirect: "manual", cache: "no-store",
  });
  if (!response.ok) {
    await response.body?.cancel();
    return error(response.status >= 400 ? response.status : 502, "Upstream request failed");
  }
  return new Response(response.body, {
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
}

/** The same chat request on Cloudflare's free daily allowance, or null when that cannot answer either. */
async function backupChat(env: Env, request: Record<string, unknown>) {
  if (!env.BACKUP_CHAT_MODEL) return null;
  if (!await env.DAILY.getByName("cloudflare").take(env.BACKUP_DAILY_CAP)) return null;
  const { model: _, ...input } = request;
  // The after-call summary is the one request with a schema and no token cap.
  // This model gets its dates wrong there on low effort. Without a cap it
  // stops after 256 tokens.
  const summary = input.response_format != null && input.max_completion_tokens == null;
  input.reasoning_effort = summary ? "medium" : "low";
  input.max_completion_tokens ??= 12000;
  // Its own tool calls come back with null content, which it then rejects.
  if (Array.isArray(input.messages)) {
    input.messages = input.messages.map(m => m?.content === null ? { ...m, content: "" } : m);
  }
  try {
    const answer = await env.AI.run(env.BACKUP_CHAT_MODEL, input);
    return Response.json(answer, { headers: { "Cache-Control": "no-store" } });
  } catch {
    return null; // The day's allowance is used up, or the model is busy.
  }
}

async function proxy(
  request: Request, env: Env, url: URL, route: Route, provider: Provider, log: { upstream: string },
) {
  const fireworks = provider === "fireworks";
  const socket = route === "realtime";
  if (!await authenticated(request, provider, env.APP_TOKENS)) return error(401, "Unauthorized");
  if (socket && request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
    return error(400, "WebSocket required");
  }

  if (socket && [...url.searchParams.keys()].some(name => !realtimeParams.has(name))) {
    return error(400, "Unsupported parameter");
  }

  const limiter = socket ? env.SOCKET_LIMIT : env.REST_LIMIT;
  const key = request.headers.get("CF-Connecting-IP") ?? "unknown";
  if (!(await limiter.limit({ key })).success) return error(429, "Too many requests");

  if (route === "stt-backup") {
    log.upstream = "gateway";
    return backupTranscript(request, env, url);
  }

  // Start from empty headers. Neither client credentials nor overrides such as
  // method, host or forwarding headers may reach either provider.
  const headers = new Headers();
  let body: BodyInit | undefined;
  let chat: Record<string, unknown> | undefined;
  let inference: Record<string, unknown> | undefined;
  if (request.method === "POST") {
    const bytes = await readBody(request);
    if (!bytes) return error(413, "Request too large");
    if (fireworks) {
      const models = route === "chat" ? env.CHAT_MODELS : env.EMBEDDING_MODELS;
      try {
        const data = JSON.parse(await bytes.text());
        if (!models.includes(data?.model)) return error(403, "Model not allowed");
        // Forward the exact object checked above, even with duplicate JSON keys.
        body = JSON.stringify(data);
        inference = data;
        if (route === "chat") chat = data;
      } catch {
        return error(400, "Invalid JSON");
      }
      headers.set("Content-Type", "application/json");
    } else {
      body = bytes;
      const type = request.headers.get("Content-Type");
      if (type) headers.set("Content-Type", type);
    }
  }

  if (inference) {
    const answer = await askGateway(env, route, inference);
    if (answer) {
      log.upstream = "gateway";
      return answer;
    }
  }

  const apiKey = fireworks ? env.FIREWORKS_API_KEY : env.SARVAM_API_KEY;
  if (!apiKey) return error(503, "Service unavailable");
  if (fireworks) headers.set("Authorization", `Bearer ${apiKey}`);
  else headers.set("api-subscription-key", apiKey);
  if (socket) headers.set("Upgrade", "websocket");

  const cap = fireworks ? env.FIREWORKS_DAILY_CAP : env.SARVAM_DAILY_CAP;
  const usage = env.DAILY.getByName(provider);
  const withoutCredit = async () => {
    const backup = chat && await backupChat(env, chat);
    if (backup) log.upstream = "cloudflare";
    // The app tries a 503 again later. It would give up on a 402 or 412.
    return backup || error(503, "Service unavailable");
  };
  if (fireworks && await usage.paused()) return withoutCredit();
  if (!await usage.take(cap)) return error(429, "Daily limit reached");

  // Workers fetch uses an HTTPS upgrade for WSS. Leave the socket unaccepted
  // so the runtime can pass frames directly between the client and Sarvam.
  const origin = fireworks ? "https://api.fireworks.ai" : "https://api.sarvam.ai";
  const target = origin + url.pathname + (socket ? url.search : "");
  const response = await fetch(target, {
    method: request.method, headers, body, redirect: "manual", cache: "no-store",
  });
  if (socket && response.webSocket) {
    return new Response(null, { status: 101, webSocket: response.webSocket });
  }
  if (fireworks && outOfCredit.has(response.status)) {
    await response.body?.cancel();
    await usage.pause(retryFireworksMs);
    return withoutCredit();
  }
  // Never pass back provider headers, redirects or diagnostic error bodies.
  if (socket || !response.ok) {
    return error(response.status >= 400 ? response.status : 502, "Upstream request failed");
  }
  return new Response(response.body, {
    status: response.status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" },
  });
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const start = Date.now();
    const url = new URL(request.url);
    const route = routeFor(request.method, url.pathname);
    const upstream = route === "health" || route === "unknown" ? "none"
      : route === "research" ? "tavily"
      : route === "chat" || route === "embeddings" ? "fireworks" : "sarvam";
    const log: { upstream: string } = { upstream };
    let response: Response;
    try {
      if (upstream === "none") {
        response = route === "health" ? new Response("ok") : error(404, "Not found");
      } else if (upstream === "tavily") {
        response = await researchSearch(request, env);
      } else {
        response = await proxy(request, env, url, route, upstream, log);
      }
    } catch {
      response = error(502, "Service unavailable");
    }
    console.log({ route, status: response.status, latencyMs: Date.now() - start, upstream: log.upstream });
    return response;
  },
} satisfies ExportedHandler<Env>;
