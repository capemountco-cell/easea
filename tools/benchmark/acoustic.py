"""Python mirror of EaseaCore's AcousticRetakes, for tuning on benchmark cases.

  python acoustic.py <case.json>...     prints spans found and how they line up with the truth
"""
import base64, json, pathlib, sys
import numpy as np

MIN_GAP, MIN_TAKE, MAX_TAKE = 0.35, 0.25, 8.0
REFS, SLACK = 25, 5
MIN_Z_CHOOSE, MIN_Z, MAX_COST = 3.0, 4.0, 13.0


def spectrum_array(sp):
    return np.frombuffer(base64.b64decode(sp["data"]), dtype=np.uint8).reshape(-1, sp["bands"]).astype(np.float64)


def normalized(q):
    x = q - q.mean(axis=0, keepdims=True)
    return x - x.mean(axis=1, keepdims=True)


def voiced_runs(db, fd=0.01):
    db = np.asarray(db, dtype=np.float64)
    level = max(np.sort(db)[len(db) // 10] + 12, -50)
    runs, i = [], 0
    while i < len(db):
        if db[i] < level:
            i += 1; continue
        j = i
        while j < len(db) and db[j] >= level: j += 1
        if runs and i * fd - runs[-1][1] < 0.06: runs[-1][1] = j * fd
        else: runs.append([i * fd, j * fd])
        i = j
    return [r for r in runs if r[1] - r[0] >= 0.04]


def dtw(A, R):
    n, m = len(A), len(R)
    if n == 0 or m == 0: return np.inf
    d = np.sqrt(((A[:, None, :] - R[None, :, :]) ** 2).sum(-1))
    D = np.full(m, np.inf); D[:min(SLACK + 1, m)] = d[0, :min(SLACK + 1, m)]
    for i in range(1, n):
        s1 = np.concatenate([[np.inf], D[:-1]]); s2 = np.concatenate([[np.inf, np.inf], D[:-2]])
        D = d[i] + np.minimum(np.minimum(D, s1), s2)
    return D.min() / n


def detect(analysis):
    sp = analysis.get("spectrum")
    if not sp: return []
    fd = sp["frameDuration"]; F = normalized(spectrum_array(sp)); N = len(F)
    def fr(a, b):
        lo = min(N, max(0, int(round(a / fd)))); hi = min(N, max(lo + 1, int(round(b / fd))))
        return F[lo:hi]
    runs = voiced_runs(analysis["loudness"]["decibels"], analysis["loudness"]["frameDuration"])
    refstarts = [runs[i][0] for i in range(1, len(runs)) if runs[i][0] - runs[i - 1][1] >= 0.15]
    found = []
    for k in range(1, len(runs)):
        a1, b0 = runs[k - 1][1], runs[k][0]
        if b0 - a1 < MIN_GAP: continue
        cands = []
        for r in runs:
            if MIN_TAKE <= a1 - r[0] <= MAX_TAKE:
                L = 2 * (a1 - r[0]) + 0.3
                cands.append((dtw(fr(r[0], a1), fr(b0, b0 + L)), r[0], L))
        for cost, a0, L in sorted(cands)[:6]:
            others = [s for s in refstarts if s + L < a0 - 1 or s > b0 + L + 0.5]
            if len(others) > REFS: others = [others[i * len(others) // REFS] for i in range(REFS)]
            if len(others) < 5: break
            rc = np.array([dtw(fr(a0, a1), fr(s, s + L)) for s in others])
            med = np.median(rc); mad = 1.4826 * np.median(np.abs(rc - med)) + 1e-6
            z = (med - cost) / mad
            if z < MIN_Z_CHOOSE: continue
            if z >= MIN_Z and cost <= MAX_COST:
                # Starting partway through a recognized word: that word belongs to the line before.
                for w in analysis["words"]:
                    if (w["end"] - w["start"] <= 1.0 and w["start"] < a0 - 0.03 and w["end"] > a0 + 0.03
                            and a0 - w["start"] > w["end"] - a0): a0 = w["end"]
                if a1 - a0 >= MIN_TAKE: found.append([a0 - 0.04, a1 + 0.04, round(z, 1), round(cost, 1)])
            break
    return found


if __name__ == "__main__":
    for p in sys.argv[1:]:
        a = json.loads(pathlib.Path(p).read_text())
        truth = pathlib.Path(p.replace(".json", ".truth.json"))
        rets = [(j["start"], j["end"]) for j in json.loads(truth.read_text())["junk"] if j["type"] == "retake"] if truth.exists() else []
        print(pathlib.Path(p).stem, "found", [(round(s[0], 2), round(s[1], 2), s[2], s[3]) for s in detect(a)], "truth retakes", rets)
