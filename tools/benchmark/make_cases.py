"""Builds benchmark cases with a known right answer.

Takes real, openly licensed speech (see SOURCES.md), makes it messy the way creators
film — false starts followed by a full retake, long dead air — then re-transcribes the
messy audio, exactly as the app would. Writes for each case:

  <case>.json        the app's SourceAnalysis: duration, words (with timings), loudness
  <case>.truth.json  which spans are good content and which are junk, by type

Usage: python make_cases.py <wav dir> <transcript dir> <out dir> [--truth-only]
Needs: numpy, faster-whisper (and ffmpeg to make the wavs, see README).
"""
import json, math, random, subprocess, sys, tempfile, wave, pathlib
import numpy as np
import features

RATE = 16_000
FILLERS = {"um", "uh", "umm", "uhh", "uhm", "hmm", "er", "ah", "erm"}


def norm(t):
    return t.lower().strip(",.?!;:\"'…-")


def load_wav(path):
    with wave.open(str(path)) as w:
        return np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768.0


def drop_silent_words(words, audio):
    """Speech recognizers sometimes "hear" words (often "um") in pure background noise.
    Drop any word whose loudest moment isn't clearly above the recording's noise floor."""
    frame = int(0.01 * RATE)
    db = 20 * np.log10(np.maximum(np.sqrt(np.convolve(audio ** 2, np.ones(frame) / frame, "same")), 1e-7))
    floor = float(np.percentile(db[::frame], 10))
    kept = []
    for w in words:
        a, b = int(w["start"] * RATE), max(int(w["end"] * RATE), int(w["start"] * RATE) + frame)
        if a < len(db) and float(db[a:b].max()) >= floor + 10:
            kept.append(w)
    return kept


def sentences(words):
    out, cur = [], []
    for w in words:
        cur.append(w)
        if w["text"].rstrip().endswith((".", "?", "!")):
            out.append(cur); cur = []
    if cur:
        out.append(cur)
    return [s for s in out if 4 <= len(s) <= 30]


def room_tone(audio, seconds, rng):
    """Background noise at the recording's own quiet level, so pauses sound real."""
    frame = int(0.05 * RATE)
    rms = [np.sqrt(np.mean(audio[i:i + frame] ** 2)) for i in range(0, len(audio) - frame, frame)]
    level = float(np.percentile(rms, 10)) if rms else 1e-4
    return (np.random.default_rng(rng.randint(0, 1 << 30)).standard_normal(int(seconds * RATE)) * level).astype(np.float32)


def fade(clip, ms=8):
    n = min(len(clip) // 2, int(RATE * ms / 1000))
    if n > 0:
        clip = clip.copy(); ramp = np.linspace(0, 1, n, dtype=np.float32)
        clip[:n] *= ramp; clip[-n:] *= ramp[::-1]
    return clip


def respeak(clip, voice):
    """A false start is said again, not copied: vary its speed (±15%), pitch (±1 semitone, same voice)
    and level (±3 dB), so retake detection can't rely on the two takes being identical audio."""
    if voice is None:
        return clip
    tempo, semitones, gain = voice.uniform(0.85, 1.15), voice.uniform(-1, 1), voice.uniform(-3, 3)
    with tempfile.TemporaryDirectory() as d:
        src, dst = pathlib.Path(d, "in.wav"), pathlib.Path(d, "out.wav")
        with wave.open(str(src), "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
            w.writeframes((np.clip(clip, -1, 1) * 32767).astype(np.int16).tobytes())
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(src), "-af",
                        f"rubberband=tempo={tempo:.4f}:pitch={2 ** (semitones / 12):.4f}:formant=preserved,volume={gain:.2f}dB",
                        "-ar", str(RATE), "-ac", "1", str(dst)], check=True)
        return fade(load_wav(dst))


def lcs(a, b):
    prev = [0] * (len(b) + 1)
    for x in a:
        cur = [0] * (len(b) + 1)
        for j, y in enumerate(b):
            cur[j + 1] = prev[j] + 1 if x == y else max(prev[j + 1], cur[j])
        prev = cur
    return prev[-1]


def natural_repeats(spoken):
    """Retakes the original speaker made ("I'm back to the - I'm back to the point", or a line said
    twice). Editing the earlier copy out is right, keeping it is acceptable: mark it "repeat", which
    the scorecard neither requires nor forbids. The last copy stays required content."""
    out = []
    def span(ws):
        return {"type": "repeat", "start": round(ws[0][1], 3), "end": round(ws[-1][2], 3)}
    for i, sent in enumerate(spoken):
        toks = [w for w in sent if w[0] and w[0] not in FILLERS]
        # A whole line said again in the next line or two.
        later = [w[0] for s2 in spoken[i + 1:i + 3] for w in s2 if w[0] and w[0] not in FILLERS]
        n = min(8, len(toks))
        if n >= 2 and later:
            a = [w[0] for w in toks[:n]]
            if a[0] in later[:2] and lcs(a, later[:n + 2]) / n >= 0.6:
                out.append(span(sent)); continue
        # A restart inside the line: the same 2+ words again a few words later.
        words = [w for w in sent if w[0]]
        k = [w[0] for w in words]
        marked_to = -1
        for size in (4, 3, 2):
            for x in range(len(k) - 2 * size + 1):
                if x <= marked_to:
                    continue
                for y in range(x + size, min(len(k) - size, x + size + 6) + 1):
                    between, after = k[x + size:y], k[y + size:y + size + (y - x - size)]
                    # A restart re-says the same thing: what came between the copies must be what follows
                    # the second copy. "part of the exchange, part of the smiles" is deliberate.
                    if k[x:x + size] == k[y:y + size] and (not between or between == after):
                        out.append(span(words[x:y])); marked_to = y - 1
                        break
    return out


def build_case(audio, words, rng, target_seconds=70, voice=None):
    sents = sentences(words)
    if len(sents) < 6:
        return None
    start = rng.randint(0, max(0, len(sents) - 8))
    pieces, truth_keep, junk, t = [], [], [], 0.0
    spoken = []  # kept sentences: (token, start, end) in the messy timeline

    def add(clip):
        nonlocal t
        pieces.append(clip); begin = t; t += len(clip) / RATE; return begin, t

    i = start
    while i < len(sents) and t < target_seconds:
        s = sents[i]
        s0 = max(0.0, s[0]["start"] - 0.06)
        nxt = sents[i + 1][0]["start"] if i + 1 < len(sents) else s[-1]["end"] + 0.4
        s1 = min(s[-1]["end"] + 0.12, (s[-1]["end"] + nxt) / 2)
        sentence = fade(audio[int(s0 * RATE):int(s1 * RATE)])

        roll = rng.random()
        if roll < 0.40 and len(s) >= 5:  # false start(s), then the full take
            for _ in range(2 if rng.random() < 0.25 else 1):
                k = max(2, int(len(s) * rng.uniform(0.3, 0.65)))
                cut = s[k - 1]["end"] + 0.03
                a, b = add(respeak(fade(audio[int(s0 * RATE):int(cut * RATE)]), voice))
                junk.append({"type": "retake", "start": round(a, 3), "end": round(b, 3)})
                a, b = add(room_tone(audio, rng.uniform(0.5, 1.2), rng))
                junk.append({"type": "pause", "start": round(a, 3), "end": round(b, 3)})
        elif roll < 0.60:  # long dead air before the line
            a, b = add(room_tone(audio, rng.uniform(1.5, 3.0), rng))
            junk.append({"type": "pause", "start": round(a, 3), "end": round(b, 3)})

        a, b = add(sentence)
        truth_keep.append([round(a, 3), round(b, 3)])
        spoken.append([(norm(w["text"]), a + w["start"] - s0, a + w["end"] - s0) for w in s])
        for w in s:  # fillers that were already in the real speech
            if norm(w["text"]) in FILLERS:
                junk.append({"type": "filler", "start": round(a + w["start"] - s0, 3), "end": round(a + w["end"] - s0, 3)})
        i += 1

    junk += natural_repeats(spoken)
    return np.concatenate(pieces), {"keep": truth_keep, "junk": junk}


def loudness(audio, frame=0.01):
    n = int(RATE * frame)
    return [round(20 * math.log10(max(math.sqrt(float(np.mean(audio[i:i + n] ** 2))), 1e-7)), 1)
            for i in range(0, len(audio), n)]


def main():
    wav_dir, transcript_dir, out = map(pathlib.Path, sys.argv[1:4])
    truth_only = "--truth-only" in sys.argv  # rewrite labels only; audio and transcripts must match
    out.mkdir(parents=True, exist_ok=True)
    from faster_whisper import WhisperModel
    model = WhisperModel("base.en", device="cpu", compute_type="int8")
    for wav in sorted(wav_dir.glob("*.wav")):
        audio = load_wav(wav)
        words = drop_silent_words(json.loads((transcript_dir / f"{wav.stem}.json").read_text())["words"], audio)
        for seed in (1, 2):
            rng = random.Random(f"{wav.stem}-{seed}")
            # Separate generator for how false starts are re-spoken, so case structure stays the same.
            voice = random.Random(f"{wav.stem}-{seed}-voice")
            built = build_case(audio, words, rng, voice=voice)
            if not built:
                continue
            messy, truth = built
            name = f"{wav.stem}-{seed}"
            if truth_only:
                existing = json.loads((out / f"{name}.json").read_text())
                assert abs(existing["duration"] - len(messy) / RATE) < 0.002, f"{name}: audio no longer matches"
                truth["source"] = wav.stem
                (out / f"{name}.truth.json").write_text(json.dumps(truth, indent=1))
                print(f"{name}: {sum(1 for j in truth['junk'] if j['type'] == 'repeat')} natural repeats", flush=True)
                continue
            segs, _ = model.transcribe(messy, language="en", word_timestamps=True, vad_filter=False,
                                       initial_prompt="Umm, so, uh, I was like, you know, uh, gonna, um, hmm.")
            heard = drop_silent_words(
                [{"text": w.word.strip(), "start": round(w.start, 3), "end": round(w.end, 3), "confidence": round(w.probability, 3)}
                 for s in segs for w in (s.words or []) if w.word.strip()], messy)
            name = f"{wav.stem}-{seed}"
            duration = round(len(messy) / RATE, 3)
            (out / f"{name}.json").write_text(json.dumps({"duration": duration, "words": heard,
                                                          "loudness": {"frameDuration": 0.01, "decibels": loudness(messy)},
                                                          "spectrum": features.encode(features.compute(messy))}))
            truth["source"] = wav.stem
            (out / f"{name}.truth.json").write_text(json.dumps(truth, indent=1))
            kinds = {k: sum(1 for j in truth["junk"] if j["type"] == k) for k in ("retake", "pause", "filler")}
            print(f"{name}: {duration:.0f}s, {len(heard)} words, junk {kinds}", flush=True)


if __name__ == "__main__":
    main()
