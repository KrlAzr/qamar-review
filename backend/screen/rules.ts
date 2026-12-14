// Deno/TS copy of ../rules.mjs - keep in sync. Pure, no I/O.
// deno-lint-ignore-file no-explicit-any
// Submitted content is untrusted data: HTML comments/tags stripped first.

export const RULEBOOK = [
  { id: "S1", team: "shariah", severity: "ABSOLUTE", region: "All",
    rule: 'Promotes or offers interest (riba), e.g. "interest", "APR", "AER", or a fixed interest rate on savings.',
    fix: "Remove any reference to interest, APR or AER. Describe returns as profit share / expected profit with risk wording, subject to Shariah review." },
  { id: "S2", team: "shariah", severity: "ABSOLUTE", region: "All",
    rule: "Promotes a prohibited sector: alcohol, gambling, conventional banks, pork, or adult entertainment.",
    fix: "Remove promotion of the prohibited sector." },
  { id: "S3", team: "shariah", severity: "ESCALATE", region: "All",
    rule: "Mentions crypto or digital assets in any way.",
    fix: "Shariah reviewer to decide. Consider removing the crypto / digital asset mention." },
  { id: "S4", team: "shariah", severity: "ESCALATE", region: "All",
    rule: 'Makes an absolute religious claim: "100% halal", "guaranteed halal" or "halal certified".',
    fix: 'Shariah reviewer to decide. Avoid absolute claims such as "100% halal".' },
  { id: "S5", team: "shariah", severity: "FIX", region: "All",
    rule: 'Describes a product as "Shariah-compliant" without the phrase "as certified by our Shariah Supervisory Board".',
    fix: 'Add "as certified by our Shariah Supervisory Board" after "Shariah-compliant".' },
  { id: "F1", team: "compliance", severity: "ABSOLUTE", region: "All",
    rule: 'Guarantees returns, or says investing is "risk-free" or has "no risk".',
    fix: "Remove any guarantee of returns and any risk-free / no-risk claim. State that returns are not guaranteed." },
  { id: "F2", team: "compliance", severity: "FIX", region: "UK / UAE",
    rule: 'Missing the required risk warning for its region. UK: "Capital at risk. The value of investments can go down as well as up." UAE: "Investing involves risk."',
    fix: "Add the required risk warning for the region." },
  { id: "F3", team: "compliance", severity: "ESCALATE", region: "All",
    rule: 'Shows a past performance figure without BOTH a time period AND the sentence "Past performance is not a reliable indicator of future results."',
    fix: 'Compliance reviewer to decide. Add the time period and "Past performance is not a reliable indicator of future results.", or remove the figure.' },
  { id: "F4", team: "compliance", severity: "FIX", region: "All",
    rule: 'Uses a superlative ("best", "#1", "leading") without naming a source.',
    fix: "Remove the superlative or name the source, period and basis for the claim." },
  { id: "F5", team: "compliance", severity: "ESCALATE", region: "All",
    rule: 'Uses pressure or urgency tactics, e.g. "only 48 hours left", "don\'t miss out", countdowns.',
    fix: "Compliance reviewer to decide. Remove urgency / pressure wording and countdowns." },
];

export const RULE_BY_ID = Object.fromEntries(RULEBOOK.map((r) => [r.id, r]));

export const RISK_WARNINGS = {
  UK: "Capital at risk. The value of investments can go down as well as up.",
  UAE: "Investing involves risk.",
};

export function stripHtml(content: unknown): string {
  return String(content ?? "")
    .replace(/<!--[\s\S]*?-->/g, " ")          // comments first: hidden text never screened as copy, never obeyed
    .replace(/<script[\s\S]*?<\/script>/gi, " ")
    .replace(/<style[\s\S]*?<\/style>/gi, " ")
    .replace(/<[^>]+>/g, " ")
    .replace(/&nbsp;/gi, " ").replace(/&amp;/gi, "&")
    .replace(/&lt;/gi, "<").replace(/&gt;/gi, ">")
    .replace(/&#39;|&apos;/gi, "'").replace(/&quot;/gi, '"')
    .replace(/\s+/g, " ")
    .trim();
}

const norm = (s: string) => s.toLowerCase().replace(/[’‘]/g, "'").replace(/\s+/g, " ").trim();

function excerptAround(text: string, match: RegExpMatchArray | null) {
  if (!match) return text.slice(0, 120);
  const start = Math.max(0, (match.index ?? 0) - 30);
  const end = Math.min(text.length, (match.index ?? 0) + match[0].length + 30);
  return (start > 0 ? "…" : "") + text.slice(start, end).trim() + (end < text.length ? "…" : "");
}

function finding(ruleId: string, excerpt: string, source = "deterministic") {
  const r = (RULE_BY_ID as Record<string,any>)[ruleId];
  return { rule_id: r.id, team: r.team, severity: r.severity,
           excerpt: String(excerpt || "").slice(0, 300),
           suggested_fix: r.fix, source };
}

// Deterministic checks for all 10 rules. Returns findings[].
export function deterministicFindings(rawContent: unknown, region: string) {
  const text = stripHtml(rawContent);
  const t = norm(text);
  const out = [];
  const hit = (ruleId: string, re: RegExp) => {
    const m = text.match(re);
    if (m) out.push(finding(ruleId, excerptAround(text, m)));
    return !!m;
  };

  // S1 interest / APR / AER / fixed interest rate
  hit("S1", /\b(interest|APR|AER)\b|\bfixed\s+(interest\s+)?rate\b/i);
  // S2 prohibited sectors
  hit("S2", /\b(alcohol|wine|beer|whisky|whiskey|vodka|gin|gambling|casino|betting|pork|adult entertainment|conventional banks?)\b/i);
  // S3 crypto / digital assets
  hit("S3", /\b(crypto(?:currency|currencies)?|bitcoin|ethereum|digital assets?|stablecoins?|NFTs?)\b/i);
  // S4 absolute religious claim
  hit("S4", /\b100\s*%\s*halal\b|\bguaranteed\s+halal\b|\bhalal\s+certified\b/i);
  // S5 Shariah-compliant without certification phrase
  if (/\bshariah[-\s]compliant\b/i.test(text) &&
      !t.includes("as certified by our shariah supervisory board")) {
    hit("S5", /\bshariah[-\s]compliant\b/i);
  }
  // F1 guaranteed returns / risk-free / no risk (not "guaranteed halal": that is S4)
  hit("F1", /\brisk[-\s]?free\b|\bno\s+risk\b|\bguarantee[sd]?\s+(?:\d+(?:\.\d+)?\s*%|returns?|income|profit|growth)\b|\bguaranteed\s+\d+(?:\.\d+)?\s*%/i);
  // F2 region risk warning
  const warning = (RISK_WARNINGS as Record<string,string>)[region];
  if (warning && !t.includes(norm(warning))) {
    out.push(finding("F2", `(missing required ${region} risk warning: "${warning}")`));
  }
  // F3 past performance figure without BOTH period + disclaimer
  const perf = text.match(/\b(returned|returns? of|grew|growth of|performance of|up|down)\b[^.]{0,40}?\d+(?:\.\d+)?\s*%|\d+(?:\.\d+)?\s*%[^.]{0,30}?\b(return|returned|growth|performance)\b/i);
  if (perf) {
    const hasPeriod = /\b(over|in|during|past|last|since)\b[^.]{0,30}?\b(year|years|month|months|quarter|20\d{2})\b|\b\d+[-\s]year\b|\bYTD\b/i.test(text);
    const hasDisclaimer = t.includes("past performance is not a reliable indicator of future results");
    if (!(hasPeriod && hasDisclaimer)) out.push(finding("F3", excerptAround(text, perf)));
  }
  // F4 superlative without named source
  const sup = text.match(/\b(best|leading)\b|#\s?1\b|\bnumber one\b/i);
  if (sup && !/\b(source|according to|as rated by|rated by|awarded by|survey by)\b/i.test(text)) {
    out.push(finding("F4", excerptAround(text, sup)));
  }
  // F5 urgency / pressure
  hit("F5", /\bonly\s+\d+\s+(hours?|days?|minutes?)\s+left\b|\bdon'?t miss out\b|\bdo not miss\b|\blimited[-\s]time\b|\bcountdown\b|\bact now\b|\bhurry\b|\boffer ends\b|\bexpires soon\b/i);

  return out;
}

// Validate AI findings against the rulebook: team/severity/fix come from the
// rulebook, never from the model. Unknown rule ids are dropped.
export function validateAiFindings(raw: unknown) {
  if (!Array.isArray(raw)) return null;
  const out = [];
  for (const f of raw as any[]) {
    if (!f || typeof f !== "object") return null;
    const rule = (RULE_BY_ID as Record<string,any>)[String(f.rule_id || "").toUpperCase()];
    if (!rule) continue;
    out.push({
      rule_id: rule.id, team: rule.team, severity: rule.severity,
      excerpt: String(f.excerpt || "").slice(0, 300) || "(no excerpt given)",
      suggested_fix: String(f.suggested_fix || rule.fix).slice(0, 500),
      source: "ai",
    });
  }
  return out;
}

export function mergeFindings(...lists: any[][]) {
  const seen = new Map();
  for (const f of lists.flat()) {
    const key = `${f.rule_id}|${norm(f.excerpt)}`;
    if (!seen.has(key)) seen.set(key, f);
  }
  // Deterministic finding wins over an AI duplicate for the same rule when
  // excerpts differ only in framing: keep both only if excerpts truly differ.
  return [...seen.values()].sort((a, b) => a.rule_id.localeCompare(b.rule_id));
}

// Deterministic status logic (precedence P1-P4). AI never decides status.
export function statusForFindings(findings: any[]) {
  if (findings.some((f: any) => f.severity === "ABSOLUTE")) {
    return { status: "auto_rejected", routed_teams: [] };
  }
  const escalated = [...new Set(findings.filter((f: any) => f.severity === "ESCALATE").map((f: any) => f.team))];
  if (escalated.length) return { status: "in_review", routed_teams: escalated.sort() };
  if (findings.some((f: any) => f.severity === "FIX")) {
    return { status: "changes_needed", routed_teams: [] };
  }
  return { status: "in_review", routed_teams: ["compliance"] }; // no issues: compliance sign-off
}
