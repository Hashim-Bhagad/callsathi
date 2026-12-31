// POST /research/search: one Tavily Basic search for a structured public
// price question, cut down to bounded source rows. The app checks the rows
// itself (packages/callsathi_core/lib/src/research/evidence.dart), which also
// holds the contract. Nothing here logs or keeps the query or page text.

export const researchVersion = 1;
export const tavilyUrl = "https://api.tavily.com/search";
export const maxResearchRequestBytes = 4 * 1024;
// Five raw pages as plain text. A bigger answer is refused, not cut.
export const maxTavilyResponseBytes = 4 * 1024 * 1024;
export const tavilyTimeoutMs = 15_000;
const maxSources = 5;
const maxPassages = 20;
const maxDateLines = 3;
const maxPassageChars = 300;
const maxTitleChars = 200;
const maxUrlChars = 500;
const istOffsetMs = 5.5 * 60 * 60 * 1000;

const categories = new Set(["steel", "produce", "material"]);
const units = new Set(["kg", "tonne", "quintal", "piece", "bag", "litre", "metre", "sqft"]);
const slotShape = /^[\p{L}\p{M}\p{N}][\p{L}\p{M}\p{N} .\-/]*$/u;
const cityShape = /^[\p{L}\p{M}][\p{L}\p{M} .\-]*$/u;
const longDigits = /\p{N}{5,}/u;
// Words that point at a person or an account, not a public price. Kept in
// step with ResearchRequest.validate in the core.
const personal = /\b(?:phone|mobile|contact|whatsapp|email|e-mail|otp|pin|password|account|acct|aadhaar|aadhar|address|upi|ifsc|pan card|bank|balance|name|number)\b/i;

export interface ResearchSlots {
  category: string;
  item: string;
  size?: string;
  grade?: string;
  city: string;
  unit: string;
}

export class InvalidField extends Error {
  constructor(readonly field: string) {
    super("Invalid field");
  }
}

const clean = (value: string) => value.trim().replace(/\s+/g, " ");

function slot(data: Record<string, unknown>, field: string, min: number, max: number, shape: RegExp, required: boolean) {
  const raw = data[field];
  if (raw === undefined || raw === null) {
    if (required) throw new InvalidField(field);
    return undefined;
  }
  if (typeof raw !== "string") throw new InvalidField(field);
  const value = clean(raw);
  if (!required && value === "") return undefined;
  if (value.length < min || value.length > max || !shape.test(value) || longDigits.test(value) || personal.test(value)) {
    throw new InvalidField(field);
  }
  return value;
}

/** Validated slots, or throws InvalidField. Unknown keys are refused. */
export function parseResearch(data: unknown): ResearchSlots {
  if (!data || typeof data !== "object" || Array.isArray(data)) throw new InvalidField("body");
  const body = data as Record<string, unknown>;
  const allowed = new Set(["v", "kind", "category", "item", "size", "grade", "city", "unit"]);
  for (const key of Object.keys(body)) if (!allowed.has(key)) throw new InvalidField(key);
  if (body.v !== researchVersion) throw new InvalidField("v");
  if (body.kind !== "price") throw new InvalidField("kind");
  const category = body.category ?? "material";
  if (typeof category !== "string" || !categories.has(category)) throw new InvalidField("category");
  if (typeof body.unit !== "string" || !units.has(body.unit)) throw new InvalidField("unit");
  return {
    category,
    item: slot(body, "item", 2, 40, slotShape, true)!,
    size: slot(body, "size", 1, 20, slotShape, false),
    grade: slot(body, "grade", 1, 30, slotShape, false),
    city: slot(body, "city", 2, 30, cityShape, true)!,
    unit: body.unit,
  };
}

/** The exact query. ResearchRequest.query in the core builds the same string. */
export function researchQuery(s: ResearchSlots) {
  return [s.item, s.size, s.grade, "price in", s.city, "INR per", s.unit].filter(Boolean).join(" ");
}

/** What Tavily is asked. Fixed fields: one credit, no generated answer. */
export function tavilyBody(query: string) {
  return {
    query,
    topic: "general",
    search_depth: "basic",
    max_results: maxSources,
    country: "india",
    include_raw_content: "text",
    include_published_date: true,
    include_answer: false,
    auto_parameters: false,
    include_images: false,
    include_favicon: false,
  };
}

// Tracking parameters removed from every link.
const tracking = /^(?:utm_.*|gclid|gbraid|wbraid|fbclid|msclkid|dclid|yclid|mc_cid|mc_eid|igshid|_ga|_gl|ref|ref_src|srsltid|spm|si|trk|cmpid)$/i;

/** A safe, clean link, or null: http(s) only, a public dotted host, no credentials. */
export function safeUrl(value: unknown): URL | null {
  if (typeof value !== "string" || value.length > 2048 || /\s/.test(value)) return null;
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    return null;
  }
  if (url.protocol !== "https:" && url.protocol !== "http:") return null;
  if (url.username || url.password || url.port) return null;
  const host = url.hostname.toLowerCase();
  if (!host.includes(".") || /^[\d.]+$/.test(host) || host.startsWith("[") || host.endsWith(".local")
    || host === "localhost" || host.endsWith(".localhost") || host.endsWith(".internal")) return null;
  for (const key of [...url.searchParams.keys()]) if (tracking.test(key)) url.searchParams.delete(key);
  url.hash = "";
  if (url.href.length > maxUrlChars) return null;
  return url;
}

// Links, control and direction characters never reach the app.
const links = /(?:https?:\/\/|www\.)\S*/gi;
const hidden = /[\u0000-\u0008\u000B-\u001F\u007F\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF]/g;
const money = /₹|\brs\.?\s?\d|\binr\b|\d\s*\/-|\brupees\b/i;
const dateLike = /\b\d{1,2}[/.\-]\d{1,2}[/.\-]\d{4}\b|\b\d{4}-\d{2}-\d{2}\b|\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+\d{1,2}|\b\d{1,2}(?:st|nd|rd|th)?[\s\-]+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)/i;
const dateWord = /\b(?:updated|update|as\s+on|as\s+of|dated|w\.?e\.?f\.?|effective|price\s+list|rates?\s+(?:for|on)|today)\b/i;

function tidy(text: string) {
  return text.replace(hidden, "").replace(links, "").replace(/[ \u00A0]+/g, " ").trim();
}

// Where a long line may be cut, best first: between table cells, after a
// sentence, at a space. "Rs. 62" and the other short forms the app reads with
// the word after them are not sentence ends.
const breaks = [/^.* \| /s, /^.*(?<!\b(?:rs|sq|min|avg|approx|incl|excl|w\.e\.f))\. /is, /^.* /s];

/** Lines of at most 300 characters. */
function lines(raw: string) {
  const out: string[] = [];
  for (const line of raw.replace(/\r/g, "").replace(/\t/g, " | ").split("\n")) {
    let rest = tidy(line);
    while (rest.length > maxPassageChars) {
      const window = rest.slice(0, maxPassageChars);
      const at = breaks.map(b => window.match(b)?.[0].length ?? 0).find(n => n > maxPassageChars / 2) ?? maxPassageChars;
      out.push(rest.slice(0, at).trim());
      rest = rest.slice(at).trim();
    }
    if (rest) out.push(rest);
  }
  return out;
}

/**
 * The page's price lines and "updated on" lines, never the search snippet.
 * Price lines naming more of the request come first, then page order.
 */
export function passagesOf(raw: unknown, slots: ResearchSlots): string[] {
  if (typeof raw !== "string" || !raw) return [];
  const words = [slots.item, slots.size, slots.grade, slots.city, slots.unit]
    .filter((w): w is string => !!w)
    .flatMap(w => w.toLowerCase().split(" "))
    .filter(w => w.length >= 2);
  const all = lines(raw);
  const dated: number[] = [];
  const priced: { index: number; score: number }[] = [];
  all.forEach((line, index) => {
    if (money.test(line)) {
      const lower = line.toLowerCase();
      priced.push({ index, score: words.filter(w => lower.includes(w)).length });
    } else if (dated.length < maxDateLines && dateLike.test(line) && dateWord.test(line)) {
      dated.push(index);
    }
  });
  const keep = priced
    .sort((a, b) => b.score - a.score || a.index - b.index)
    .slice(0, maxPassages - dated.length)
    .map(p => p.index);
  return [...dated, ...keep].sort((a, b) => a - b).map(i => all[i]);
}

/** The day in India: the app compares it with India's date. */
function isoDate(value: unknown) {
  if (typeof value !== "string") return null;
  const time = Date.parse(value);
  return Number.isNaN(time) ? null : new Date(time + istOffsetMs).toISOString().slice(0, 10);
}

export interface ResearchSource {
  url: string;
  publisher: string;
  title: string;
  publishedDate: string | null;
  passages: string[];
}

/** Bounded rows from Tavily's results. Anything unexpected is dropped. */
export function sourcesOf(results: unknown, slots: ResearchSlots): ResearchSource[] {
  if (!Array.isArray(results)) return [];
  const seen = new Set<string>();
  const out: ResearchSource[] = [];
  for (const result of results) {
    if (out.length >= maxSources) break;
    if (!result || typeof result !== "object") continue;
    const r = result as Record<string, unknown>;
    const url = safeUrl(r.url);
    if (!url || seen.has(url.href)) continue;
    const passages = passagesOf(r.raw_content, slots);
    if (!passages.length) continue;
    seen.add(url.href);
    out.push({
      url: url.href,
      publisher: url.hostname.toLowerCase().replace(/^www\./, ""),
      title: typeof r.title === "string" ? tidy(r.title).slice(0, maxTitleChars) : "",
      publishedDate: isoDate(r.published_date),
      passages,
    });
  }
  return out;
}

/** Reads at most `limit` bytes of a body, or null when it is longer. */
export async function readCapped(body: ReadableStream<Uint8Array> | null, limit: number, declared?: string | null) {
  if (Number(declared) > limit) {
    await body?.cancel();
    return null;
  }
  const chunks: Uint8Array[] = [];
  let size = 0;
  if (body) {
    for await (const chunk of body) {
      size += chunk.byteLength;
      if (size > limit) return null;
      chunks.push(chunk);
    }
  }
  return new TextDecoder().decode(await new Blob(chunks).arrayBuffer());
}

/** Seconds until the next UTC midnight, when the daily count starts again. */
export function secondsToUtcMidnight(now = Date.now()) {
  const next = new Date(now);
  next.setUTCHours(24, 0, 0, 0);
  return Math.max(1, Math.ceil((next.getTime() - now) / 1000));
}
