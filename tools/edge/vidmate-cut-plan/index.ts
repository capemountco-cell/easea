// vidmate-cut-plan: the app's cut editor, run on GPT-6.3 Astra with the project's OPENAI_API_KEY.
// Same request and reply as the web app's POST /api/cut-plan; any sub-path is accepted, so the app
// can use https://<project>.supabase.co/functions/v1/vidmate-cut-plan as its planner base URL.
// Built from src/lib/cut-planner by tools/edge/build.sh; don't edit the copies by hand.
import { OpenAIError, planCutOpenAI } from "./openai-planner.ts";
import { PlanError, PlanRequestSchema } from "./planner.ts";

// The app's public (publishable) key: the same light gate the rest of Vidmate's cloud uses.
const APP_KEY = "sb_publishable_2DraoIRP7pOVEWa6syJeFQ_iA6qyw5M";
const MAX_BODY_BYTES = 3_000_000;

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });
}

Deno.serve(async (request: Request) => {
  if (request.method !== "POST") return json({ error: "Method not allowed" }, 405);
  if (request.headers.get("apikey") !== APP_KEY) return json({ error: "Unauthorized" }, 401);
  if (Number(request.headers.get("content-length") ?? 0) > MAX_BODY_BYTES) {
    return json({ error: "Transcript too large" }, 413);
  }
  let body: unknown;
  try {
    body = await request.json();
  } catch {
    return json({ error: "Body must be JSON" }, 400);
  }
  const parsed = PlanRequestSchema.safeParse(body);
  if (!parsed.success) return json({ error: "Invalid request" }, 400);

  const key = Deno.env.get("OPENAI_API_KEY");
  if (!key) return json({ error: "Editor unavailable" }, 503);
  try {
    return json(await planCutOpenAI(key, parsed.data));
  } catch (error) {
    if (error instanceof PlanError) return json({ error: error.message }, error.status);
    if (error instanceof OpenAIError) {
      console.error(`OpenAI API error ${error.status}: ${error.message}`);
      if (error.status === 429) return json({ error: "Busy, try again shortly" }, 429);
      return json({ error: "Editor unavailable" }, error.status === 401 || error.status === 403 ? 503 : 502);
    }
    console.error(error);
    return json({ error: "Editor failed" }, 500);
  }
});
