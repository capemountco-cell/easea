# Editor improvement log

Newest last. Each entry: date, metric targeted, cause found, change, scores before → after
(Claude + rules, the app default: tuning / dev / held-out overall), merged or not. See
`docs/self-improve.md` for the procedure.

## 2026-11-30: acoustic retake detection (merged, PR #3)
- Target: retakes removed (held-out 74%).
- Cause: about 28% of false starts aren't clearly in the transcript (one word, misheard, unrecognized).
- Change: find false starts by sound (spectrum + DTW, scored against the rest of the recording);
  benchmark v4 re-speaks false starts so identical audio can't win.
- Scores: 88.6 / 93.2 / 92.3 → 92.1 / 96.7 / 97.6. Retakes 85/80/74% → 99/94/97%.
- Tried and dropped: snapping a cut past any word that straddles its start (lost a one-word false
  start); fixed by only snapping past a word that is mostly before the cut.

## 2026-11-30: surviving copy for retake cuts, voiced style timing, natural-repeat labels
- Target: real words kept on tuning (84%), style match.
- Cause: (1) Claude and the rules sometimes cut different copies of a repeated line, removing all
  of them; a retake cut with no surviving copy still removed its middle. (2) The style check
  counted silence inside stretched recognizer timings as pauses. (3) The tuning sources contain
  the speakers' own restarts, labeled as required content.
- Change: retake cuts are checked against what survives, last to first, and need most words said
  again; style judged on voiced words; earlier copies of real restarts labeled "repeat" (optional).
- Scores: overall unchanged 92.1 / 96.7 / 97.6; real words kept on tuning 84% → 85%; style match
  67 → 74 / 70 → 79 / 70 → 70. Claude-only retakes dipped (82 → 80% tuning), the hybrid didn't.
- Open problem: randomforum_vlog8-1 (33% kept) is mumbled speech the recognizer transcribes
  differently every pass, so repeat labels built from the source transcript miss its restarts.
  Idea: label natural repeats from the case's own transcript inside keep spans.
