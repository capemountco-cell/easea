#!/usr/bin/env bash
# Copies the planner into the edge function with Deno import specifiers.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; src="$here/../../src/lib/cut-planner"; out="$here/vidmate-cut-plan"
sed -e 's#^import Anthropic from "@anthropic-ai/sdk";#// Only the OpenAI path runs here; the Claude path just needs a type.\n// deno-lint-ignore no-explicit-any\ntype Anthropic = any;#' \
    -e 's#from "zod";#from "npm:zod@4";#' "$src/planner.server.ts" > "$out/planner.ts"
sed -e 's#from "./planner.server";#from "./planner.ts";#' "$src/openai-planner.server.ts" > "$out/openai-planner.ts"
