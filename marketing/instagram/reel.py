"""Renders the 30-second NAGISEN reel: a traveller plants a seed, sees nothing for days and
gives up. Kuro, the cat from the app, stays. The traveller comes back, again and again, and it blooms.
Everything is drawn in code; the voice, music and picture end up in out/bloom.mp4.

    python3 reel.py voice DIR     # speaks the lines; DIR holds kokoro-v1.0.onnx and voices-v1.0.bin
    python3 reel.py               # mixes the sound and renders the film
    python3 reel.py 3.2 14 27     # only these moments, as out/bloom-00.0.jpg

Needs ffmpeg and: pip install kokoro-onnx soundfile numpy scipy pillow skia-python
"""
import math
import re
import subprocess
import sys
from functools import lru_cache
from multiprocessing import Pool
from pathlib import Path

import numpy as np
import skia
import soundfile as sf
from PIL import Image, ImageDraw, ImageFilter
from scipy.signal import butter, fftconvolve, resample_poly, sosfilt

from render import INK, STORY, WINE, font, tracked

HERE = Path(__file__).parent
OUT = HERE / "out"
MUSIC = HERE.parent.parent / "NAGISEN" / "dojo_music.m4a"
W, H = STORY
FPS, SECONDS, RATE = 30, 30.0, 48000

# What is said (between slashes: phonemes), what is shown, and the pause after it.
LINES = [
    ("Day one. Nothing happens.", "Day one.\nNothing happens.", 1.0),
    ("Day ten. Still nothing.", "Day ten.\nStill nothing.", 1.0),
    ("This is where most people stop.", "This is where\nmost people stop.", 1.5),
    ("But underneath... something has already begun.", "But underneath, something\nhas already begun.", 1.1),
    ("So you come back. Again... and again.", "So you come back.\nAgain, and again.", 1.5),
    ("And one quiet morning...", "And one quiet morning,", 0.5),
    ("it blooms.", "it blooms.", 2.6),
    ("/nˈɑːɡisˌɛn./", None, 0.25),
    ("The art of quiet progress.", None, 1.2),
]


# ---------------------------------------------------------------- sound

def speak(models):
    from kokoro_onnx import Kokoro
    kokoro = Kokoro(f"{models}/kokoro-v1.0.onnx", f"{models}/voices-v1.0.bin")
    # Mostly the breathy voice, warmed with a fuller one.
    blend = 0.72 * kokoro.get_voice_style("af_nicole") + 0.28 * kokoro.get_voice_style("af_bella")
    OUT.mkdir(exist_ok=True)
    for i, (said, *_) in enumerate(LINES):
        audio, rate = kokoro.create(said.strip("/"), voice=blend, speed=0.82, lang="en-us", is_phonemes=said[0] == "/")
        loud = np.flatnonzero(np.abs(audio) > 0.01)
        sf.write(OUT / f"seed-voice-{i}.wav", audio[max(loud[0] - 600, 0):loud[-1] + 3600], rate)


@lru_cache
def voice():
    """Each line at RATE, and the second it starts: the pauses stretch so the reel lasts exactly SECONDS."""
    clips = []
    for i in range(len(LINES)):
        audio, rate = sf.read(OUT / f"seed-voice-{i}.wav")
        clips.append(resample_poly(audio, RATE, rate))
    first = 0.45
    spoken = sum(len(c) for c in clips) / RATE
    stretch = (SECONDS - first - spoken) / sum(pause for *_, pause in LINES)
    assert stretch > 0.4, "the lines are too long for the reel"
    starts, t = [], first
    for clip, (*_, pause) in zip(clips, LINES):
        starts.append(t)
        t += len(clip) / RATE + pause * stretch
    return clips, starts


def filtered(x, low, high, order=2):
    return sosfilt(butter(order, (low, high), "band", fs=RATE, output="sos"), x)


def sounds(n, starts):
    """Rain, footsteps walking away, a heartbeat under the ground, and a chord that rises, holds its breath and opens."""
    m = moments()
    rng = np.random.default_rng(3)
    t = np.arange(n) / RATE
    out = np.zeros((n, 2))

    def window(a, b, soft=0.5):
        return ease((t - a) / soft) * (1 - ease((t - b + soft) / soft))

    for side in range(2):
        noise = rng.normal(size=n)
        drops = filtered(noise * (rng.random(n) > 0.997) * 9, 1800, 7000)
        rain = 0.020 * filtered(noise, 900, 6500) + 0.05 * drops
        out[:, side] += rain * window(starts[1] - 0.9, starts[2] - 0.2, 0.7)
        wind = filtered(rng.normal(size=n), 180, 700) * (0.6 + 0.4 * np.sin(t * 0.9 + side))
        out[:, side] += 0.022 * wind * (0.35 + 0.65 * window(starts[4], starts[5], 0.8) + 0.8 * window(starts[6], SECONDS, 1.2))

    def add(at, wave, gain, pan=0.5):
        a = int(at * RATE)
        wave = wave[:max(0, n - a)]
        out[a:a + len(wave), 0] += wave * gain * (1 - pan) * 2
        out[a:a + len(wave), 1] += wave * gain * pan * 2

    s = np.arange(int(3.0 * RATE)) / RATE
    thud = np.sin(2 * np.pi * (62 * s + 9 * (1 - np.exp(-s * 26)))) * np.exp(-s * 13)
    add(SEED_LANDS, thud, 0.30)
    beat = starts[3] + 0.1
    while beat < starts[4] - 0.6:
        add(beat, thud, 0.17)
        add(beat + 0.27, thud, 0.11)
        beat += 1.05
    for i in range(LIGHTS):  # each light that goes out, very soft
        add(light_out(i), np.sin(2 * np.pi * (880 - 12 * i) * s) * np.exp(-s * 16), 0.012, 0.2 + 0.6 * (i % 5) / 4)
    step = m["leave"]
    while step < m["alone"]:
        add(step, thud, 0.05, 0.5 - 0.4 * (step - m["leave"]) / (m["alone"] - m["leave"]))
        step += 0.42
    rise = ease((t - m["back"]) / (m["bud"] - m["back"])) ** 2 * (1 - ease((t - m["bud"] + 0.15) / 0.35))
    release = ease((t - m["bloom"]) / 0.12) * (0.35 + 0.65 * np.exp(-np.clip(t - m["bloom"], 0, None) * 0.28))
    for side in range(2):
        chord = sum(np.sin(2 * np.pi * 440 * 2 ** ((note - 69) / 12) * (1 + 0.0015 * d) * t + d + side) / (1 + 0.25 * k)
                    for k, note in enumerate((50, 57, 62, 66, 69, 74)) for d in (-1, 1))
        out[:, side] += 0.020 * chord * (1.9 * rise + 1.7 * release)
    add(m["bloom"], np.sin(2 * np.pi * (44 * s + 14 * (1 - np.exp(-s * 9)))) * np.exp(-s * 2.2), 0.30)
    for i, note in enumerate((74, 78, 81, 83, 86, 90, 93)):  # D major, the music's key
        f = 440 * 2 ** ((note - 69) / 12)
        ring = sum(a * np.sin(2 * np.pi * f * m * s) * np.exp(-s * d) for m, a, d in ((1, 1, 1.5), (2.76, 0.25, 3.5), (5.4, 0.08, 7)))
        add(m["bloom"] + i * 0.11, ring, 0.040, 0.25 + 0.5 * (i % 2))
    return out


def mix():
    clips, starts = voice()
    n = int(SECONDS * RATE)
    dry = np.zeros(n)
    for clip, start in zip(clips, starts):
        a = int(start * RATE)
        clip = clip / np.sqrt(np.mean(clip ** 2)) * 0.09
        dry[a:a + len(clip)] += clip[:n - a]
    dry = sosfilt(butter(2, 75, "high", fs=RATE, output="sos"), dry)
    dry += 0.35 * sosfilt(butter(1, 220, "low", fs=RATE, output="sos"), dry)  # closeness
    dry = np.tanh(dry * 2.2) / 2.2

    rng = np.random.default_rng(5)
    tail = np.linspace(0, 1.8, int(1.8 * RATE))
    room = []
    for _ in range(2):
        ir = sosfilt(butter(2, 3200, "low", fs=RATE, output="sos"), rng.normal(size=len(tail)) * np.exp(-tail * 4.2))
        room.append(fftconvolve(dry, ir / np.sqrt(np.sum(ir ** 2)))[:n])
    speech = np.stack([dry + 0.18 * r for r in room], 1)

    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", MUSIC, "-t", str(SECONDS), "-f", "f32le", "-ac", "2", "-ar", str(RATE), "-"],
                         capture_output=True, check=True).stdout
    music = np.frombuffer(raw, np.float32).reshape(-1, 2)[:n].astype(float)
    music = music / np.sqrt(np.mean(music ** 2)) * 0.05
    # The music steps back while she speaks, thins out underground, and opens when the tree blooms.
    env = sosfilt(butter(1, 1.6, "low", fs=RATE, output="sos"), (np.abs(dry) > 0.01).astype(float))
    t = np.arange(n) / RATE
    under = ease((t - starts[3] + 0.6) / 1.0) * (1 - ease((t - starts[4] + 0.5) / 1.0))
    m = moments()
    build = 0.75 + 0.75 * ease((t - m["back"]) / (m["bud"] - m["back"])) + 0.70 * ease((t - m["bloom"]) / 0.25)
    held = 1 - 0.92 * ease((t - m["bud"] + 0.25) / 0.3) * (1 - ease((t - m["bloom"] + 0.05) / 0.15))
    level = (1 - 0.40 * np.clip(env, 0, 1)) * (1 - 0.55 * under) * build * held
    edges = np.clip(t / 0.15, 0, 1) * np.clip((SECONDS - t) / 0.6, 0, 1)
    out = (speech + music * level[:, None] + sounds(n, starts)) * edges[:, None]
    sf.write(OUT / "bloom-mix.wav", out / max(1, np.abs(out).max() / 0.95), RATE)


def gain():
    """One fixed gain to reach -14 LUFS, so the quiet parts stay quiet and the bloom stays big."""
    log = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", OUT / "bloom-mix.wav", "-af", "ebur128", "-f", "null", "-"],
                         capture_output=True, text=True, check=True).stderr
    return -14 - float(re.findall(r"I:\s+(-[\d.]+) LUFS", log)[-1])


# ---------------------------------------------------------------- the world

def ease(x):
    x = np.clip(x, 0, 1)
    return x * x * (3 - 2 * x)


def lerp(a, b, p):
    return a + (b - a) * p


def key(t, *stops):
    """A value that eases between (time, value) stops; values may be tuples."""
    if t <= stops[0][0]:
        return np.array(stops[0][1], float)
    for (ta, a), (tb, b) in zip(stops, stops[1:]):
        if t < tb:
            return lerp(np.array(a, float), np.array(b, float), float(ease((t - ta) / (tb - ta))))
    return np.array(stops[-1][1], float)


def rgb(c, a=1.0):
    r, g, b = (int(min(max(v, 0), 255)) for v in c)
    return skia.Color(r, g, b, int(min(max(a, 0), 1) * 255))


def paint(c, a=1.0, width=0.0, blur=0.0, plus=False):
    p = skia.Paint(AntiAlias=True, Color=rgb(c, a), Dither=True)
    if width:
        p.setStyle(skia.Paint.kStroke_Style)
        p.setStrokeWidth(width)
        p.setStrokeCap(skia.Paint.kRound_Cap)
        p.setStrokeJoin(skia.Paint.kRound_Join)
    if blur:
        p.setMaskFilter(skia.MaskFilter.MakeBlur(skia.kNormal_BlurStyle, blur))
    if plus:
        p.setBlendMode(skia.BlendMode.kScreen)
    return p


def shaded(y0, y1, colours, stops=None):
    return skia.Paint(AntiAlias=True, Dither=True, Shader=skia.GradientShader.MakeLinear(
        [(0, y0), (0, y1)], [rgb(c) if len(c) == 3 else rgb(c[:3], c[3]) for c in colours], stops))


def glow(canvas, x, y, r, c, a):
    canvas.drawCircle(x, y, r, skia.Paint(AntiAlias=True, Dither=True, BlendMode=skia.BlendMode.kScreen, Shader=skia.GradientShader.MakeRadial(
        (x, y), r, [rgb(c, a), rgb(c, a * 0.35), rgb(c, 0)], [0, 0.35, 1])))


GROUND = 1190.0
SPOT = 590.0  # where the seed goes in
SEED = (SPOT, GROUND + 92)
SEED_LANDS = 1.15
LIGHTS = 26
ROSE, PALE, WARM = (220, 144, 162), (250, 214, 218), (255, 196, 128)


def light_out(i):
    s = voice()[1]
    order = (i * 11) % LIGHTS
    return s[2] - 0.1 + (s[3] - s[2] - 1.3) * (order / (LIGHTS - 1)) ** 1.15


def soil_line(x):
    return GROUND + 7 * math.sin(x * 0.006 + 1) + 4 * math.sin(x * 0.017) - 16 * math.exp(-((x - SPOT) / 120) ** 2)


# -- branches: the tree above and its roots below share the same growing shape

class Branch:
    __slots__ = ("points", "width", "born", "life", "depth")

    def __init__(self, points, width, born, life, depth):
        self.points, self.width, self.born, self.life, self.depth = points, width, born, life, depth


def grow(rng, x, y, angle, length, width, born, depth, limit, out, pull, spread, wobble):
    """One branch as a wandering line; its children leave from its outer half and are born as it passes them."""
    n = 9
    pts, a = [(x, y)], angle
    for _ in range(n):
        a += rng.normal(0, wobble) + pull(a, depth)
        x, y = x + math.cos(a) * length / n, y + math.sin(a) * length / n
        pts.append((x, y))
    life = 0.30 * 0.82 ** depth
    out.append(Branch(np.array(pts), width, born, life, depth))
    if depth == limit:
        return
    kids = rng.integers(3, 5) if depth < 2 else rng.integers(2, 4)
    side = rng.choice((-1, 1))
    for k in range(kids):
        at = 1.0 if k == kids - 1 else rng.uniform(0.38, 0.92)
        i = int(at * n)
        lead = math.atan2(pts[i][1] - pts[i - 1][1], pts[i][0] - pts[i - 1][0])
        side = -side
        turn = side * rng.uniform(*spread) * (0.45 if at == 1.0 else 1)
        grow(rng, *pts[i], lead + turn, length * rng.uniform(0.62, 0.80), width * (0.66 if at == 1.0 else 0.5),
             born + life * at * 0.85, depth + 1, limit, out, pull, spread, wobble)


@lru_cache
def tree():
    out = []
    # Limbs reach sideways and lift at the tips, like an old cherry.
    def pull(a, depth):
        flat = -math.pi / 2 + (0.95 if math.cos(a) > 0 else -0.95)
        return (flat - a) * (0.0 if depth == 0 else 0.055)
    grow(np.random.default_rng(23), 0.0, 0.0, -math.pi / 2 - 0.22, 285, 46, 0.0, 0, 5, out, pull, (0.45, 1.0), 0.10)
    last = max(b.born + b.life for b in out)
    for b in out:
        b.born, b.life = b.born / last, b.life / last
    return out


@lru_cache
def roots():
    out = []
    rng = np.random.default_rng(8)
    def pull(a, depth):
        return (math.pi / 2 - a) * 0.03
    for angle, length in ((1.55, 250), (2.25, 215), (0.85, 220), (2.8, 150), (0.35, 150)):
        grow(rng, 0.0, 0.0, angle, length, 13, rng.uniform(0, 0.12), 0, 4, out, pull, (0.35, 0.95), 0.13)
    last = max(b.born + b.life for b in out)
    for b in out:
        b.born, b.life = b.born / last, b.life / last
    return out


def draw_branches(canvas, branches, g, scale, ox, oy, colour, alpha=1.0, thick=1.0, blur=0.0, deepest=9, plus=False):
    for b in branches:
        if b.depth > deepest or g <= b.born:
            continue
        age = min((g - b.born) / b.life, 1.0)
        reach = float(ease(age)) * (len(b.points) - 1)
        whole, part = int(reach), reach - int(reach)
        full = b.width * thick * (0.35 + 0.65 * min((g - b.born) / 0.6, 1.0))
        p = paint(colour, alpha, 1, blur, plus)
        for i in range(min(whole + 1, len(b.points) - 1)):
            x0, y0 = b.points[i]
            x1, y1 = b.points[i + 1]
            if i == whole:
                x1, y1 = lerp(x0, x1, part), lerp(y0, y1, part)
            p.setStrokeWidth(max(0.8, full * scale * (1 - 0.40 * i / (len(b.points) - 1))))
            canvas.drawLine(ox + x0 * scale, oy + y0 * scale, ox + x1 * scale, oy + y1 * scale, p)


@lru_cache
def blossoms():
    """Flowers along the thin branches: x, y, size, tint 0…1, when each opens 0…1, turn."""
    rng = np.random.default_rng(4)
    out = []
    for b in tree():
        if b.depth < 3:
            continue
        for x, y in b.points[2::2 if b.depth == 5 else 3]:
            for _ in range(1 if b.depth == 3 else 2):
                out.append((x + rng.normal(0, 13), y + rng.normal(0, 13), rng.uniform(6, 13.5), rng.random(), 0, rng.uniform(0, 6.28)))
    far = max(math.hypot(x, y) for x, y, *_ in out)
    out = [(x, y, s, c, 0.75 * math.hypot(x, y) / far + 0.25 * rng.random(), r) for x, y, s, c, _, r in out]
    rng.shuffle(out)
    return sorted(((float(a), float(b), float(c), float(d), float(e), float(f)) for a, b, c, d, e, f in out), key=lambda f: f[2])


@lru_cache
def petal():
    path = skia.Path()
    path.moveTo(0, 0)
    path.cubicTo(-0.62, -0.35, -0.50, -1.02, -0.10, -1.0)
    path.lineTo(0, -0.86)
    path.lineTo(0.10, -1.0)
    path.cubicTo(0.50, -1.02, 0.62, -0.35, 0, 0)
    return path


@lru_cache
def flower():
    path = skia.Path()
    for k in range(5):
        path.addPath(petal(), skia.Matrix().setRotate(72 * k))
    return path


def draw_first_flower(canvas, t, sky):
    """Close on a single branch: one bud opens."""
    m = moments()
    canvas.drawPaint(shaded(0, H, [sky[0], sky[1], sky[2]], [0, 0.45, 1]))
    push = 1 + 0.07 * (t - m["bud"])
    canvas.save()
    canvas.translate(CX, 900)
    canvas.scale(push, push)
    canvas.translate(-CX, -900)
    canvas.drawCircle(610, 1010, 400, paint((190, 54, 82), 0.9, blur=46))
    for a, b, c in np.random.default_rng(21).random((26, 3)):  # the rest of the tree, out of focus
        canvas.drawCircle(a * 1200 - 60, 560 + b * 1100, 24 + 46 * c, paint(lerp(np.array((96, 32, 54)), np.array(ROSE), c), 0.26, blur=16))
    for width, colour, dy in ((44, (27, 13, 20), 0), (7, (150, 62, 78), -15)):
        branch = skia.Path()
        branch.moveTo(-60, 1390 + dy)
        branch.cubicTo(200, 1250 + dy, 330, 1000 + dy, 560, 960 + dy)
        branch.cubicTo(760, 925 + dy, 900, 800 + dy, 1160, 760 + dy)
        canvas.drawPath(branch, paint(colour, 1, width))
    for x, y, turn, size, late in ((250, 1090, -38, 105, 0.42), (840, 800, 24, 120, 0.30), (545, 900, -6, 265, 0.0)):
        p = float(ease((t - m["bud"] - 0.22 - late) / 0.95))
        sway = 1.5 * math.sin(t * 2 + x)
        canvas.save()
        canvas.translate(x, y)
        canvas.rotate(turn + sway - 26 * (1 - p))
        for k in (2, 3, 1, 4, 0):
            # A bud holds its petals up and together; opening lets them fall outward.
            spread = 72 * ((k + 2) % 5 - 2) * (0.10 + 0.90 * p)
            canvas.save()
            canvas.rotate(spread)
            canvas.scale(size * (0.42 + 0.58 * p), size * (0.50 + 0.50 * p))
            canvas.drawPath(petal(), paint((70, 18, 38), 0.45, blur=0.05))
            canvas.drawPath(petal(), skia.Paint(AntiAlias=True, Dither=True, Shader=skia.GradientShader.MakeRadial(
                (0, 0), 1.0, [rgb((176, 44, 82)), rgb((226, 120, 148)), rgb((250, 212, 218))], [0, 0.38, 1])))
            for vein in (-0.16, 0, 0.16):
                canvas.drawLine(vein * 0.3, -0.22, vein, -0.72, paint((196, 80, 112), 0.35, 0.009))
            canvas.restore()
        for k in range(16):
            a, long = k * 2 * math.pi / 16 + 0.2, size * p * (0.27 + 0.09 * (k * 7 % 5) / 4)
            if p > 0.35:
                canvas.drawLine(0, 0, math.cos(a) * long, math.sin(a) * long, paint((252, 214, 206), 0.8, size * 0.010))
                canvas.drawCircle(math.cos(a) * long, math.sin(a) * long, size * 0.024, paint((255, 206, 140)))
        canvas.drawCircle(0, 0, size * 0.07, paint((140, 30, 62)))
        canvas.restore()
    canvas.restore()


def draw_blossoms(canvas, g, scale, ox, oy, wind):
    tints = [(150, 52, 84), (190, 84, 112), (222, 132, 154), (244, 186, 196), (252, 220, 222)]
    paints = [paint(c) for c in tints]
    heart = paint((120, 32, 58), 0.8)
    shade = paint((96, 28, 50), 0.55, blur=9)
    for x, y, s, tint, opens, turn in blossoms()[::3]:
        a = float(ease((g - opens * 0.72) / 0.2))
        if a > 0.02:
            canvas.drawCircle(ox + x * scale + 4, oy + y * scale + 9, s * 2.3 * a * scale, shade)
    for x, y, s, tint, opens, turn in blossoms():
        u = (g - opens * 0.72) / 0.28
        if u <= 0:
            continue
        a = min(u, 1.0)
        size = s * scale * (a * (1 + 0.45 * math.sin(min(u, 1) * math.pi)))
        sway = 3.2 * math.sin(wind * 1.7 + x * 0.02) * scale
        light = min(4, max(0, int(tint * 3.1 + (1.3 if y < -430 else 0.4))))
        canvas.save()
        canvas.translate(ox + x * scale + sway, oy + y * scale)
        canvas.rotate(math.degrees(turn) + sway * 3)
        canvas.scale(size, size * 0.92)
        canvas.drawPath(flower(), paints[light])
        if s > 9:
            canvas.drawCircle(0, 0, 0.17, heart)
        canvas.restore()


def draw_petals(canvas, t, since, count, strength):
    """Loose petals on the wind; each one leaves the crown at its own moment."""
    rng = np.random.default_rng(12)
    base = rng.random((count, 7))
    for a, b, c, d, e, f, h in base:
        age = t - since - a * 5.0
        if age < 0:
            continue
        x = SPOT - 330 + 680 * b + age * (70 + 95 * c) + 34 * math.sin(age * 1.9 + d * 6)
        y = GROUND - 640 + 330 * e + age * (62 + 70 * f) + 16 * math.sin(age * 2.7 + e * 6)
        y = min(y, soil_line(x) - 2)
        size = (6 + 8 * h) * (1 if f < 0.86 else 2.1)
        flip = abs(math.sin(age * (1.6 + c) + b * 6)) * 0.8 + 0.2
        canvas.save()
        canvas.translate(x, y)
        canvas.rotate(math.degrees(age * (0.8 + c) + d * 6))
        canvas.drawOval(skia.Rect.MakeLTRB(-size, -size * 0.55 * flip, size, size * 0.55 * flip),
                        paint(lerp(np.array(ROSE), np.array(PALE), d), strength * min(age * 3, 1) * 0.95, blur=0 if f < 0.86 else 2.5))
        canvas.restore()


# -- the traveller: a straw hat, a straw cloak and a lantern, never a face

def traveller(canvas, x, t, alpha=1.0, walk=0.0, lean=0.0, scale=1.3, light=1.0, seated=0.0, rim=(170, 70, 96), pour=0.0):
    y = soil_line(x) + 3
    canvas.saveLayerAlpha(None, int(255 * min(max(alpha, 0), 1)))
    canvas.translate(x, y)
    canvas.scale(scale, scale)
    step = math.sin(t * 7.5) * walk
    dark, straw, hat = (15, 9, 13), (31, 19, 25), (46, 29, 35)
    if seated < 0.5:
        for side in (-1, 1):
            foot = 17 * step * side
            canvas.drawLine(6 * side, -78, 7 * side + foot, -2 - max(0, step * side) * 5, paint(dark, 1, 10))
            canvas.drawLine(7 * side + foot - 2, -2, 7 * side + foot + 9, -2, paint(dark, 1, 7))
    canvas.translate(0, -40 - abs(step) * 4 + 62 * seated)
    canvas.rotate(lean + 1.5 * step)
    breath = 1.2 * math.sin(t * 1.6)
    # Arm, pole and lantern, held out in front.
    lx, ly = 84, -96 + 2 * math.sin(t * 2.1)
    swing = 4 * math.sin(t * 2.3) + 7 * step
    canvas.drawLine(12, -92, 50, -100, paint(dark, 1, 11))
    canvas.drawLine(38, -92, lx, ly - 26, paint((60, 38, 40), 1, 3.4))
    canvas.drawLine(lx, ly - 26, lx + swing, ly - 8, paint((60, 38, 40), 1, 1.6))
    flick = light * (0.94 + 0.06 * math.sin(t * 9) * math.sin(t * 5.3))
    glow(canvas, lx + swing, ly + 8, 190, WARM, 0.34 * flick)
    glow(canvas, lx + swing, ly + 8, 62, WARM, 0.75 * flick)
    body = skia.Rect.MakeLTRB(lx + swing - 11, ly - 8, lx + swing + 11, ly + 24)
    canvas.drawRoundRect(body, 8, 8, paint(lerp(np.array((70, 40, 40)), np.array((255, 214, 158)), flick)))
    for k in range(3):
        canvas.drawLine(lx + swing - 10, ly + k * 8, lx + swing + 10, ly + k * 8, paint((150, 78, 56), 0.55, 1.2))
    # Cloak: layered straw with a ragged hem.
    wide = 1 + 0.28 * seated
    for layer, (top, hem, half) in enumerate(((-116, -26, 31), (-116, -52, 28), (-116, -78, 24))):
        path = skia.Path()
        path.moveTo(-13, top)
        path.quadTo(-half * wide - 6, (top + hem) / 2, -half * wide, hem)
        teeth = 13
        for k in range(teeth + 1):
            px = -half * wide + 2 * half * wide * k / teeth
            path.lineTo(px, hem + (8 if k % 2 else 0) + 3 * math.sin(k * 2.4 + layer) + breath)
        path.quadTo(half * wide + 4, (top + hem) / 2, 13, top)
        path.close()
        canvas.drawPath(path, paint(lerp(np.array(dark), np.array(straw), 0.35 + 0.32 * layer)))
        for k in range(1, teeth):
            px = -half * wide + 2 * half * wide * k / teeth
            canvas.drawLine(px * 0.42, top + 14 + layer * 3, px * 0.94, hem - 2, paint((70, 44, 50), 0.30, 1.1))
    canvas.drawOval(skia.Rect.MakeLTRB(-12, -136, 17, -103), paint(dark))  # the head, always in shadow
    # Hat: a wide shallow cone, lit from the lantern side.
    canvas.save()
    canvas.translate(0, -30)
    canvas.scale(0.82, 0.82)
    cone = skia.Path()
    cone.moveTo(-60, -116)
    cone.quadTo(-22, -140, 2, -166)
    cone.quadTo(28, -140, 66, -112)
    cone.quadTo(4, -98, -60, -116)
    cone.close()
    canvas.drawPath(cone, skia.Paint(AntiAlias=True, Shader=skia.GradientShader.MakeLinear(
        [(-50, -120), (66, -118)], [rgb(dark), rgb(hat), rgb(lerp(np.array(hat), np.array(WARM), 0.34 * flick))], [0, 0.55, 1])))
    for k in range(-4, 5):
        canvas.drawLine(2 + k * 0.6, -163, 3 + k * 13.5, -110 + abs(k) * -1.2, paint((86, 56, 58), 0.32, 1.1))
    edge = skia.Path()
    edge.moveTo(2, -166)
    edge.quadTo(28, -140, 66, -112)
    canvas.drawPath(edge, paint(rim, 0.75, 2.2))
    canvas.restore()
    if pour > 0:  # a little water for the bare ground
        rng = np.random.default_rng(6)
        canvas.drawLine(10, -80, 44, -66, paint(dark, 1, 10))
        cup = skia.Rect.MakeLTRB(40, -76, 62, -58)
        canvas.drawRoundRect(cup, 4, 4, paint((66, 40, 44)))
        for a, b, c in rng.random((16, 3)):
            u = (a + t * 1.9) % 1
            canvas.drawLine(62 + 34 * u + 5 * b, -60 + 78 * u * u, 63 + 35 * u + 5 * b, -52 + 78 * u * u, paint((196, 176, 196), 0.75 * pour, 2.2))
    canvas.restore()


# -- Kuro: the calico from the app, white with orange patches and one black ear

def kuro(canvas, x, t, ambient, dark, walk=0.0, facing=1, look=0.0, scale=1.25):
    def tone(c, lift=0.0):
        return lerp(np.array(c, float), np.array(ambient, float), dark - lift)
    white, shadow, orange, black = tone((244, 232, 228)), tone((176, 148, 156)), tone((226, 128, 62)), tone((44, 34, 40))
    canvas.save()
    canvas.translate(x, soil_line(x) + 2)
    canvas.scale(scale * facing, scale)
    canvas.drawOval(skia.Rect.MakeLTRB(-44, -4, 34, 6), paint((6, 3, 5), 0.45, blur=4))
    breath = 1 + 0.018 * math.sin(t * 2.2)
    body = skia.Path()
    tail = skia.Path()
    if walk > 0.5:
        step = t * 9
        for i, (lx, phase) in enumerate(((-24, 0), (18, math.pi), (-17, math.pi), (25, 0))):
            swing = 10 * math.sin(step + phase)
            canvas.drawLine(lx, -30, lx + swing, -3 - 4 * max(0, math.cos(step + phase)), paint(shadow if i < 2 else white, 1, 8.5))
        body.addOval(skia.Rect.MakeLTRB(-37, -52, 34, -20))
        head = (38, -58 + 1.5 * math.sin(step * 2))
        body.addOval(skia.Rect.MakeLTRB(14, -62, 42, -28))
        tail.moveTo(-32, -42)
        tail.cubicTo(-52, -48, -46, -74, -56 + 4 * math.sin(t * 3), -88)
    else:
        curl = 7 * math.sin(t * 1.4)
        tail.moveTo(-22, -6)
        tail.cubicTo(-46, 2, -58, -8, -56 - curl * 0.4, -26 - curl)
        body.moveTo(-26, 0)
        body.cubicTo(-46, -8, -34, -42, -12, -56)
        body.cubicTo(-2, -64, 14, -58, 17, -46)
        body.cubicTo(21, -30, 17, -14, 22, 0)
        body.close()
        head = (8, -72)
    canvas.drawPath(tail, paint(orange, 1, 9))
    canvas.scale(1, breath)
    canvas.drawPath(body, shaded(-64, 0, [tuple(white), tuple(white), tuple(shadow)], [0, 0.45, 1]))
    canvas.save()
    canvas.clipPath(body, doAntiAlias=True)
    canvas.drawOval(skia.Rect.MakeLTRB(-50, -44, -14, -8), paint(orange))
    canvas.drawOval(skia.Rect.MakeLTRB(-22, -66, -2, -44), paint(black))
    canvas.restore()
    if walk <= 0.5:
        canvas.drawLine(11, -26, 14, -4, paint(white, 1, 10))
        canvas.drawOval(skia.Rect.MakeLTRB(6, -8, 24, 1), paint(white))
        haunch = skia.Path()
        haunch.moveTo(-6, -2)
        haunch.cubicTo(-4, -22, -18, -28, -26, -22)
        canvas.drawPath(haunch, paint(shadow, 0.7, 2))
    canvas.translate(*head)
    canvas.rotate(-look)
    for ear, colour in (((-15, -8, -14, -29, 1, -16), orange), ((3, -16, 14, -29, 16, -8), black)):
        path = skia.Path()
        path.moveTo(*ear[:2])
        path.lineTo(*ear[2:4])
        path.lineTo(*ear[4:])
        path.close()
        canvas.drawPath(path, paint(colour))
        canvas.drawPath(path, paint(colour, 1, 3))
    skull = skia.Path()
    skull.addOval(skia.Rect.MakeLTRB(-19, -18, 19, 16))
    skull.addOval(skia.Rect.MakeLTRB(6, -4, 24, 13))
    canvas.drawPath(skull, paint(white))
    canvas.save()
    canvas.clipPath(skull, doAntiAlias=True)
    canvas.drawOval(skia.Rect.MakeLTRB(-26, -26, 3, 0), paint(orange))
    canvas.restore()
    eye = skia.Path()  # closed, content
    eye.moveTo(6, -2)
    eye.quadTo(10, 2.5, 14, -1)
    canvas.drawPath(eye, paint(black, 0.9, 1.7))
    canvas.drawOval(skia.Rect.MakeLTRB(21, 1, 25, 4.5), paint(tone((222, 120, 132))))
    canvas.restore()


def draw_sprout(canvas, t, p, fade):
    """The first green: two small leaves."""
    if p <= 0 or fade <= 0:
        return
    x, y, tall = SPOT, soil_line(SPOT) + 3, 46 * p
    bend = 3 * math.sin(t * 1.8)
    stem = skia.Path()
    stem.moveTo(x, y)
    stem.quadTo(x - 5, y - tall * 0.6, x + bend, y - tall)
    glow(canvas, x, y - tall, 90, (255, 190, 170), 0.30 * p * fade)
    canvas.drawPath(stem, paint((128, 142, 96), fade, 4.5))
    for side in (-1, 1):
        canvas.save()
        canvas.translate(x + bend, y - tall)
        canvas.rotate(side * (18 + 44 * p) + bend)
        canvas.scale(26 * p, 34 * p)
        leaf = skia.Path()
        leaf.moveTo(0, 0)
        leaf.cubicTo(-0.6, -0.4, -0.4, -0.9, 0, -1)
        leaf.cubicTo(0.4, -0.9, 0.6, -0.4, 0, 0)
        canvas.drawPath(leaf, paint((168, 182, 118) if side > 0 else (138, 156, 100), fade))
        canvas.drawLine(0, 0, 0, -0.8, paint((206, 212, 160), 0.6 * fade, 0.05))
        canvas.restore()


# ---------------------------------------------------------------- the film

def moments():
    s = voice()[1]
    return dict(rain=s[1] - 0.7, ten=s[1] - 0.4, night=s[2] - 0.5, leave=s[2] + 0.45, alone=s[3] - 1.05, under=s[3] - 0.5,
                back=s[4] - 0.45, seasons=s[4] + 1.3, dawn=s[5] - 0.5, bud=s[6] - 0.35, bloom=s[6] + 0.95, name=s[7] - 1.0)


VISITS = 4


def camera(t, m):
    """Hard cuts between shots, slow moves inside them. Each stop: x to centre on, screen height of the ground, zoom, how far down."""
    shots = [
        (0.0, (0.0, (585, 1190, 2.0, 0)), (1.7, (585, 1190, 2.2, 0))),
        (1.7, (1.7, (540, 1190, 1.12, 0)), (3.2, (540, 1190, 1.06, 0))),
        (m["ten"], (m["ten"], (590, 1180, 1.62, 0)), (m["night"] + 0.2, (610, 1180, 1.75, 0))),
        (m["night"] + 0.2, (m["night"] + 0.2, (540, 1190, 1.08, 0)), (m["alone"], (540, 1190, 1.0, 0))),
        (m["alone"], (m["alone"], (650, 1170, 2.1, 0)), (m["under"], (645, 1170, 2.0, 0)), (m["under"] + 1.5, (590, 1190, 1.0, 430)),
         (m["back"], (590, 1190, 1.05, 450))),
        (m["back"], (m["back"], (590, 1170, 1.95, 0)), (m["seasons"], (590, 1170, 2.15, 0))),
        (m["seasons"], (m["seasons"], (540, 1190, 1.0, 0)), (m["dawn"], (540, 1190, 1.05, 0))),
        (m["dawn"], (m["dawn"], (470, 1190, 1.26, 0)), (m["bud"], (500, 1190, 1.12, 0))),
        (m["bloom"], (m["bloom"], (555, 1190, 1.10, 0)), (m["name"], (540, 1190, 1.0, 0)), (m["name"] + 1.4, (540, 1190, 1.0, -270))),
    ]
    return key(t, *[shot for shot in shots if shot[0] <= t][-1][1:])


def draw(canvas, t):
    m = moments()
    s = voice()[1]
    cycle = min(float(np.interp(t, (m["back"], m["seasons"], m["dawn"]), (0, 1, VISITS))), VISITS - 1e-4) if m["back"] <= t < m["dawn"] else None
    # Sky: top, middle, horizon.
    dusk, storm = ((20, 11, 20), (74, 26, 44), (176, 82, 88)), ((10, 9, 14), (26, 21, 31), (58, 42, 54))
    night, dawn = ((7, 7, 14), (19, 14, 27), (52, 30, 46)), ((26, 14, 28), (104, 40, 62), (226, 128, 118))
    morning = (44, 20, 38), (158, 66, 86), (246, 170, 146)
    sky = key(t, (1.3, dusk), (m["rain"] + 0.4, storm), (m["night"], storm), (m["night"] + 0.9, night), (m["dawn"] - 0.3, night),
              (m["dawn"] + 1.3, dawn), (m["bloom"] + 0.8, morning))
    if cycle is not None:  # quick days: each one lightens and darkens gently
        day = 0.5 - 0.5 * math.cos(2 * math.pi * (cycle % 1))
        sky = lerp(np.array(night, float), np.array(dusk, float), 0.15 + 0.62 * day)
    if m["bud"] <= t < m["bloom"]:
        return draw_first_flower(canvas, t, sky)
    middle, ground, zoom, down = (float(v) for v in camera(t, m))
    pan = lambda depth: down * depth

    canvas.drawPaint(shaded(0, GROUND - down * 0.35, sky, [0, 0.52, 1]))
    stars = float(key(t, (m["night"], 0), (m["night"] + 1, 1), (m["dawn"], 1), (m["dawn"] + 1, 0)))
    if stars > 0.01:
        for a, b, c in np.random.default_rng(2).random((150, 3)):
            tw = 0.55 + 0.45 * math.sin(t * (1 + 2 * c) + a * 40)
            canvas.drawCircle(a * W, b * 900 - pan(0.30), 0.9 + 1.7 * c * c, paint((255, 232, 226), stars * tw * 0.75))
    canvas.save()
    canvas.translate(CX, ground)
    canvas.scale(zoom, zoom)
    canvas.translate(-middle, -GROUND)
    far = skia.Paint()  # the distance goes out of focus in close shots
    if zoom > 1.3:
        far.setImageFilter(skia.ImageFilters.Blur((zoom - 1) * 5, (zoom - 1) * 5))
    canvas.saveLayer(None, far)

    # The burgundy sun: sets on day one, rises behind the tree on the last.
    if t < m["rain"] + 0.4:
        sx, sy, sr, sa = 770, float(key(t, (0.0, 985.0), (m["rain"] + 0.3, 1230.0))), 120, 1.0
    elif cycle is not None:
        u = cycle % 1
        sx, sy, sr, sa = 90 + 900 * u, 1160 - 420 * math.sin(math.pi * u), 62, 0.9 * math.sin(math.pi * u) ** 0.5
    elif t >= m["dawn"]:
        sx, sy, sr, sa = SPOT, float(key(t, (m["dawn"], 1330.0), (m["bloom"] + 2.2, 850.0))), 300, 1.0
    else:
        sa = 0
    if sa > 0.01:
        sy -= pan(0.4)
        glow(canvas, sx, sy, sr * 3.1, (214, 76, 92), 0.50 * sa)
        canvas.drawCircle(sx, sy, sr, skia.Paint(AntiAlias=True, Dither=True, Alphaf=sa, Shader=skia.GradientShader.MakeLinear(
            [(sx, sy - sr), (sx, sy + sr)], [rgb((190, 54, 82)), rgb((150, 42, 72)), rgb((222, 104, 96))], [0, 0.45, 1])))

    # Hills in mist, with other people's lights.
    for layer in range(4):
        near = layer / 3
        top = 985 + 52 * layer - pan(0.45 + 0.4 * near)
        path = skia.Path()
        path.moveTo(-200, 2100)
        for x in range(-200, W + 201, 24):
            path.lineTo(x, top - 74 * (1 - 0.55 * near) * (math.sin(x * (0.0042 + 0.0011 * layer) + layer * 2.1) + 0.45 * math.sin(x * 0.0113 + layer * 4.7)))
        path.close()
        front = lerp(sky[2] * 0.52, np.array((13, 8, 12), float), 0.25 + 0.68 * near)
        mist = lerp(front, sky[2], 0.36 * (1 - near * 0.6))
        canvas.drawPath(path, shaded(top - 100, top + 190, [front, mist]))
    lit = float(key(t, (m["rain"], 0), (m["night"] + 0.5, 1)))
    if lit > 0.01 and t < m["back"]:
        for i, (a, b, c) in enumerate(np.random.default_rng(31).random((LIGHTS, 3))):
            on = lit * (1 - float(ease((t - light_out(i)) / 0.28)))
            if on > 0.01:
                lx, ly = 50 + 980 * ((i * 7 % LIGHTS) + a * 0.7) / LIGHTS, 985 + 150 * b - pan(0.7)
                on *= 0.9 + 0.1 * math.sin(t * 6 + i)
                glow(canvas, lx, ly, 46, WARM, 0.55 * on)
                canvas.drawRoundRect(skia.Rect.MakeXYWH(lx - 4, ly - 5, 8, 10), 2, 2, paint((255, 216, 160), on))

    canvas.restore()
    canvas.translate(0, -down)

    # The tree. It takes over from the sprout after the first visit, and is bare until that morning.
    size = float(key(t, (m["seasons"], 0.0), (m["dawn"] - 0.1, 0.92), (m["bloom"], 1.0)))
    g = float(key(t, (m["seasons"], 0.0), (m["dawn"] + 0.6, 1.0)))
    trunk = (SPOT, soil_line(SPOT) + 8)
    if g > 0:
        scale = (0.16 + 0.84 * size) * 1.02
        draw_branches(canvas, tree(), g, scale, *trunk, (25, 13, 19))
        draw_branches(canvas, tree(), g, scale, trunk[0] + 4 * scale, trunk[1], (118, 48, 62), 0.45, 0.22, deepest=2)
        opening = (t - m["bloom"] + 0.75) / 2.4
        if opening > 0:
            draw_blossoms(canvas, opening, scale, *trunk, t)

    # The ground, cut open.
    earth = skia.Path()
    earth.moveTo(-200, 2900)
    for x in range(-200, W + 201, 12):
        earth.lineTo(x, soil_line(x))
    earth.lineTo(W + 200, 2900)
    earth.close()
    canvas.drawPath(earth, shaded(GROUND, GROUND + 1150, [(38, 21, 26), (24, 13, 18), (11, 7, 10)], [0, 0.35, 1]))
    rng = np.random.default_rng(17)
    for k in range(6):
        line = skia.Path()
        for x in range(-200, W + 201, 24):
            y = GROUND + 85 + 165 * k + 16 * math.sin(x * 0.006 + k * 1.9) + 8 * math.sin(x * 0.019 + k)
            line.lineTo(x, y) if x > -200 else line.moveTo(x, y)
        canvas.drawPath(line, paint((92, 52, 58), 0.20, 2.4))
    for a, b, c, d in rng.random((90, 4)):
        x, y, r = a * 1300 - 110, GROUND + 50 + b * 1000, 3 + 17 * c ** 3
        if abs(x - SPOT) + abs(y - SEED[1]) > 60:
            canvas.drawOval(skia.Rect.MakeXYWH(x, y, r * 2.3, r * 1.5), paint(lerp(np.array((48, 29, 34)), np.array((74, 45, 49)), d), 0.65))
    canvas.drawPath(earth, paint(lerp(sky[2] * 0.6, np.array((70, 34, 42)), 0.4), 0.9, 3))

    # Roots and seed.
    rg = float(key(t, (s[3] + 0.55, 0.0), (m["back"] + 0.5, 1.0)))
    if rg > 0:
        canvas.save()
        canvas.clipPath(earth, doAntiAlias=True)
        calm = 1 - 0.55 * float(ease((t - m["back"]) / 1.0))
        beat = 0.72 + 0.28 * math.sin((t - s[3]) * 2 * math.pi / 1.05) ** 2
        draw_branches(canvas, roots(), rg, 1.18, *SEED, (170, 48, 82), 0.30 * beat * calm, 2.2, 14, 1, plus=True)
        draw_branches(canvas, roots(), rg, 1.18, *SEED, lerp(np.array((96, 50, 60)), np.array((206, 122, 134)), calm), 1.0, 0.62)
        for b in roots():  # light running out to the tips
            if b.depth <= 1 and rg > b.born + b.life:
                u = ((t * 0.75 - b.depth * 0.33) % 1) * 9
                i = min(int(u), 8)
                x, y = b.points[i] + (b.points[i + 1] - b.points[i]) * (u - i)
                glow(canvas, SEED[0] + x * 1.18, SEED[1] + y * 1.18, 22, (255, 206, 196), 0.6 * calm)
        canvas.restore()
    p = (t - 0.30) / (SEED_LANDS - 0.30)
    if p < 1:  # falling from the traveller's hand
        q = float(np.clip(p, 0, 1))
        seed = (lerp(SPOT - 14, SPOT, q), lerp(soil_line(SPOT) - 180, soil_line(SPOT) - 6, q * q))
    else:
        sink = float(ease((t - SEED_LANDS) / 0.9))
        seed = (SPOT, lerp(soil_line(SPOT) - 6, SEED[1], sink))
    fade = (1 - 0.8 * float(ease((t - m["back"]) / 1.2)))
    if fade > 0.01:
        pulse = 0.8 + 0.2 * math.sin(t * 3.2)
        glow(canvas, *seed, 78, (232, 84, 112), 0.85 * pulse * fade)
        canvas.save()
        canvas.translate(*seed)
        canvas.rotate(24)
        canvas.drawOval(skia.Rect.MakeLTRB(-9, -13, 9, 13), paint((244, 168, 170), fade))
        canvas.drawOval(skia.Rect.MakeLTRB(-5, -10, 1, 0), paint((255, 226, 218), 0.8 * fade))
        canvas.restore()

    # Grass, with the wind in it.
    for a, b, c in np.random.default_rng(9).random((230, 3)):
        x = a * (W + 240) - 120
        if abs(x - SPOT) < 46:
            continue
        y, tall = soil_line(x) + 3, 9 + 24 * b
        lean = 5 * math.sin(t * 1.5 + x * 0.012) + 9 * (c - 0.5)
        blade = skia.Path()
        blade.moveTo(x, y)
        blade.quadTo(x + lean * 0.3, y - tall * 0.6, x + lean, y - tall)
        canvas.drawPath(blade, paint(lerp(sky[2] * 0.22, np.array((20, 11, 15)), 0.6), 1, 2.6))

    if t >= m["back"]:
        draw_sprout(canvas, t, float(ease((t - m["back"] - 0.45) / 1.0)), 1 - float(ease((t - m["seasons"] - 0.25) / 0.4)))

    # The cat comes in the rain, and stays.
    night_fur = float(key(t, (m["rain"], 0.38), (m["night"] + 0.9, 0.44), (m["dawn"], 0.40), (m["dawn"] + 1.2, 0.20)))
    if m["ten"] <= t < m["dawn"]:
        arrive = (t - m["ten"] - 0.35) / 1.5
        kuro(canvas, lerp(960, 705, min(max(arrive, 0), 1)), t, sky[1], night_fur, walk=float(arrive < 1), facing=-1, look=6 * math.sin(t * 0.8))
    elif t >= m["dawn"]:
        kuro(canvas, 205, t, sky[1], night_fur, look=4 + 12 * float(ease((t - m["bloom"]) / 0.8)))

    # The traveller plants, waits, gives up with the others, and comes back.
    if t < m["ten"]:
        gone = float(ease((t - 2.0) / 1.2))
        traveller(canvas, 512 - 260 * gone, t, 1 - float(ease((t - m["ten"] + 0.5) / 0.4)), walk=gone * (1 - gone) * 4, lean=5 * (1 - gone))
    elif t < m["leave"]:
        come = float(ease((t - m["ten"]) / 1.1))
        traveller(canvas, lerp(330, 470, come), t, walk=min(1, 4 * come * (1 - come)), lean=6 * come)
    elif t < m["alone"]:
        away = (t - m["leave"]) / (m["alone"] - m["leave"])
        x = lerp(470, -190, away ** 1.25)
        canvas.save()  # turned around
        canvas.translate(2 * x, 0)
        canvas.scale(-1, 1)
        traveller(canvas, x, t, walk=min(1, away * 6), lean=7)
        canvas.restore()
    elif cycle is not None:
        u, day = cycle % 1, int(cycle)
        there = 1.0 if day == 0 else float(ease(u / 0.16))
        there *= 1 - float(ease((u - 0.86) / 0.14)) if day else 1.0
        come = float(ease(u / (0.55 if day == 0 else 0.35)))
        x = 440 - 12 * day - (230 if day == 0 else 70) * (1 - come)
        traveller(canvas, x, t, there, walk=min(1, 4 * come * (1 - come)), lean=5 * come, pour=float(ease((u - 0.55) / 0.12)) if day in (0, 2) and u < 0.9 else 0)
    elif t >= m["dawn"]:
        traveller(canvas, 325, t, seated=1.0, lean=-5, light=1 - 0.6 * float(ease((t - m["bloom"]) / 1.5)), rim=(240, 140, 130))

    if t > m["bloom"]:
        draw_petals(canvas, t, m["bloom"] + 0.2, 130, 1.0)

    # Weather over everything: rain on day ten, then rain, leaves and snow on the visits.
    rain = float(ease((t - m["rain"]) / 0.5) * (1 - ease((t - m["night"]) / 0.7)))
    snow = 0.0
    if cycle is not None:
        gate = float(np.clip(math.sin(math.pi * (cycle % 1)) * 1.6, 0, 1))
        rain, snow = (gate * 0.9 if int(cycle) == 1 else rain), (gate if int(cycle) == 3 else 0.0)
        if int(cycle) == 2:
            for a, b, c in np.random.default_rng(14).random((46, 3)):
                x = (a * 1500 + t * (620 + 420 * c)) % 1500 - 200
                canvas.save()
                canvas.translate(x, 420 + 760 * b + 30 * math.sin(t * 4 + a * 9))
                canvas.rotate(t * 260 + a * 360)
                canvas.drawOval(skia.Rect.MakeLTRB(-9, -4, 9, 4), paint((170, 78, 66), gate * 0.85))
                canvas.restore()
    if rain > 0.01:
        for a, b, c in np.random.default_rng(15).random((210, 3)):
            y = (b * 1500 + t * (1500 + 700 * c)) % 1500 - 160
            x = a * 1300 - 60 - y * 0.10
            if y < soil_line(x):
                canvas.drawLine(x, y, x - 5, y + 34 + 26 * c, paint((206, 188, 206), rain * (0.10 + 0.20 * c), 1.8))
            elif c > 0.5:
                canvas.drawOval(skia.Rect.MakeXYWH(x - 8, soil_line(x) - 3, 16, 4), paint((206, 188, 206), rain * 0.22, 1.4))
    if snow > 0.01:
        for a, b, c in np.random.default_rng(16).random((170, 3)):
            y = (b * 1400 + t * (130 + 160 * c)) % 1400 - 120
            if y < GROUND:
                canvas.drawCircle((a * 1200 + 40 * math.sin(t * 1.2 + b * 9)) % 1200 - 60, y, 2 + 4.5 * c, paint((248, 232, 234), snow * (0.4 + 0.5 * c)))
    canvas.restore()


CX = W / 2


@lru_cache
def words(text):
    """The line as an alpha mask, inside the part of a reel the interface never covers."""
    mask = Image.new("L", STORY, 0)
    d = ImageDraw.Draw(mask)
    f = font("serif-italic", 74, "Regular Italic")
    for i, line in enumerate(text.split("\n")):
        fit = f if d.textlength(line, font=f) <= 680 else font("serif-italic", int(74 * 680 / d.textlength(line, font=f)), "Regular Italic")
        d.text((CX, 330 + 96 * i), line, font=fit, fill=255, anchor="mm")
    return mask


@lru_cache
def shade(text):
    """A soft darkness behind the line, so it reads over a bright sky."""
    return np.clip(np.asarray(words(text).filter(ImageFilter.GaussianBlur(26)), np.float32) / 127, 0, 1)[..., None]


@lru_cache
def mark():
    """The wordmark in two parts, and where its dot sits."""
    big, small = Image.new("L", STORY, 0), Image.new("L", STORY, 0)
    d = ImageDraw.Draw(big)
    f = font("sans", 92, "Semibold")
    total = sum(d.textlength(c, font=f) for c in "NAGISEN") + 30 * 6
    tracked(d, (CX + 20, 400), "NAGISEN", f, 255, 30)
    ImageDraw.Draw(small).text((CX, 525), "The art of quiet progress.", font=font("serif-italic", 50, "Regular Italic"), fill=235, anchor="mm")
    tracked(ImageDraw.Draw(small), (CX, 615), "COMING TO IPHONE", font("sans", 25, "Medium"), 205, 8)
    as_mask = lambda m: np.asarray(m, np.float32)[..., None] / 255
    return as_mask(big), as_mask(small), (CX + 20 - total / 2 - 44, 400.0)


GRAIN = [np.random.default_rng(i).normal(0, 1, (H, W, 1)).astype(np.float32) for i in range(6)]
CREAM = np.array(INK, np.float32)


def frame(index):
    t = index / FPS
    clips, starts = voice()
    m = moments()
    surface = skia.Surface(W, H)
    with surface as canvas:
        canvas.clear(skia.Color(8, 7, 8))
        draw(canvas, t)
        if t > m["name"]:  # one last petal settles as the dot of the name
            dx, dy = mark()[2]
            p = float(ease((t - m["name"]) / 1.5))
            x, y = lerp(820, dx, p) + 60 * math.sin(p * 5) * (1 - p), lerp(760, dy, p)
            glow(canvas, x, y, 90, (244, 120, 146), 0.6)
            canvas.save()
            canvas.translate(x, y)
            canvas.rotate(500 * (1 - p))
            canvas.drawOval(skia.Rect.MakeLTRB(-lerp(26, 12, p), -12, lerp(26, 12, p), 12), paint(ROSE))
            canvas.restore()
        if m["back"] < t < m["bud"]:  # the days go by
            day = int(round(float(key(t, (m["back"], 11.0), (m["dawn"], 99.0), (m["dawn"] + 0.35, 100.0)))))
            a = float(ease((t - m["back"] - 0.3) / 0.4) * (1 - ease((t - m["bud"] + 0.35) / 0.35)))
            label = skia.Font(skia.Typeface("SF Pro"), 34)
            label.setSubpixel(True)
            text = f"Day {day}"
            canvas.drawString(text, CX - label.measureText(text) / 2, 262, label, paint(PALE, 0.9 * a))
    img = surface.toarray(colorType=skia.kRGBA_8888_ColorType)[..., :3].astype(np.float32)
    for clip, start, after, (_, shown, _) in zip(clips, starts, starts[1:] + [SECONDS], LINES):
        if not shown:
            continue
        end = min(start + len(clip) / RATE + 0.45, after - 0.5)
        inn = 1.0 if start == starts[0] else ease((t - start + 0.15) / 0.5)  # the first line is up from the first frame
        a = float(inn * (1 - ease((t - end) / 0.35)))
        if a <= 0.003:
            continue
        soft = words(shown).filter(ImageFilter.GaussianBlur(9 * (1 - a))) if a < 0.99 else words(shown)
        mask = np.asarray(soft, np.float32)[..., None] / 255 * a
        img = img * (1 - 0.5 * a * shade(shown))
        img = img * (1 - mask) + CREAM * mask
    big, small, _ = mark()
    img += (CREAM - img) * big * float(ease((t - starts[7] + 0.35) / 0.8))
    img += (CREAM - img) * small * float(ease((t - starts[8] + 0.2) / 0.8))
    img += GRAIN[index % len(GRAIN)] * (1.7 + 0.016 * img.mean(2, keepdims=True))
    img *= 1 - float(ease((t - SECONDS + 0.75) / 0.7))
    return np.clip(img, 0, 255).astype(np.uint8).tobytes()


def film():
    mix()
    total = int(SECONDS * FPS)
    encode = subprocess.Popen(
        ["ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
         "-i", OUT / "bloom-mix.wav", "-af", f"volume={gain():.2f}dB,alimiter=limit=0.82:level=false", "-ar", str(RATE),
         "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,"
         "setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709", "-c:v", "libx264", "-preset", "medium", "-crf", "19",
         "-maxrate", "14M", "-bufsize", "28M", "-c:a", "aac", "-b:a", "192k", "-t", str(SECONDS), "-movflags", "+faststart", OUT / "bloom.mp4"],
        stdin=subprocess.PIPE)
    with Pool(5) as pool:
        for i, data in enumerate(pool.imap(frame, range(total), chunksize=4)):
            encode.stdin.write(data)
            if i % 150 == 0:
                print(f"{i}/{total}", flush=True)
    encode.stdin.close()
    if encode.wait():
        sys.exit("ffmpeg failed")
    Image.frombytes("RGB", STORY, frame(int((moments()["bloom"] + 1.5) * FPS))).save(OUT / "bloom-cover.jpg", quality=94)


if __name__ == "__main__":
    args = sys.argv[1:]
    if args[:1] == ["voice"]:
        speak(args[1])
        clips, starts = voice()
        for (said, *_), clip, start in zip(LINES, clips, starts):
            print(f"{start:5.2f}s  {len(clip) / RATE:4.2f}s  {said}")
    elif args:
        times = [float(a) for a in args]
        with Pool(5) as pool:
            for t, data in zip(times, pool.imap(frame, [int(t * FPS) for t in times])):
                Image.frombytes("RGB", STORY, data).save(OUT / f"bloom-{t:04.1f}.jpg", quality=90)
    else:
        film()
