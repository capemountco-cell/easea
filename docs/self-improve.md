# Self-improvement loop for the automatic editor

A scheduled cloud session runs this procedure every hour: it reads this file, makes one
measured improvement to the editor, and either merges it or records why not. Keep going until
every metric is at 100%; when one is maxed, move to the next weakest. The owner set the
standing rules below; follow them exactly. Anything not covered here, stop and report instead of
guessing.

## Goal

Every correctness metric at 99–100% on the benchmark, and the style match as high as possible,
without overfitting. Metrics and sets are described in `tools/benchmark/SOURCES.md` and
`apple/Packages/EaseaCore/Sources/EaseaCore/Benchmark.swift`.

| Set | Folder | Use |
|---|---|---|
| Tuning | `Benchmark/cases` | Diagnose and tune freely |
| Dev | `Benchmark/dev` | Diagnose and tune freely |
| Held-out | `Benchmark/holdout` | **Sealed.** Never open its truth files or per-case output. Read only the averages CI prints, and only to confirm a change you already decided on |

## One cycle

0. **Don't collide with another run.** If an open PR from an earlier run exists (head branch
   `claude/self-improve-*`), don't start a new change: finish that one (read its CI, then merge
   or close it by the rules below and log it), then stop. If its CI is still running, stop and
   leave it for the next hour's run.
1. **Start from the latest `main`.** Read `docs/improvement-log.md`: don't retry an idea it
   lists as failed unless you have a new reason, and say what the reason is.
2. **Get the current scores.** Download the newest `benchmark-results` artifact from the
   "Editing benchmark" workflow on `main` (`gh api repos/{owner}/{repo}/actions/...`), or push your
   branch and read the job summary. Swift may not be installed in the session; CI runs it.
3. **Pick the weakest metric** for the app's default editor ("Claude + rules"), then the
   on-device rules. Use the tuning and dev sets to find *why*: list the lost words, missed
   junk and odd cuts per case (`lostWords` and `edls` in the results JSON), and read the transcript
   around them. Write down the cause before changing code.
4. **Make one focused change** in `apple/Packages/EaseaCore` (engine) and, where it fits, the
   Python mirror in `tools/benchmark/`. Add or update a unit test that captures the cause.
5. **Measure.** Push to the session's branch and open a draft PR. The benchmark workflow runs
   `swift test` and scores all three sets. Accept the change only if:
   - tuning and dev overall both improve, or one improves and neither drops more than 0.3;
   - "Real words kept" doesn't drop on any set (cutting real content is the worst mistake);
   - unit tests pass and the iOS/Mac build (`ipa` job) is green.
   Then look at held-out averages once. If held-out drops by more than 1 point, don't merge:
   record it as a likely overfit.
6. **Merge or close.** The owner has given standing permission to merge editing PRs that meet
   the rules above (merge commit, never force-push, never rewrite pushed history). Otherwise
   close the PR with a short comment saying why.
7. **Log it.** Append one entry to `docs/improvement-log.md` (date, metric targeted, cause,
   change, before → after for all three sets, merged or not). Commit the log on the same branch
   before merging, or in a tiny follow-up PR if the change was closed.

## Hard rules

- **No paid API calls by default.** Saved Claude plans in `Benchmark/*plans/` are graded for
  free. Regenerate plans (`tools/benchmark/run-claude.ts --endpoint https://first-mark-canvas.lovable.app`)
  only when the server prompt in `src/lib/cut-planner/` changed, at most once a week, about
  $1–2 a run. Use `--only` to retry failures.
- **Prompt changes need publishing.** Lovable must publish the site before regenerated plans
  reflect a prompt change. The owner allows publishing for benchmark runs; say so in the PR.
- **Never weaken the measuring stick to raise a score.** Changing truth labels or the scorecard is
  allowed only to fix a demonstrable error in them, must be its own commit with the evidence in
  the message, and must report scores under both the old and new rules.
- **Never touch held-out truth** or tune anything on held-out results.
- **No user-facing mention of AI or Claude** in the app's UI or notifications.
- **Follow `AGENTS.md`:** don't edit `supabase/migrations/`, generated files or secrets; keep
  `LOVABLE_API_KEY` out of browser code.
- **Don't download from YouTube or TikTok.** New benchmark material must be openly licensed
  (Internet Archive CC/public-domain), credited in `tools/benchmark/SOURCES.md`.
- One change per cycle. If nothing improved, a well-logged failed attempt is a good outcome.

## Refreshing the held-out set

Each held-out check leaks a little information. After about 10 merged changes (count in the
log), build a new held-out set from new openly licensed videos with `make_cases.py`, move the old
one into dev, and note it in the log.

## What the cycle should report

End with a short summary for the owner: what was tried, scores before → after on all three sets,
and whether it merged. If a new app build came out of a merged change, say which CI run has the
`Vidmate-ipa` and `Vidmate-dmg` artifacts.
