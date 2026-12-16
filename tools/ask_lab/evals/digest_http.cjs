// How promptfoo talks to the digest flow, and what the judge gets to see.

/** The request body, built as data (promptfoo turns it into JSON). */
function request(prompt, vars) {
  return {
    data: {
      id: vars.id,
      callDate: vars.callDate,
      callTime: vars.callTime ?? '11:00',
      direction: vars.direction,
      contact: vars.contact ?? null,
      turns: vars.turns,
    },
  };
}

/** The 3-line summary text is the output; everything else goes to metadata. */
function response(json, text) {
  const result = json?.result;
  if (typeof result?.text !== 'string') throw new Error(`No result.text in the reply: ${String(text).slice(0, 200)}`);
  const { text: output, usage = {}, ...metadata } = result;
  return {
    output,
    metadata: { ...metadata, usage },
    tokenUsage: { prompt: usage.prompt, completion: usage.completion, total: usage.total, numRequests: usage.calls },
  };
}

/** The transcript and full digest reply, formatted for the judge. */
function judgeView(output, context) {
  const m = context.metadata ?? {};
  const turns = (context.vars?.turns ?? []).map((t, i) => `${i} [spk ${t.spk ?? '?'}]: ${t.text}`);
  const summary = Array.isArray(m.summary) && m.summary.length ? m.summary.map((s, i) => `${i + 1}. ${s}`) : [output];
  const rewrites = (m.passages ?? []).map((p, i) => `${i}: ${p.rewriteEn ?? ''}`);
  const op = m.otherParty
    ? `name=${m.otherParty.name ?? 'null'}, role=${m.otherParty.role ?? 'null'}, org=${m.otherParty.org ?? 'null'}, selfIntro=${Boolean(m.otherParty.selfIntro)}`
    : 'none';
  const person = m.person ? `displayName=${m.person.displayName ?? 'null'}, showableName=${Boolean(m.person.showableName)}` : 'none';
  const promises = (m.promises ?? []).map((p) => {
    const tag = (Number.isFinite(p.confidence) ? p.confidence >= 0.6 : Boolean(p.firm)) ? 'firm' : 'possible';
    const due = p.dueDate ? `${p.dueDate}${p.dueTime ? ` ${p.dueTime}` : ''}` : 'none';
    return `- [${tag}] owedBy=${p.owedBy}, what="${p.what ?? ''}", amountPaise=${p.amountPaise ?? 'null'}, due=${due}, needsReview=${Boolean(p.needsReview)}, hasTask=${Boolean(p.hasTask)}`;
  });
  const scams = (m.scamSignals ?? []).map((s) => `- ${s.category} (${s.speaker ?? 'unknown'}): "${s.quote ?? ''}"`);
  return [
    'TRANSCRIPT:', turns.join('\n') || 'none', '',
    `DIGEST (state: ${m.ingestState ?? 'unknown'}, speakersKnown: ${m.speakersKnown}, userSpeakerId: ${m.userSpeakerId ?? 'null'}):`,
    'SUMMARY:', summary.join('\n'), '',
    `RECAP DRAFT: ${m.recapDraft ?? 'none'}`, '',
    'PASSAGE REWRITES:', rewrites.join('\n') || 'none', '',
    `OTHER PARTY: ${op}`,
    `PERSON: ${person}`, '',
    'PROMISES:', promises.join('\n') || 'none', '',
    'SCAM SIGNALS:', scams.join('\n') || 'none',
  ].join('\n');
}

module.exports = { request, response, judgeView };
