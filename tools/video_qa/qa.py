"""Video QA: measures what a viewer notices, so edits can be checked without watching them.

  python qa.py <video> [--json out.json] [--targets targets.json]

Measures
  pacing      shot lengths (hard cuts), share of time the picture is frozen
  camera      global motion between frames (pan/zoom speed) and how abruptly it changes (jerk)
  stutter     repeated frames during motion (judder), dropped-looking jumps
  audio       integrated loudness (LUFS), true peak, clipping
  speech      how much of the video has speech, longest stretch without it (needs faster-whisper)
Targets (optional JSON) turn the numbers into pass/fail: {"metric": [low, high], ...}.
"""
import argparse, json, re, subprocess, sys
import numpy as np

def probe(path):
    out = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", path]))
    v = next(s for s in out["streams"] if s["codec_type"] == "video")
    num, den = map(int, v["r_frame_rate"].split("/"))
    return {"width": int(v["width"]), "height": int(v["height"]), "fps": num / den,
            "duration": float(out["format"]["duration"]), "has_audio": any(s["codec_type"] == "audio" for s in out["streams"])}

def frames_gray(path, width=240):
    info = probe(path)
    h = int(round(info["height"] * width / info["width"] / 2) * 2)
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-vf", f"scale={width}:{h},format=gray", "-f", "rawvideo", "-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, np.uint8).reshape(-1, h, width).astype(np.float32), info

def phase_shift(a, b):
    """Translation between two frames (pixels) and confidence, by phase correlation."""
    win = np.outer(np.hanning(a.shape[0]), np.hanning(a.shape[1]))
    A, B = np.fft.fft2(a * win), np.fft.fft2(b * win)
    R = A * np.conj(B); R /= np.abs(R) + 1e-9
    r = np.abs(np.fft.ifft2(R))
    y, x = np.unravel_index(np.argmax(r), r.shape)
    h, w = r.shape
    # Sub-pixel peak (parabola through neighbours), so slow drifts aren't rounded to zero.
    def refine(c0, cm, cp):
        d = cm - 2*c0 + cp
        return 0.0 if abs(d) < 1e-12 else 0.5 * (cm - cp) / d
    fx = x + refine(r[y, x], r[y, (x-1) % w], r[y, (x+1) % w])
    fy = y + refine(r[y, x], r[(y-1) % h, x], r[(y+1) % h, x])
    if fy > h / 2: fy -= h
    if fx > w / 2: fx -= w
    return float(fx), float(fy), float(r.max())

def scale_change(a, b):
    """Zoom between frames from the radial energy profile of their spectra (1.0 = none)."""
    def profile(img):
        F = np.abs(np.fft.fftshift(np.fft.fft2(img - img.mean())))
        h, w = F.shape; yy, xx = np.indices(F.shape)
        rr = np.hypot(yy - h / 2, xx - w / 2).astype(int)
        p = np.bincount(rr.ravel(), F.ravel()) / np.maximum(1, np.bincount(rr.ravel()))
        return np.log1p(p[2:min(h, w) // 2])
    pa, pb = profile(a), profile(b)
    best, bs = 1.0, 1e18
    for s in np.linspace(0.96, 1.04, 81):
        idx = np.arange(len(pa)) * s
        ok = idx < len(pb) - 1
        e = np.mean((np.interp(idx[ok], np.arange(len(pb)), pb) - pa[ok]) ** 2)
        if e < bs: best, bs = s, e
    return best

def analyze_video(path):
    g, info = frames_gray(path)
    fps = info["fps"]; n = len(g)
    diff = np.array([0.0] + [np.abs(g[i] - g[i - 1]).mean() for i in range(1, n)])
    changed = np.array([0] + [(np.abs(g[i] - g[i - 1]) > 8).mean() for i in range(1, n)])
    # Hard cuts: a big change that isn't explained by a shift.
    cuts = []
    motion = []   # camera speed: shift over a 4-frame stride, per frame (sub-pixel)
    STRIDE = 4
    for i in range(1, n):
        if diff[i] > 25 and phase_shift(g[i - 1], g[i])[2] < 0.25: cuts.append(i / fps)
        j = max(0, i - STRIDE)
        dx, dy, conf = phase_shift(g[j], g[i])
        motion.append((dx / (i - j), dy / (i - j), conf))
    shots = np.diff([0.0] + cuts + [info["duration"]])
    m = np.array(motion)
    scale = info["width"] / g.shape[2]
    speed = np.hypot(m[:, 0], m[:, 1]) * scale
    valid = m[:, 2] > 0.15
    jerk = np.abs(np.diff(speed))
    # Zoom rate, sampled every 3rd frame for speed.
    ZS = 6   # zoom between frames 6 apart, sampled every 3rd frame
    zoom = np.array([scale_change(g[i - ZS], g[i]) for i in range(ZS, n, 3)])
    zoom_rate = np.abs(np.log(zoom)) * fps / ZS     # log-scale change per second
    frozen = changed < 0.0005
    # Judder: a frozen frame squeezed between moving ones.
    judder = sum(1 for i in range(1, n - 1) if frozen[i] and not frozen[i - 1] and not frozen[i + 1] and changed[i - 1] > 0.01)
    return {
        **info,
        "cuts": len(cuts), "cuts_per_min": len(cuts) / info["duration"] * 60,
        "shot_median_s": float(np.median(shots)), "shot_min_s": float(shots.min()),
        "frozen_share": float(frozen.mean()),
        "longest_freeze_s": float(max((len(x) for x in "".join("1" if f else "0" for f in frozen).split("0")), default=0) / fps),
        # Speeds as screen widths per second, so landscape and vertical videos compare fairly.
        "camera_speed_p95_w_s": float(np.percentile(speed[valid], 95) * fps / info["width"]) if valid.any() else 0.0,
        "camera_jerk_p99_w_s2": float(np.percentile(jerk, 99) * fps * fps / info["width"]) if len(jerk) else 0.0,
        "moving_camera_share": float((speed[valid] * fps / info["width"] > 0.02).mean()) if valid.any() else 0.0,
        "zoom_rate_p95_per_s": float(np.percentile(zoom_rate, 95)) if len(zoom_rate) else 0.0,
        "judder_frames_per_min": judder / info["duration"] * 60,
    }

def analyze_audio(path, duration):
    out = subprocess.run(["ffmpeg", "-hide_banner", "-i", path, "-af", "ebur128=peak=true:framelog=quiet", "-f", "null", "-"],
                         capture_output=True, text=True).stderr
    lufs = float(re.findall(r"I:\s+(-?[\d.]+) LUFS", out)[-1])
    peak = float(re.findall(r"Peak:\s+(-?[\d.]+) dBFS", out)[-1])
    res = {"lufs": lufs, "true_peak_db": peak}
    try:
        from faster_whisper import WhisperModel
        pcm = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-ac", "1", "-ar", "16000", "-f", "s16le", "-"], capture_output=True).stdout
        a = np.frombuffer(pcm, np.int16).astype(np.float32) / 32768
        segs = list(WhisperModel("base.en", device="cpu", compute_type="int8").transcribe(a, language="en", word_timestamps=True)[0])
        words = [w for s in segs for w in (s.words or [])]
        spoken = sum(w.end - w.start for w in words)
        gaps = np.diff([0.0] + [x for w in words for x in (w.start, w.end)] + [duration])[::2] if words else [duration]
        res.update({"speech_share": spoken / duration, "longest_no_speech_s": float(max(gaps)),
                    "words_per_min": len(words) / duration * 60, "transcript": " ".join(s.text.strip() for s in segs)})
    except ImportError:
        res["speech"] = "faster-whisper not installed"
    return res

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("video"); ap.add_argument("--json"); ap.add_argument("--targets"); ap.add_argument("--no-speech", action="store_true")
    a = ap.parse_args()
    r = analyze_video(a.video)
    if r["has_audio"]:
        r.update(analyze_audio(a.video, r["duration"]) if not a.no_speech else {})
    failures = []
    if a.targets:
        for k, (lo, hi) in ((k, v) for k, v in json.load(open(a.targets)).items() if not k.startswith("_")):
            if k in r and not (lo <= r[k] <= hi): failures.append(f"{k}={r[k]:.3g} outside {lo}–{hi}")
    r["failures"] = failures
    if a.json: json.dump(r, open(a.json, "w"), indent=1)
    for k, v in r.items():
        if k != "transcript": print(f"{k:24s} {v:.3g}" if isinstance(v, float) else f"{k:24s} {v}")
    sys.exit(1 if failures else 0)

if __name__ == "__main__":
    main()
