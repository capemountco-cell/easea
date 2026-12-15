// Runs the Claude editor over the benchmark cases and saves each cut plan.
//
// Uses the server's own planner (src/lib/cut-planner/planner.server.ts), so the benchmark
// grades exactly the prompt, model and settings the app uses. The Swift scorecard
// (`swift run easea-bench`) then applies each plan with the app's engine and grades it.
//
//   ANTHROPIC_API_KEY=... bun tools/benchmark/run-claude.ts <cases dir> <plans out dir>
//   bun tools/benchmark/run-claude.ts <cases dir> <plans out dir> --endpoint https://your-app.lovable.app
//   bun tools/benchmark/run-claude.ts <cases dir> <plans out dir> --dry-run    (prints one prompt, no API call)
//   ... --only case-1,case-2                                                 (just these cases)
//   OPENAI_API_KEY=... bun tools/benchmark/run-claude.ts <cases> <plans> --provider openai   (GPT-6.3 Astra)
import Anthropic from "@anthropic-ai/sdk";
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import {
  buildUserPrompt,
  MODEL,
  planCut,
  type PlanRequest,
} from "../../src/lib/cut-planner/planner.server";
import { OPENAI_MODEL, planCutOpenAI } from "../../src/lib/cut-planner/openai-planner.server";

interface CaseFile {
  duration: number;
  words: { text: string; start: number; end: number }[];
}

const [casesDir, plansDir, ...flags] = process.argv.slice(2);
if (!casesDir || !plansDir) {
  console.error("usage: run-claude.ts <cases dir> <plans out dir> [--endpoint URL] [--dry-run]");
  process.exit(2);
}
const endpointIndex = flags.indexOf("--endpoint");
const endpoint = endpointIndex >= 0 ? flags[endpointIndex + 1] : undefined;
const dryRun = flags.includes("--dry-run");
const providerIndex = flags.indexOf("--provider");
const useOpenAI = providerIndex >= 0 && flags[providerIndex + 1] === "openai";
// --only a,b: just these cases (e.g. to retry failures without paying for the rest again).
const onlyIndex = flags.indexOf("--only");
const only = onlyIndex >= 0 ? new Set(flags[onlyIndex + 1].split(",")) : undefined;

const names = readdirSync(casesDir)
  .filter((f) => f.endsWith(".json") && !f.endsWith(".truth.json"))
  .map((f) => f.replace(/\.json$/, ""))
  .filter((n) => !only || only.has(n))
  .sort();

function toRequest(c: CaseFile): PlanRequest {
  return {
    sources: [
      {
        duration: c.duration,
        words: c.words.map((w) => ({ t: w.text.slice(0, 64), s: w.start, e: w.end })),
      },
    ],
    pace: "natural",
    removeFillers: true,
    removeRetakes: true,
  };
}

async function viaEndpoint(req: PlanRequest): Promise<unknown> {
  const res = await fetch(new URL("/api/cut-plan", endpoint).toString(), {
    method: "POST",
    headers: {
      "content-type": "application/json",
      ...(process.env.EASEA_APP_TOKEN ? { "x-easea-token": process.env.EASEA_APP_TOKEN } : {}),
    },
    body: JSON.stringify(req),
  });
  const body = await res.json();
  if (!res.ok) throw new Error(`HTTP ${res.status}: ${JSON.stringify(body)}`);
  return body;
}

if (dryRun) {
  const first = names[0];
  if (!first) throw new Error(`No cases in ${casesDir}`);
  const c = JSON.parse(readFileSync(join(casesDir, `${first}.json`), "utf8")) as CaseFile;
  console.log(
    `# ${first} (model ${useOpenAI ? OPENAI_MODEL : MODEL})\n\n${buildUserPrompt(toRequest(c))}`,
  );
  process.exit(0);
}

mkdirSync(plansDir, { recursive: true });
const client = endpoint || useOpenAI ? undefined : new Anthropic();
const openaiKey = process.env.OPENAI_API_KEY;
if (useOpenAI && !endpoint && !openaiKey)
  throw new Error("Set OPENAI_API_KEY for --provider openai");
let failures = 0;

// A few at a time: fast, without tripping rate limits.
const queue = [...names];
async function worker() {
  for (let name = queue.shift(); name; name = queue.shift()) {
    const c = JSON.parse(readFileSync(join(casesDir, `${name}.json`), "utf8")) as CaseFile;
    const started = Date.now();
    try {
      const plan = endpoint
        ? await viaEndpoint(toRequest(c))
        : useOpenAI
          ? await planCutOpenAI(openaiKey!, toRequest(c))
          : await planCut(client!, toRequest(c));
      writeFileSync(join(plansDir, `${name}.plan.json`), JSON.stringify(plan, null, 1));
      const cuts = (plan as { cuts?: unknown[] }).cuts?.length ?? 0;
      console.log(`${name}: ${cuts} cuts in ${((Date.now() - started) / 1000).toFixed(1)}s`);
    } catch (error) {
      failures++;
      console.error(`${name}: FAILED ${error instanceof Error ? error.message : String(error)}`);
    }
  }
}
await Promise.all([worker(), worker(), worker()]);
console.log(`${names.length - failures}/${names.length} plans written to ${plansDir}`);
if (failures > 0) process.exit(1);
