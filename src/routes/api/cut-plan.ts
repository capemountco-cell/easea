import { createFileRoute } from "@tanstack/react-router";
import { handleCutPlan, readPlannerEnv } from "@/lib/cut-planner/handler.server";

// Called by the Easea iOS/macOS app: on-device transcript in, the cut plan out (GPT-6.3 Astra when OPENAI_API_KEY is set, else Claude).
export const Route = createFileRoute("/api/cut-plan")({
  server: {
    handlers: {
      POST: ({ request }) => handleCutPlan(request, readPlannerEnv()),
    },
  },
});
