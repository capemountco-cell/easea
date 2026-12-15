import { describe, expect, it } from "vitest";
import type Anthropic from "@anthropic-ai/sdk";
import {
  buildUserPrompt,
  renderTranscript,
  sanitizePlan,
  type PlanRequest,
} from "./planner.server";
import { handleCutPlan } from "./handler.server";

function words(script: string, t0 = 0): PlanRequest["sources"][number]["words"] {
  let t = t0;
  return script.split(" ").flatMap((token) => {
    if (token === "|") {
      t += 1.5;
      return [];
    }
    const w = { t: token, s: t, e: t + 0.3 };
    t += 0.4;
    return [w];
  });
}

const request: PlanRequest = {
  sources: [
    { duration: 8, words: words("hey guys today I | hey guys today I want to show you this") },
  ],
  pace: "natural",
  removeFillers: true,
  removeRetakes: true,
};

describe("renderTranscript", () => {
  it("numbers words and marks pauses", () => {
    const text = renderTranscript(request);
    expect(text).toContain("=== Clip 0 (8.0s) ===");
    expect(text).toContain("[0.0s] 0:hey 1:guys 2:today 3:I");
    expect(text).toMatch(/\[3\.\ds \+1\.\ds pause\] 4:hey 5:guys/);
  });

  it("reflects preferences in the prompt", () => {
    const prompt = buildUserPrompt({ ...request, removeFillers: false, pace: "tight" });
    expect(prompt).toContain("Pace: tight");
    expect(prompt).toContain("Keep filler words");
  });
});

describe("sanitizePlan", () => {
  it("clamps, merges and drops bad ranges", () => {
    const plan = sanitizePlan(
      {
        cuts: [
          { source: 0, first_word: 2, last_word: 3, reason: "retake" },
          { source: 0, first_word: 0, last_word: 1, reason: "retake" },
          { source: 0, first_word: 50, last_word: 60, reason: "filler" },
          { source: 3, first_word: 0, last_word: 1, reason: "filler" },
        ],
        corrections: [
          { source: 0, word: 4, text: "Hey" },
          { source: 0, word: 99, text: "nope" },
        ],
        title: "Showing you this",
        summary: "Removed the first take.",
      },
      request,
    );
    // Adjacent retake ranges merge; ranges past the last word or in a missing clip are dropped.
    expect(plan.cuts).toEqual([{ source: 0, first_word: 0, last_word: 3, reason: "retake" }]);
    expect(plan.corrections).toEqual([{ source: 0, word: 4, text: "Hey" }]);
  });

  it("rejects a plan that removes everything", () => {
    expect(() =>
      sanitizePlan(
        {
          cuts: [{ source: 0, first_word: 0, last_word: 12, reason: "rambling" }],
          corrections: [],
          title: "",
          summary: "",
        },
        request,
      ),
    ).toThrow(/everything/);
  });
});

describe("handle", () => {
  const fakeClient = (reply: object, stop_reason = "end_turn") =>
    ({
      beta: {
        messages: {
          stream: () => ({
            finalMessage: async () => ({
              stop_reason,
              content: [{ type: "text", text: JSON.stringify(reply) }],
            }),
          }),
        },
      },
    }) as unknown as Anthropic;

  const post = (body: unknown, token?: string) =>
    new Request("https://x/v1/cut-plan", {
      method: "POST",
      headers: { "content-type": "application/json", ...(token ? { "x-easea-token": token } : {}) },
      body: JSON.stringify(body),
    });

  it("requires the app token when configured", async () => {
    const res = await handleCutPlan(
      post(request),
      { apiKey: "k", appToken: "secret" },
      fakeClient({}),
    );
    expect(res.status).toBe(401);
  });

  it("returns the sanitized plan", async () => {
    const reply = {
      cuts: [{ source: 0, first_word: 0, last_word: 3, reason: "retake" }],
      corrections: [],
      title: "Show you this",
      summary: "Kept the second take.",
    };
    const res = await handleCutPlan(
      post(request, "secret"),
      { apiKey: "k", appToken: "secret" },
      fakeClient(reply),
    );
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual(reply);
  });

  it("maps a refusal to 422", async () => {
    const res = await handleCutPlan(
      post(request),
      { apiKey: "k", appToken: undefined },
      fakeClient({}, "refusal"),
    );
    expect(res.status).toBe(422);
  });

  it("reports a missing API key as unavailable", async () => {
    const res = await handleCutPlan(post(request), { apiKey: undefined, appToken: undefined });
    expect(res.status).toBe(503);
  });

  it("rejects malformed requests", async () => {
    const res = await handleCutPlan(post({ sources: [] }), { apiKey: "k", appToken: undefined });
    expect(res.status).toBe(400);
  });

  describe("with GPT-6.3 Astra", () => {
    const reply = {
      cuts: [{ source: 0, first_word: 0, last_word: 3, reason: "retake" }],
      corrections: [],
      title: "Show you this",
      summary: "Kept the second take.",
    };
    const fakeFetch = (body: object, status = 200) => {
      const calls: { url: string; init: RequestInit }[] = [];
      const fn = (async (url: string, init: RequestInit) => {
        calls.push({ url, init });
        return new Response(JSON.stringify(body), { status });
      }) as unknown as typeof fetch;
      return { fn, calls };
    };
    const ok = (text: string) => ({
      status: "completed",
      output: [
        { type: "reasoning", content: [] },
        { type: "message", content: [{ type: "output_text", text }] },
      ],
    });

    it("uses OpenAI when its key is set and sends a strict schema", async () => {
      const { fn, calls } = fakeFetch(ok(JSON.stringify(reply)));
      const res = await handleCutPlan(
        post(request),
        { apiKey: "a", openaiKey: "o", appToken: undefined },
        undefined,
        fn,
      );
      expect(res.status).toBe(200);
      expect(await res.json()).toEqual(reply);
      const call = calls[0]!;
      expect(call.url).toBe("https://api.openai.com/v1/responses");
      const sent = JSON.parse(String(call.init.body));
      expect(sent.model).toBe("gpt-6.3-astra");
      expect(sent.text.format).toMatchObject({ type: "json_schema", strict: true });
      expect((call.init.headers as Record<string, string>)["authorization"]).toBe("Bearer o");
    });

    it("maps a refusal to 422", async () => {
      const { fn } = fakeFetch({
        status: "completed",
        output: [{ type: "message", content: [{ type: "refusal", refusal: "no" }] }],
      });
      const res = await handleCutPlan(
        post(request),
        { apiKey: undefined, openaiKey: "o", appToken: undefined },
        undefined,
        fn,
      );
      expect(res.status).toBe(422);
    });

    it("maps a truncated reply to 413", async () => {
      const { fn } = fakeFetch({
        status: "incomplete",
        incomplete_details: { reason: "max_output_tokens" },
        output: [],
      });
      const res = await handleCutPlan(
        post(request),
        { apiKey: undefined, openaiKey: "o", appToken: undefined },
        undefined,
        fn,
      );
      expect(res.status).toBe(413);
    });

    it("maps rate limits to 429", async () => {
      const { fn } = fakeFetch({ error: { message: "slow down" } }, 429);
      const res = await handleCutPlan(
        post(request),
        { apiKey: undefined, openaiKey: "o", appToken: undefined },
        undefined,
        fn,
      );
      expect(res.status).toBe(429);
    });

    it("can be forced off with EDITOR_PROVIDER=anthropic", async () => {
      const { fn, calls } = fakeFetch(ok("{}"));
      const res = await handleCutPlan(
        post(request),
        { apiKey: undefined, openaiKey: "o", provider: "anthropic", appToken: undefined },
        undefined,
        fn,
      );
      expect(res.status).toBe(503);
      expect(calls).toHaveLength(0);
    });
  });
});
