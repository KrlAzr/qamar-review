// Node test: deterministic screening of the 6 brief samples.
// Run: node backend/test_samples.mjs
import { readFileSync } from "node:fs";
import { deterministicFindings, statusForFindings } from "./rules.mjs";

const samplePath = new URL(
  "../../goals/replace-resume-master-with-muse/hidden_files/wahed-2026-12-14/Wahed AI Automation Consultant - Sample Data.json",
  import.meta.url,
);
const { samples } = JSON.parse(readFileSync(samplePath, "utf8"));

const expected = {
  "SAMPLE-01": { rules: ["F2", "S5"], status: "changes_needed", routed: [] },
  "SAMPLE-02": { rules: ["F1", "S4"], status: "auto_rejected", routed: [] },
  "SAMPLE-03": { rules: ["S3"], status: "in_review", routed: ["shariah"] },
  "SAMPLE-04": { rules: ["F3", "F4", "F5"], status: "in_review", routed: ["compliance"] },
  "SAMPLE-05": { rules: ["S1"], status: "auto_rejected", routed: [] },
  "SAMPLE-06": { rules: [], status: "in_review", routed: ["compliance"] },
};

let failures = 0;
for (const s of samples) {
  const findings = deterministicFindings(s.content, s.region);
  const { status, routed_teams } = statusForFindings(findings);
  const rules = findings.map((f) => f.rule_id).sort();
  const exp = expected[s.id];
  const ok = JSON.stringify(rules) === JSON.stringify([...exp.rules].sort())
    && status === exp.status
    && JSON.stringify(routed_teams) === JSON.stringify(exp.routed);
  if (!ok) failures++;
  console.log(`${ok ? "PASS" : "FAIL"} ${s.id} (${s.region}) rules=[${rules.join(",")}] ` +
    `status=${status} routed=[${routed_teams.join(",")}]` +
    (ok ? "" : `  expected rules=[${exp.rules}] status=${exp.status} routed=[${exp.routed}]`));
  for (const f of findings) {
    console.log(`     ${f.rule_id} ${f.severity}/${f.team}: ${f.excerpt}`);
  }
}
console.log(failures ? `\n${failures} FAILURE(S)` : "\nAll 6 samples pass.");
process.exit(failures ? 1 : 0);
