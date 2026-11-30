"""Spectral features for acoustic retake matching, computed exactly as EaseaCore's
`Spectrum.compute(samples:)` does (Swift), so benchmark cases match what the app sees.

16 kHz mono, 512-sample Hann window every 320 samples (20 ms), 16 mel bands from
125 Hz to 7 kHz, stored as whole decibels + 110 in one byte per band.
"""
import base64, math
import numpy as np

RATE = 16_000
HOP = 320
WINDOW = 512
BANDS = 16
LOW_HZ, HIGH_HZ = 125.0, 7000.0


def mel(f):
    return 2595.0 * math.log10(1.0 + f / 700.0)


def mel_to_hz(m):
    return 700.0 * (10 ** (m / 2595.0) - 1.0)


def filterbank():
    edges = [mel_to_hz(mel(LOW_HZ) + (mel(HIGH_HZ) - mel(LOW_HZ)) * i / (BANDS + 1)) for i in range(BANDS + 2)]
    fb = np.zeros((BANDS, WINDOW // 2 + 1), dtype=np.float64)
    for b in range(BANDS):
        lo, mid, hi = edges[b], edges[b + 1], edges[b + 2]
        for k in range(WINDOW // 2 + 1):
            f = k * RATE / WINDOW
            if lo < f < hi:
                fb[b, k] = (f - lo) / (mid - lo) if f <= mid else (hi - f) / (hi - mid)
    return fb


def compute(samples):
    """samples: float array in [-1, 1] at 16 kHz. Returns uint8 array [frames, BANDS]."""
    samples = np.asarray(samples, dtype=np.float64)
    frames = (len(samples) + HOP - 1) // HOP
    padded = np.zeros(frames * HOP + WINDOW, dtype=np.float64)
    padded[:len(samples)] = samples
    window = 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(WINDOW) / WINDOW)
    idx = np.arange(WINDOW)[None, :] + HOP * np.arange(frames)[:, None]
    spec = np.abs(np.fft.rfft(padded[idx] * window, axis=1)) ** 2
    db = 10 * np.log10(spec @ filterbank().T + 1e-10)
    return np.clip(np.round(db + 110), 0, 255).astype(np.uint8)


def encode(q):
    return {"frameDuration": HOP / RATE, "bands": BANDS, "data": base64.b64encode(q.tobytes()).decode()}
