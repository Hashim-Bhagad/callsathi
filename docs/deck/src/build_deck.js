// Builds ../CallSathi-daemon.pptx from the assets build_assets.py rendered.
// Run: NODE_PATH=<node_modules with pptxgenjs> PPTX_SKILL=<pptx skill dir> node build_deck.js
// Pixel headlines, labels, readouts, mock-ups and diagrams are PNGs (the real Geist fonts).
// Body text is live text in Arial so it looks the same without our fonts installed.
const path = require("path");
const pptxgen = require("pptxgenjs");
const A = path.join(__dirname, "assets");
const SIZES = require(path.join(A, "manifest.json"));
const LOGO = path.join(__dirname, "..", "logo");
const OUT = path.join(__dirname, "..", "CallSathi-daemon.pptx");

const THEME = {
  name: "CallSathi Signal", headFontFace: "Arial", bodyFontFace: "Arial",
  colors: { dk1: "EDEDED", lt1: "050505", dk2: "8F8F8F", lt2: "111111", accent1: "FFB224", accent2: "7FD1B9",
            accent3: "F5E663", accent4: "FF4D4D", accent5: "FF7A1A", accent6: "262626", hlink: "FFB224", folHlink: "8F8F8F" },
};
const pres = new pptxgen();
pres.layout = "LAYOUT_WIDE";            // 13.333 x 7.5 in
pres.theme = { headFontFace: THEME.headFontFace, bodyFontFace: THEME.bodyFontFace };
pres.title = "CallSathi: knows who's real, remembers every call";
pres.author = "Team daemon";
pres.company = "Team daemon";
const C = pres.SchemeColor;
const PAPER = C.text1, MUTED = C.text2, AMBER = C.accent1, CARD = C.background2, LINE = C.accent6;
const L = 0.6, R = 12.733, W = R - L;

pres.defineSlideMaster({ title: "TITLE", background: { path: path.join(A, "bg_title.png") } });
pres.defineSlideMaster({
  title: "CONTENT", background: { color: THEME.colors.lt1 },
  objects: [{ image: { path: path.join(LOGO, "callsathi-mark-transparent.png"), x: R - 0.5, y: 0.42, w: 0.5, h: 0.5 } }],
});

// ---- helpers
function img(s, name, o) {            // place by height or width, keeping the PNG's aspect ratio
  const [pw, ph] = SIZES[name];
  let w = o.w, h = o.h;
  if (w == null) w = (h * pw) / ph; else if (h == null) h = (w * ph) / pw;
  const x = o.right != null ? o.right - w : o.x;
  s.addImage({ path: path.join(A, name + ".png"), x, y: o.y, w, h, altText: o.alt || name });
  return { x, y: o.y, w, h };
}
function text(s, t, o) {
  s.addText(t, Object.assign({ isTextBox: true, margin: 0, valign: "top", color: PAPER, fontSize: 14, fit: "none" }, o));
}
function card(s, x, y, w, h, o = {}) {
  s.addShape(pres.ShapeType.roundRect, { x, y, w, h, rectRadius: 0.1, fill: { color: o.fill || CARD }, line: { color: o.line || LINE, width: 0.75 }, objectName: o.name });
}
function headline(s, name, alt) { img(s, name, { x: L, y: 0.42, h: 1.12, alt }); }
const run = (t, o = {}) => ({ text: t, options: o });

// =========================================================== 1. Title
pres.addSection({ title: "Pitch" });
{
  const s = pres.addSlide({ masterName: "TITLE", sectionTitle: "Pitch" });
  s.addImage({ path: path.join(LOGO, "callsathi-lockup-transparent.png"), x: L, y: 0.5, h: 0.52, w: 0.52 * (1274 / 400), altText: "CallSathi logo" });
  img(s, "l_event", { x: L, y: 1.5, h: 0.19, alt: "iQOO Builders Cup 2026, Productivity track, Team daemon" });
  img(s, "h1", { x: L, y: 1.85, h: 2.2, alt: "Knows who's real. Remembers every call." });
  text(s, "A call companion for people whose work runs on phone calls.", { x: L, y: 4.17, w: 7.9, h: 0.4, fontSize: 19 });
  img(s, "l_built", { x: L, y: 4.68, h: 0.19, alt: "Built for iQOO 16" });
  text(s, [run("Team daemon  ", { bold: true }), run("Hashim Bhagad · Asad Ali Khan · Ratnesh Gandhi", { color: MUTED })], { x: L, y: 4.98, w: 7.9, h: 0.3, fontSize: 13 });
  img(s, "phone_during", { x: 9.0, y: 0.55, h: 7.3, alt: "Concept screen: the live Trust check overlay showing Likely scam with three reasons" });
  img(s, "l_concept1", { right: 8.8, y: 0.66, h: 0.19, alt: "Concept screen" });
  s.addNotes("We are team daemon: Hashim Bhagad, Asad Ali Khan and Ratnesh Gandhi. CallSathi is a call companion for people whose work runs on phone calls. It checks whether the voice on the line is real, and it turns every call into Memory you can search and act on. The screen on the right is a concept of the live Trust check.");
}

// =========================================================== 2. Story
{
  const s = pres.addSlide({ masterName: "CONTENT", sectionTitle: "Pitch" });
  headline(s, "h2", "One unknown number. Customer, or scam?");
  const y = 1.95, h = 2.5, cw = 4.25;
  card(s, L, y, cw, h, { name: "Customer card" });
  img(s, "l_customer", { x: L + 0.3, y: y + 0.3, h: 0.19, alt: "Could be a customer" });
  text(s, "“20 boxes, ₹12,000, deliver Friday.”", { x: L + 0.3, y: y + 0.68, w: cw - 0.6, h: 0.8, fontSize: 22, bold: true });
  text(s, "A supplier you never saved. Next week you can’t find his number or prove the price.", { x: L + 0.3, y: y + 1.6, w: cw - 0.6, h: 0.7, fontSize: 14, color: MUTED });
  card(s, R - cw, y, cw, h, { name: "Scam card" });
  img(s, "l_scam", { x: R - cw + 0.3, y: y + 0.3, h: 0.19, alt: "Could be a scam" });
  text(s, "“This is SBI. Your KYC expires today.”", { x: R - cw + 0.3, y: y + 0.68, w: cw - 0.6, h: 0.8, fontSize: 22, bold: true });
  text(s, "A fake bank call, in an AI-cloned voice. Next comes the request for your OTP.", { x: R - cw + 0.3, y: y + 1.6, w: cw - 0.6, h: 0.7, fontSize: 14, color: MUTED });
  // the ring between them
  const mid = L + cw, gap = W - 2 * cw;
  const ring = img(s, "r_ring", { x: mid + 0.35, y: y + 1.02, w: gap - 0.7, alt: "+91 90045 ..132" });
  img(s, "l_incoming", { x: mid + 0.35, y: y + 0.72, w: gap - 0.7, alt: "Incoming call, number not saved" });
  s.addShape(pres.ShapeType.line, { x: mid + 0.08, y: ring.y + ring.h + 0.22, w: gap - 0.16, h: 0, line: { color: AMBER, width: 1.5, dashType: "dash", beginArrowType: "triangle", endArrowType: "triangle" } });
  // the framing line
  text(s, [run("Every unknown caller is a potential customer or a potential scam, and "), run("CallSathi tells you which", { color: AMBER, bold: true }),
           run(" before you waste the call or lose the money.")], { x: L, y: 4.78, w: W, h: 0.85, fontSize: 23 });
  const pains = [["Everything lives in your head", "Prices, dates and promises are said once and never written down."],
                 ["Disputes with no record", "“I said ₹500, not ₹700.” The one who remembers better wins."],
                 ["Scams now sound like someone real", "A check that only reads the words can't tell a cloned voice."]];
  pains.forEach(([a, b], i) => {
    const x = L + i * (W / 3);
    text(s, [run(a, { bold: true, fontSize: 15, breakLine: true }), run(b, { color: MUTED, fontSize: 13 })], { x, y: 5.98, w: W / 3 - 0.35, h: 0.95, paraSpaceAfter: 4 });
  });
  s.addNotes("Picture a tiles shop owner at 4 pm. An unsaved number rings. It is either an order or a fraud, and today he loses either way: the order's details vanish, or the money does. Everyone who takes dozens of calls a day has this problem, and so do families with elderly parents. Every unknown caller is a potential customer or a potential scam, and CallSathi tells you which before you waste the call or lose the money. Scam checkers read the words. We also check whether the voice itself is real, and then we remember the call.");
}

// =========================================================== 3. Solution on the phone
{
  const s = pres.addSlide({ masterName: "CONTENT", sectionTitle: "Pitch" });
  headline(s, "h3", "It tells you who's real. Then it remembers the call.");
  img(s, "l_concept", { right: R, y: 1.36, h: 0.19, alt: "Concept screens" });
  const cols = [["l_before", "phone_before", "Caller brief", "Who this is, your last talk, open Promises."],
                ["l_during", "phone_during", "Trust check", "A Trust level, live, with the reasons."],
                ["l_after", "phone_after", "Summary and Tasks", "Promises, a Task, a WhatsApp recap."],
                ["l_memory", "phone_ask", "Ask", "A cited answer and a Proof clip."]];
  const ph = 4.5, pw = ph * (1080 / 2280), step = (W - pw) / 3;
  cols.forEach(([lab, shot, t, d], i) => {
    const x = L + i * step;
    img(s, lab, { x, y: 1.86, h: 0.19, alt: lab });
    text(s, t, { x, y: 2.13, w: step - 0.2, h: 0.3, bold: true, fontSize: 15 });
    img(s, shot, { x, y: 2.52, h: ph, alt: "Concept screen: " + t + ". " + d });
  });
  s.addNotes("Before the call you see who this is and what is pending between you. During it, a live Trust check shows Looks real, Be careful or Likely scam, always with the reasons. After it you get the summary, your Tasks and a recap to send. Later you just ask, and the answer cites the call and plays the moment. These are concept screens.");
}

// =========================================================== 4. Every feature
{
  const s = pres.addSlide({ masterName: "CONTENT", sectionTitle: "Pitch" });
  headline(s, "h4", "Before. During. After. And memory.");
  const F = {
    before: [["Caller brief", "Last talk, open Promises, money mentioned"], ["Unsaved-person lookup", "“Probably: Raju, courier (2 calls)”"], ["Missed-call triage", "Ranked by what’s pending, not by time"]],
    memory: [["Search by role or topic", "“mailman” finds a call that said “dakiya”"], ["Ask across calls", "A cited answer that jumps to the moment"], ["Proof clip", "The 10 seconds where it was agreed"], ["Hands-free", "Ask by voice, hear the answer"]],
    during: [["AI-voice check", "Live meter from our VoiceGuard model"], ["Scam check", "OTP, fake KYC, “digital arrest”, remote apps"], ["Liveness challenge", "The caller repeats a random phrase"], ["OTP shield", "Full-screen warning if a code arrives"],
             ["Emergency-contact alert", "An SMS to the one person you chose"], ["Detail chips", "Amounts, dates and addresses, one tap to save"], ["Pitch mode", "Your notes follow the conversation"]],
    after: [["Transcript and summary", "As spoken, plus three lines in English"], ["Tasks to calendar", "Due date taken from the call"], ["WhatsApp recap", "“As discussed: 20 boxes by Friday”"], ["Save the contact", "Suggests “Raju, courier”"],
            ["Promise tracker", "Both ways, on a home-screen widget"], ["Daily digest", "Who called, what’s pending, what’s due"], ["Clash check", "“Friday delivery promised to 3 customers”"]],
  };
  const cw = (W - 0.4) / 3, top = 1.85, bottom = 7.05;
  function column(x, y, h, lab, items) {
    card(s, x, y, cw, h, { name: lab });
    img(s, lab, { x: x + 0.28, y: y + 0.24, h: 0.19, alt: lab });
    const pitch = (h - 0.62) / items.length;
    items.forEach(([a, b], i) => text(s, [run(a, { bold: true, fontSize: 14, breakLine: true }), run(b, { color: MUTED, fontSize: 11 })],
      { x: x + 0.28, y: y + 0.6 + i * pitch, w: cw - 0.45, h: pitch - 0.04, valign: "top" }));
  }
  const hb = 2.2, hm = bottom - top - hb - 0.2;
  column(L, top, hb, "l_before", F.before);
  column(L, top + hb + 0.2, hm, "l_memory", F.memory);
  column(L + cw + 0.2, top, bottom - top, "l_during", F.during);
  column(L + 2 * (cw + 0.2), top, bottom - top, "l_after", F.after);
  s.addNotes("Every feature, grouped by the moment it helps: three before the call, seven during it, seven after it, and four for Memory. The safety half is the Trust check. The business half is Memory: search, recaps, the Promise tracker and the daily digest. Others summarise calls. CallSathi also acts on them.");
}

// =========================================================== 5. Architecture
{
  const s = pres.addSlide({ masterName: "CONTENT", sectionTitle: "Pitch" });
  headline(s, "h5", "Two audio lanes. One memory. No backend.");
  img(s, "l_arch", { right: R, y: 1.36, h: 0.19, alt: "Simplified from the full system diagram" });
  img(s, "arch", { x: L, y: 1.95, w: W, alt: "Architecture. On the phone: Android services; a live lane from the mic to VoiceGuard and the scam-talk check, to a Trust level, to the overlay, OTP shield and SMS; an after-call lane from the dialer recording to Passages, digest and embeddings; Ask with an agent loop and hybrid retrieval; and Memory in one encrypted SQLite database. Cloud: Sarvam gets audio, Gemini gets text only." });
  s.addNotes("An accessibility service keeps the microphone open during a call. So the live lane can run our VoiceGuard model on the phone and stream the same audio to Sarvam for text, which feeds the scam-talk check. After the call, the dialer's own recording gives clean audio for the full transcript, the digest and the embeddings. Everything lands in one encrypted SQLite database on the phone. There is no server of ours.");
}

// =========================================================== 6. Tech stack
{
  const s = pres.addSlide({ masterName: "CONTENT", sectionTitle: "Pitch" });
  headline(s, "h6", "What runs on the phone, and what doesn't");
  const top = 1.85, ph = 3.72, lw = 7.35, rw = W - lw - 0.2, T = 0.52;
  card(s, L, top, lw, ph, { name: "On the phone" });
  card(s, L + lw + 0.2, top, rw, ph, { name: "Cloud APIs" });
  img(s, "l_onphone", { x: L + 0.28, y: top + 0.24, h: 0.19, alt: "On the phone" });
  img(s, "l_cloud", { x: L + lw + 0.48, y: top + 0.24, h: 0.19, alt: "Cloud APIs" });
  const rowsL = [
    [["logo_flutter", "logo_dart", "logo_kotlin"], "Flutter with Dart, plus one small Kotlin module", "One app. Kotlin only for call screening."],
    [["logo_voiceguard", "logo_onnxruntime"], "VoiceGuard (XLS-R + AASIST) on ONNX Runtime", "Our own AI-voice model, on live call audio."],
    [["logo_qualcomm"], "Aiming for the Snapdragon Hexagon NPU (QNN)", "The CPU is the fallback, and what runs today."],
    [["logo_sqlite", "t_fts", "t_vec"], "SQLite, encrypted with SQLite3MultipleCiphers", "FTS5 keyword search and sqlite-vec vector search."],
  ];
  const pitch = (ph - 0.72) / 4;
  rowsL.forEach(([tiles, a, b], i) => {
    const y = top + 0.66 + i * pitch;
    tiles.forEach((t, k) => img(s, t, { x: L + 0.28 + k * (T + 0.08), y: y + 0.04, h: T, alt: t.replace(/^(logo|t)_/, "") + " logo" }));
    text(s, [run(a, { bold: true, fontSize: 15, breakLine: true }), run(b, { color: MUTED, fontSize: 12 })], { x: L + 2.2, y, w: lw - 2.4, h: pitch - 0.05, valign: "top", paraSpaceAfter: 2 });
  });
  const rowsR = [
    ["logo_sarvam", "Sarvam Saaras v4", "Live, and batch with speaker separation."],
    ["logo_gemini", "Gemini 3.8 Flash", "The memory agent and the after-call digest."],
    ["logo_gemini", "Gemini 3.5 Flash-Lite", "Live scam confirmation."],
    ["logo_gemini", "Gemini Embedding 2", "Vectors for Memory search."],
  ];
  rowsR.forEach(([t, a, b], i) => {
    const x = L + lw + 0.48, y = top + 0.66 + i * pitch;
    img(s, t, { x, y: y + 0.04, h: T, alt: a + " logo" });
    text(s, [run(a, { bold: true, fontSize: 15, breakLine: true }), run(b, { color: MUTED, fontSize: 12 })], { x: x + T + 0.2, y, w: rw - T - 0.5, h: pitch - 0.05, valign: "top", paraSpaceAfter: 2 });
  });
  // Android strip
  const ay = top + ph + 0.3;
  img(s, "logo_android", { x: L, y: ay - 0.03, h: 0.25, alt: "Android logo" });
  img(s, "l_android", { x: L + 0.35, y: ay, h: 0.19, alt: "Android on the iQOO 16" });
  const an = [["t_a11y", "Accessibility", "Mic stays open in calls"], ["t_overlay", "Overlay", "The live Trust check"], ["t_sms", "SMS", "OTP shield and alerts"],
              ["t_screen", "Call screening", "The number, as it rings"], ["t_widget", "Home widget", "Open Promises"]];
  an.forEach(([t, a, b], i) => {
    const x = L + i * (W / 5);
    img(s, t, { x, y: ay + 0.42, h: T, alt: a });
    text(s, [run(a, { bold: true, fontSize: 14, breakLine: true }), run(b, { color: MUTED, fontSize: 11 })], { x: x + T + 0.14, y: ay + 0.42, w: W / 5 - T - 0.24, h: 0.7, valign: "top" });
  });
  s.addNotes("This is the mobile-relevance slide. Our own anti-spoofing model runs on the phone, today on the CPU, and we are aiming for the Hexagon NPU through QNN. We will only say 'on the NPU' once the phone shows it. Speech-to-text and the language models are APIs. Search and storage stay on the phone, in one encrypted SQLite file.");
}

// =========================================================== 7. Proof, cost, limits
{
  const s = pres.addSlide({ masterName: "CONTENT", sectionTitle: "Pitch" });
  headline(s, "h7", "Measured and costed. Honestly labelled.");
  const top = 1.85, ch = 2.0, cw = (W - 0.4) / 3;
  const stats = [
    ["l_full", [["r_eer", "EER"], ["r_auc", "ROC-AUC"]], "On 3,733 held-out test clips, on a computer."],
    ["l_int8", [["r_eer8", "EER"], ["r_clones", "team clones caught"]], "What runs on the phone today. Paired 332-clip set."],
    ["l_cost", [["r_cost", "a day for 100 calls"]], "About ₹3.9 a call. Gemini prices from Jan 1, 2027."],
  ];
  stats.forEach(([lab, nums, foot], i) => {
    const x = L + i * (cw + 0.2);
    card(s, x, top, cw, ch, { name: lab });
    img(s, lab, { x: x + 0.28, y: top + 0.24, h: 0.19, alt: lab });
    nums.forEach(([n, cap], k) => {
      const nx = x + 0.28 + k * 1.85;
      const r = img(s, n, { x: nx, y: top + 0.55, h: 0.62, alt: n });
      if (nums.length > 1) text(s, cap, { x: nx, y: top + 1.2, w: 1.8, h: 0.22, fontSize: 11, color: MUTED });
      else text(s, cap, { x: nx + r.w + 0.15, y: top + 0.78, w: cw - r.w - 0.6, h: 0.3, fontSize: 14, color: PAPER });
    });
    text(s, foot, { x: x + 0.28, y: top + 1.47, w: cw - 0.5, h: 0.4, fontSize: 11, color: MUTED });
  });
  const cols = [
    ["l_impact", ["People who take dozens of calls a day: shop owners, brokers, contractors, recruiters, freelancers.", "Families protecting elderly parents.", "Free: the Trust check. Paid: business Memory."]],
    ["l_privacy", ["Audio goes to Sarvam for text. Text goes to Google Gemini.", "With no network, the voice check, Caller brief and keyword search still work.", "Memory stays encrypted on the phone. No backend."]],
    ["l_limits", ["Clone detection is tested in English and Hindi only. The model was trained on 5 languages.", "Runs on the phone, aiming for the NPU.", "VoiceGuard weights are CC-BY-NC, so a commercial release needs a retrain."]],
  ];
  const y2 = top + ch + 0.35;
  cols.forEach(([lab, lines], i) => {
    const x = L + i * (cw + 0.2);
    img(s, lab, { x, y: y2, h: 0.19, alt: lab });
    text(s, lines.map((t, k) => run(t, { breakLine: k < lines.length - 1 })), { x, y: y2 + 0.36, w: cw - 0.25, h: 1.9, fontSize: 14, paraSpaceAfter: 7 });
  });
  img(s, "ascii", { x: L, y: 6.48, h: 0.5, alt: "CallSathi" });
  img(s, "l_event", { right: R, y: 6.74, h: 0.19, alt: "iQOO Builders Cup 2026, Productivity track, Team daemon" });
  s.addNotes("The model exists and is measured, and we say which number belongs to which build: 2.97 percent EER for the full trained model, 5.42 percent for the int8 build that runs on the phone, which caught 13 of 16 clones our team made. A heavy user with 100 calls a day costs about 390 rupees a day. Audio goes to Sarvam and transcript text to Gemini; Memory stays encrypted on the phone. With no network, the voice check, the Caller brief and keyword search keep working. We are clear about what is not proven yet: clone detection in English and Hindi only, the NPU still a target, and a retrain needed before a commercial release.");
}

(async () => {
  await pres.writeFile({ fileName: OUT });
  const { applyTheme } = require(path.join(process.env.PPTX_SKILL, "scripts", "apply_theme.js"));
  await applyTheme(OUT, THEME);
  console.log("wrote", OUT);
})();
