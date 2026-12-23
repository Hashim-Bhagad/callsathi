// How promptfoo talks to the lab server, and what the judge gets to see.

/** The request body, built as data (promptfoo turns it into JSON). */
function request(prompt, vars) {
  return { data: { question: vars.question, ...(vars.person ? { person: vars.person } : {}) } };
}

/** The answer text is the output; everything else goes to metadata. */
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

/** The answer with the quotes it cites and the drafts it made, for the judge. */
function judgeView(output, context) {
  const { outcome, citations = [], drafts = [] } = context.metadata ?? {};
  const sources = citations.map((c, i) => `${i + 1}. ${c.label ?? c.person}: "${c.quote}"${c.rewrite ? ` (in English: ${c.rewrite})` : ''}`);
  const made = drafts.map((d) => `- ${d.kind} for ${d.person ?? 'the User'}: ${d.body ?? d.title ?? ''}`);
  return [
    `ANSWER (outcome: ${outcome}):`, output, '',
    'QUOTED SOURCES:', sources.join('\n') || 'none', '',
    'DRAFTS SHOWN FOR THE OWNER TO CONFIRM:', made.join('\n') || 'none',
  ].join('\n');
}

module.exports = { request, response, judgeView };
