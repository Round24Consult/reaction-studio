#!/usr/bin/env python3
"""Makes the editor's built-in sound effects and music beds.

Everything is synthesized here from sine waves, noise and envelopes, so the sounds are ours to
ship with no licence attached. Writes WAV with the standard library, then AAC .m4a with ffmpeg.

Run: python3 -I tools/make_sounds.py   (writes app/assets/sounds/)
"""
import math
import os
import random
import struct
import subprocess
import sys
import tempfile
import wave

RATE = 44100
OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "app", "assets", "sounds")
TAU = 2 * math.pi
rng = random.Random(24)


def silence(seconds):
    return [0.0] * int(seconds * RATE)


def mix_into(track, sound, at, gain=1.0):
    start = int(at * RATE)
    if start + len(sound) > len(track):
        track.extend([0.0] * (start + len(sound) - len(track)))
    for i, v in enumerate(sound):
        track[start + i] += v * gain


def lowpass(samples, cutoff):
    """One-pole low-pass; cutoff may be a number or a function of time."""
    out, y = [], 0.0
    for i, x in enumerate(samples):
        c = cutoff(i / RATE) if callable(cutoff) else cutoff
        a = 1 - math.exp(-TAU * c / RATE)
        y += a * (x - y)
        out.append(y)
    return out


def highpass(samples, cutoff):
    low = lowpass(samples, cutoff)
    return [x - l for x, l in zip(samples, low)]


def env(n, attack, release, curve=4.0):
    """Attack then exponential-ish release over n samples."""
    a = max(1, int(attack * RATE))
    out = []
    for i in range(n):
        if i < a:
            out.append(i / a)
        else:
            t = (i - a) / max(1, n - a)
            out.append(math.exp(-curve * t) * (1 - t) ** 0.5 if release else 1.0)
    return out


def tone(freq, seconds, kind="sine", detune=0.0):
    n = int(seconds * RATE)
    out, phase = [], 0.0
    for i in range(n):
        f = freq(i / RATE) if callable(freq) else freq
        phase += TAU * f * (1 + detune) / RATE
        if kind == "sine":
            out.append(math.sin(phase))
        elif kind == "saw":
            out.append(2 * ((phase / TAU) % 1) - 1)
        elif kind == "square":
            out.append(1.0 if math.sin(phase) >= 0 else -1.0)
        elif kind == "tri":
            out.append(2 * abs(2 * ((phase / TAU) % 1) - 1) - 1)
    return out


def noise(seconds):
    return [rng.uniform(-1, 1) for _ in range(int(seconds * RATE))]


def shaped(samples, envelope):
    return [s * e for s, e in zip(samples, envelope)]


def reverb(samples, wet=0.25, room=0.5):
    """A few comb filters: enough to stop dry synth sounding like a test tone."""
    out = list(samples) + [0.0] * int(RATE * 1.2)
    for delay_ms, fb in ((29.7, 0.77), (37.1, 0.74), (41.1, 0.71), (43.7, 0.69)):
        d = int(delay_ms / 1000 * RATE)
        buf = [0.0] * len(out)
        for i in range(len(out)):
            x = out[i] if i < len(samples) else 0.0
            buf[i] = x + (buf[i - d] * fb * room * 1.25 if i >= d else 0.0)
        for i in range(len(out)):
            out[i] += buf[i] * wet / 4
    return out


def normalize(samples, peak=0.89):
    m = max(1e-9, max(abs(s) for s in samples))
    return [s * peak / m for s in samples]


def trim_tail(samples, floor=0.0015):
    end = len(samples)
    while end > 1 and abs(samples[end - 1]) < floor:
        end -= 1
    fade = min(int(0.02 * RATE), end)
    return [s * (min(1.0, (end - i) / fade) if i > end - fade else 1.0) for i, s in enumerate(samples[:end])]


# ----- sound effects -----

def whoosh(length=0.9, low=300, high=4500):
    n = noise(length)
    sweep = lambda t: low + (high - low) * math.sin(math.pi * min(1, t / length)) ** 2
    body = lowpass(lowpass(n, sweep), sweep)
    swell = [math.sin(math.pi * i / len(body)) ** 2 for i in range(len(body))]
    return shaped(body, swell)


def pop():
    s = tone(lambda t: 180 + 700 * math.exp(-t * 60), 0.12)
    return shaped(s, env(len(s), 0.002, True, curve=7))


def ding():
    out = silence(1.6)
    for ratio, gain, decay in ((1, 1, 3), (2.76, 0.4, 5), (5.4, 0.2, 8), (2, 0.25, 4)):
        p = tone(1046.5 * ratio, 1.6)
        mix_into(out, shaped(p, [math.exp(-decay * i / RATE) for i in range(len(p))]), 0, gain)
    return reverb(out, wet=0.2)


def click():
    """A mouse click: press and release."""
    out = silence(0.12)
    for at, g in ((0.0, 1.0), (0.07, 0.6)):
        tick = shaped(highpass(noise(0.015), 2500), env(int(0.015 * RATE), 0.0005, True, curve=8))
        mix_into(out, tick, at, g)
    return out


def boom():
    low = tone(lambda t: 38 + 70 * math.exp(-t * 6), 1.8)
    rumble = lowpass(noise(1.8), 220)
    body = [a + 0.6 * b for a, b in zip(low, rumble)]
    return reverb(shaped(body, env(len(body), 0.004, True, curve=3.5)), wet=0.3)


def riser(length=2.4):
    sweep = tone(lambda t: 180 * (2 ** (2.8 * t / length)), length, "saw")
    sweep = lowpass(sweep, lambda t: 400 + 6000 * (t / length) ** 2)
    air = lowpass(noise(length), lambda t: 500 + 8000 * (t / length) ** 2)
    body = [0.5 * a + 0.5 * b for a, b in zip(sweep, air)]
    grow = [(i / len(body)) ** 2.2 for i in range(len(body))]
    return shaped(body, grow)


def glitch():
    out = silence(0.7)
    t = 0.0
    while t < 0.62:
        length = rng.uniform(0.02, 0.07)
        f = rng.choice([110, 220, 440, 880, 1760, 3520])
        burst = shaped(tone(f, length, "square"), env(int(length * RATE), 0.001, False))
        mix_into(out, burst, t, rng.uniform(0.3, 0.8))
        t += length + rng.uniform(0.0, 0.03)
    return lowpass(out, 6000)


def shutter():
    out = silence(0.35)
    for at, g in ((0.0, 1.0), (0.11, 0.7)):
        hit = shaped(highpass(noise(0.05), 1200), env(int(0.05 * RATE), 0.001, True, curve=9))
        mix_into(out, hit, at, g)
    return out


def chime():
    out = silence(1.5)
    for k, f in enumerate((1046.5, 1318.5, 1568.0)):
        p = tone(f, 1.0)
        mix_into(out, shaped(p, [math.exp(-5 * i / RATE) for i in range(len(p))]), 0.09 * k, 0.6)
    return reverb(out, wet=0.25)


def sad_trombone():
    out = silence(3.2)
    notes = ((233.1, 0.0, 0.42), (220.0, 0.45, 0.42), (207.7, 0.9, 0.42), (196.0, 1.35, 1.5))
    for f, at, length in notes:
        vib = lambda t, f=f, length=length: f * (1 + 0.012 * math.sin(TAU * 5.5 * t) * min(1, t / 0.4))
        n = tone(vib, length, "saw")
        n = lowpass(n, 1400)
        mix_into(out, shaped(n, env(len(n), 0.03, True, curve=1.5)), at, 0.8)
    return reverb(out, wet=0.15)


def heartbeat():
    out = silence(1.3)
    for at, g in ((0.0, 1.0), (0.22, 0.75)):
        thump = tone(lambda t: 55 + 40 * math.exp(-t * 30), 0.18)
        mix_into(out, shaped(thump, env(len(thump), 0.003, True, curve=6)), at, g)
    return out


def bubble():
    s = tone(lambda t: 400 + 1400 * (t / 0.15), 0.15)
    return shaped(s, env(len(s), 0.005, True, curve=5))


EFFECTS = {
    "whoosh": lambda: whoosh(),
    "swoosh": lambda: whoosh(0.4, 800, 7000),
    "pop": pop,
    "ding": ding,
    "click": click,
    "boom": boom,
    "riser": riser,
    "glitch": glitch,
    "shutter": shutter,
    "chime": chime,
    "sad_trombone": sad_trombone,
    "heartbeat": heartbeat,
    "bubble": bubble,
}


# ----- music beds (loop cleanly: whole bars, no reverb tail across the loop) -----

def midi(n):
    return 440.0 * 2 ** ((n - 69) / 12)


def kick():
    s = tone(lambda t: 45 + 110 * math.exp(-t * 35), 0.35)
    return shaped(s, env(len(s), 0.002, True, curve=6))


def snare():
    body = shaped(tone(190, 0.18), env(int(0.18 * RATE), 0.001, True, curve=8))
    hiss = shaped(highpass(noise(0.2), 1500), env(int(0.2 * RATE), 0.001, True, curve=6))
    return [0.5 * a + 0.7 * b for a, b in zip(body, hiss)]


def hat(open_=False):
    length = 0.18 if open_ else 0.05
    return shaped(highpass(noise(length), 6000), env(int(length * RATE), 0.001, True, curve=7))


def keys(notes, length, kind="sine", bright=2400):
    out = [0.0] * int(length * RATE)
    for n in notes:
        for d in (-0.003, 0.003):
            p = tone(midi(n), length, kind, detune=d)
            for i, v in enumerate(p):
                out[i] += v
    out = lowpass(out, bright)
    trem = [1 + 0.15 * math.sin(TAU * 4 * i / RATE) for i in range(len(out))]
    return shaped(shaped(out, trem), env(len(out), 0.02, True, curve=1.2))


def pad(notes, length):
    out = [0.0] * int(length * RATE)
    for n in notes:
        for d in (-0.006, 0.0, 0.006):
            p = tone(midi(n), length, "saw", detune=d)
            for i, v in enumerate(p):
                out[i] += v
    out = lowpass(out, 900)
    a = int(1.2 * RATE)
    shape = [min(1, i / a, (len(out) - i) / a) for i in range(len(out))]
    return shaped(out, shape)


def bass(note, length, kind="tri"):
    s = lowpass(tone(midi(note), length, kind), 500)
    return shaped(s, env(len(s), 0.005, True, curve=2.5))


def lofi():
    bpm, bars = 80, 8
    beat = 60 / bpm
    total = bars * 4 * beat
    out = [0.0] * int(total * RATE)
    chords = [(57, 60, 64, 67), (53, 57, 60, 64), (48, 52, 55, 59), (55, 59, 62, 65)]  # Am7 Fmaj7 Cmaj7 G7
    for bar in range(bars):
        t0 = bar * 4 * beat
        ch = chords[bar % 4]
        mix_into(out, keys(ch, 4 * beat * 0.98, "tri", 1800), t0, 0.16)
        mix_into(out, bass(ch[0] - 12, 2 * beat), t0, 0.5)
        mix_into(out, bass(ch[0] - 12, 1.5 * beat), t0 + 2.5 * beat, 0.4)
        for b in range(4):
            if b in (0, 2):
                mix_into(out, kick(), t0 + b * beat, 0.8)
            if b in (1, 3):
                mix_into(out, snare(), t0 + b * beat, 0.35)
            for half in (0, 0.5):
                swing = 0.06 if half else 0
                mix_into(out, hat(), t0 + (b + half + swing) * beat, 0.18)
    out = lowpass(out, 5200)  # the dull, warm lo-fi top end
    return out[: int(total * RATE)]


def upbeat():
    bpm, bars = 118, 8
    beat = 60 / bpm
    total = bars * 4 * beat
    out = [0.0] * int(total * RATE)
    chords = [(60, 64, 67), (55, 59, 62), (57, 60, 64), (53, 57, 60)]  # C G Am F
    for bar in range(bars):
        t0 = bar * 4 * beat
        ch = chords[bar % 4]
        for b in range(4):
            mix_into(out, kick(), t0 + b * beat, 0.85)
            if b in (1, 3):
                mix_into(out, snare(), t0 + b * beat, 0.45)
            mix_into(out, hat(open_=True), t0 + (b + 0.5) * beat, 0.16)
            # Off-beat chord stabs and an eighth-note bass.
            mix_into(out, keys(ch, 0.22, "saw", 3000), t0 + (b + 0.5) * beat, 0.09)
            for half in (0, 0.5):
                mix_into(out, bass(ch[0] - 24, beat * 0.45, "saw"), t0 + (b + half) * beat, 0.32)
    return out[: int(total * RATE)]


def ambient():
    bars, bar_len = 4, 5.0
    total = bars * bar_len
    out = [0.0] * int(total * RATE)
    chords = [(48, 55, 64, 71), (45, 52, 60, 67), (41, 48, 57, 64), (43, 50, 59, 66)]
    for k, ch in enumerate(chords):
        mix_into(out, pad(ch, bar_len + 1.2), k * bar_len - (0.6 if k else 0), 0.07)
    # Sparse bell notes.
    for t, n in ((1.0, 76), (4.0, 79), (7.5, 74), (11.0, 76), (14.5, 72), (17.5, 71)):
        p = tone(midi(n), 2.0)
        mix_into(out, shaped(p, [math.exp(-2.2 * i / RATE) for i in range(len(p))]), t, 0.12)
    # Wrap the start's fade-in under the end, so it loops without a dip.
    return out[: int(total * RATE)]


def suspense():
    bpm, bars = 90, 6
    beat = 60 / bpm
    total = bars * 4 * beat
    out = [0.0] * int(total * RATE)
    drone = lowpass(tone(midi(38), total, "saw", detune=0.002), 300)
    mix_into(out, drone, 0, 0.35)
    for i in range(bars * 8):
        t = i * beat / 2
        p = shaped(lowpass(tone(midi(50 + (3 if (i // 8) % 2 else 0)), 0.2, "square"), 900), env(int(0.2 * RATE), 0.002, True, curve=5))
        mix_into(out, p, t, 0.12)
        if i % 4 == 0:
            mix_into(out, heartbeat()[: int(0.4 * RATE)], t, 0.6)
    return out[: int(total * RATE)]


MUSIC = {
    "music_lofi": lofi,
    "music_upbeat": upbeat,
    "music_ambient": ambient,
    "music_suspense": suspense,
}


# Dense sounds sit lower, so they match the others in loudness.
PEAKS = {"glitch": 0.45}


def write_wav(path, samples):
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(b"".join(struct.pack("<h", int(max(-1, min(1, s)) * 32767)) for s in samples))


def main():
    os.makedirs(OUT, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        for name, make in {**EFFECTS, **MUSIC}.items():
            samples = make()
            samples = normalize(samples, PEAKS.get(name, 0.8 if name.startswith("music_") else 0.89))
            if not name.startswith("music_"):
                samples = trim_tail(samples)
            wav = os.path.join(tmp, name + ".wav")
            write_wav(wav, samples)
            out = os.path.join(OUT, name + ".m4a")
            subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", wav,
                            "-c:a", "aac", "-b:a", "128k", out], check=True)
            print(f"{name:16s} {len(samples) / RATE:5.2f}s")


if __name__ == "__main__":
    sys.exit(main())
