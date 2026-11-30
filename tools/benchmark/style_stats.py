"""Measures the editing style of finished videos, to set targets for Easea's editor.

Point it at folders of reference videos you have the right to use, one folder per content
type (for example references/product-demo/, references/story/). For each video it measures
pacing, pauses, the hook and cut rhythm; for each folder it writes target ranges
(25th to 75th percentile) that the benchmark grades Easea's edits against.

Usage:
  python style_stats.py <references dir> <targets out dir> [--min-wpm 100] [--max-seconds 180]

Videos with fewer words per minute than --min-wpm (music-only ads, b-roll) are measured
but left out of the targets, since they say nothing about speech pacing.

Writes:
  <targets out dir>/<type>.json         targets for that content type
  <targets out dir>/<type>.videos.json  the per-video measurements behind them

Needs: ffmpeg, numpy, faster-whisper.
"""
import json, re, subprocess, sys, pathlib, statistics
import numpy as np

VIDEO_EXT = {".mp4", ".mov", ".m4v", ".webm", ".mkv"}
RATE = 16_000
FILLERS = {"um", "uh", "umm", "uhh", "uhm", "hmm", "er", "ah", "erm"}


MAX_SECONDS = None  # set by --max-seconds: measure only the opening of long videos


def audio_samples(path):
    limit = ["-t", str(MAX_SECONDS)] if MAX_SECONDS else []
    raw = subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", *limit, "-i", str(path), "-vn", "-ac", "1",
                          "-ar", str(RATE), "-f", "s16le", "-"], capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0


def visual_cuts(path, threshold=0.25):
    """Times of hard visual changes (cuts, jump cuts, punch-ins), from ffmpeg scene detection."""
    limit = ["-t", str(MAX_SECONDS)] if MAX_SECONDS else []
    out = subprocess.run(["ffmpeg", "-nostdin", *limit, "-i", str(path), "-an", "-vf",
                          f"select='gt(scene,{threshold})',showinfo", "-f", "null", "-"],
                         capture_output=True, text=True).stderr
    return [float(m) for m in re.findall(r"pts_time:([0-9.]+)", out)]


def measure(path, model):
    samples = audio_samples(path)
    duration = len(samples) / RATE
    segs, _ = model.transcribe(samples, language="en", word_timestamps=True, vad_filter=False,
                               initial_prompt="Umm, so, uh, I was like, you know, uh, gonna, um, hmm.")
    words = [(w.word.strip(), w.start, w.end) for s in segs for w in (s.words or []) if w.word.strip()]
    cuts = visual_cuts(path)
    gaps = [b[1] - a[2] for a, b in zip(words, words[1:])]
    minutes = max(duration, 1e-6) / 60
    shots = [b - a for a, b in zip([0.0] + cuts, cuts + [duration]) if b - a > 0.05]
    return {
        "file": path.name,
        "durationSec": round(duration, 2),
        "wordsPerMinute": round(len(words) / minutes, 1),
        "cutsPerMinute": round(len(cuts) / minutes, 1),
        "avgShotSec": round(statistics.mean(shots), 2) if shots else round(duration, 2),
        "firstWordSec": round(words[0][1], 2) if words else None,
        "pauseP90Sec": round(float(np.percentile(gaps, 90)), 2) if gaps else 0.0,
        "longestPauseSec": round(max(gaps), 2) if gaps else 0.0,
        "pausesOver0_5PerMinute": round(sum(g > 0.5 for g in gaps) / minutes, 2),
        "fillersPerMinute": round(sum(w[0].lower().strip(",.?!") in FILLERS for w in words) / minutes, 2),
    }


def targets(rows):
    keys = [k for k in rows[0] if k != "file" and all(isinstance(r.get(k), (int, float)) for r in rows)]
    out = {}
    for k in keys:
        vals = sorted(r[k] for r in rows)
        out[k] = {"low": round(float(np.percentile(vals, 25)), 2), "high": round(float(np.percentile(vals, 75)), 2),
                  "median": round(float(np.median(vals)), 2)}
    return out


def main():
    refs, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    min_wpm = float(sys.argv[sys.argv.index("--min-wpm") + 1]) if "--min-wpm" in sys.argv else 100.0
    global MAX_SECONDS
    if "--max-seconds" in sys.argv:
        MAX_SECONDS = float(sys.argv[sys.argv.index("--max-seconds") + 1])
    out.mkdir(parents=True, exist_ok=True)
    from faster_whisper import WhisperModel
    model = WhisperModel("base.en", device="cpu", compute_type="int8")
    folders = [d for d in sorted(refs.iterdir()) if d.is_dir()] or [refs]
    for folder in folders:
        videos = [p for p in sorted(folder.iterdir()) if p.suffix.lower() in VIDEO_EXT]
        if not videos:
            continue
        rows = []
        for v in videos:
            row = measure(v, model)
            rows.append(row)
            print(f"[{folder.name}] {v.name}: {row['wordsPerMinute']} wpm, {row['cutsPerMinute']} cuts/min, "
                  f"first word {row['firstWordSec']}s, longest pause {row['longestPauseSec']}s", flush=True)
        name = folder.name
        (out / f"{name}.videos.json").write_text(json.dumps(rows, indent=1))
        speech = [r for r in rows if r["wordsPerMinute"] >= min_wpm]
        if not speech:
            print(f"[{name}] no speech-led videos (>= {min_wpm:.0f} wpm); no targets written")
            continue
        (out / f"{name}.json").write_text(json.dumps({"contentType": name, "videoCount": len(speech),
                                                      "excludedLowSpeech": len(rows) - len(speech),
                                                      "targets": targets(speech)}, indent=1))
        print(f"[{name}] targets from {len(speech)} speech-led videos ({len(rows) - len(speech)} left out) -> {out / (name + '.json')}")


if __name__ == "__main__":
    main()
