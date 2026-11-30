Cut plans written by Claude acting as the editor inside a Claude Code session, following the
server's instructions (`SYSTEM_PROMPT` in `src/lib/cut-planner/planner.server.ts`) on the same
transcripts the API would see, without access to the answer keys. A free stand-in for API runs while
the prompt is being developed; confirm with a real run (`tools/benchmark/run-claude.ts`) before launch.
