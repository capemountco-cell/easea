import {
  buildUserPrompt,
  PLAN_JSON_SCHEMA,
  PlanError,
  sanitizePlan,
  SYSTEM_PROMPT,
  type CutPlan,
  type PlanRequest,
} from "./planner.server";

/** OpenAI's latest model (https://developers.openai.com/api/docs/guides/latest-model). */
export const OPENAI_MODEL = "gpt-6.3-astra";
const RESPONSES_URL = "https://api.openai.com/v1/responses";

/** An HTTP error from the OpenAI API, so the handler can map rate limits and bad keys. */
export class OpenAIError extends Error {
  constructor(
    message: string,
    readonly status: number,
  ) {
    super(message);
  }
}

interface ResponsesReply {
  status?: string;
  incomplete_details?: { reason?: string } | null;
  error?: { message?: string } | null;
  output?: {
    type: string;
    content?: { type: string; text?: string; refusal?: string }[];
  }[];
}

/** The request body sent to the Responses API (exported for tests and the benchmark dry run). */
export function openAIRequestBody(req: PlanRequest) {
  return {
    model: OPENAI_MODEL,
    instructions: SYSTEM_PROMPT,
    input: buildUserPrompt(req),
    reasoning: { effort: "medium" },
    max_output_tokens: 64000,
    store: false,
    text: {
      format: { type: "json_schema", name: "cut_plan", strict: true, schema: PLAN_JSON_SCHEMA },
    },
  };
}

/** Asks GPT-6.3 Astra for the edit, with the same prompt, schema and checks as the Claude path. */
export async function planCutOpenAI(
  apiKey: string,
  req: PlanRequest,
  fetcher: typeof fetch = fetch,
): Promise<CutPlan> {
  const res = await fetcher(RESPONSES_URL, {
    method: "POST",
    headers: { "content-type": "application/json", authorization: `Bearer ${apiKey}` },
    body: JSON.stringify(openAIRequestBody(req)),
  });
  if (!res.ok) {
    let detail = "";
    try {
      detail = ((await res.json()) as ResponsesReply).error?.message ?? "";
    } catch {
      // Body wasn't JSON; the status is enough.
    }
    throw new OpenAIError(detail || `HTTP ${res.status}`, res.status);
  }
  const reply = (await res.json()) as ResponsesReply;

  const parts = (reply.output ?? [])
    .filter((item) => item.type === "message")
    .flatMap((item) => item.content ?? []);
  if (parts.some((p) => p.type === "refusal")) {
    throw new PlanError("The editor declined this video.", 422);
  }
  if (reply.status === "incomplete") {
    if (reply.incomplete_details?.reason === "content_filter") {
      throw new PlanError("The editor declined this video.", 422);
    }
    throw new PlanError("This video is too long to edit in one pass.", 413);
  }
  if (reply.status === "failed") {
    throw new OpenAIError(reply.error?.message ?? "Response failed", 502);
  }
  const text = parts
    .filter((p) => p.type === "output_text")
    .map((p) => p.text ?? "")
    .join("");
  let json: unknown;
  try {
    json = JSON.parse(text);
  } catch {
    throw new PlanError("The editor returned an unreadable reply.", 502);
  }
  return sanitizePlan(json, req);
}
