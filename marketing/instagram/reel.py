"""Renders the 30-second NAGISEN teaser reel: voice, music and picture, into out/reel.mp4.

    python3 reel.py voice DIR     # speaks the lines; DIR holds kokoro-v1.0.onnx and voices-v1.0.bin
    python3 reel.py               # mixes the sound and renders the film
    python3 reel.py 3.2 14 27     # only these moments, as out/reel-00.0.jpg

Needs ffmpeg and: pip install kokoro-onnx soundfile numpy scipy pillow
"""
import subprocess
import sys
from functools import lru_cache
from multiprocessing import Pool
from pathlib import Path

import numpy as np
import soundfile as sf
from PIL import Image, ImageDraw, ImageFilter
from scipy.signal import butter, fftconvolve, resample_poly, sosfilt

from render import BLACK, INK, STORY, WINE, fill, font, grade, tracked

HERE = Path(__file__).parent
OUT = HERE / "out"
MUSIC = HERE.parent.parent / "NAGISEN" / "card_tide.m4a"
W, H = STORY
FPS, SECONDS, RATE = 30, 30.0, 48000

# What is said, what is shown (six words at most per line), and the pause after it in seconds.
LINES = [
    ("Nobody claps for you... at five in the morning.", "Nobody claps for you\nat five in the morning.", 0.7),
    ("No one sees the repetition.", "No one sees\nthe repetition.", 1.0),
    ("No one hears you breathe.", "No one hears\nyou breathe.", 1.1),
    ("Come closer.", "Come closer.", 1.3),
    ("Progress... makes no sound.", "Progress\nmakes no sound.", 1.0),
    ("It shows, later.", "It shows later.", 1.2),
    ("Something quiet... is coming.", "Something quiet\nis coming.", 1.2),
    ("/nˈɑːɡisˌɛn./", None, 1.5),  # between slashes: phonemes, so the name comes out soft
    ("Until morning.", "Until morning.", 0.9),  # plays straight back into "five in the morning"
]


# ---------------------------------------------------------------- sound

def speak(models):
    from kokoro_onnx import Kokoro
    kokoro = Kokoro(f"{models}/kokoro-v1.0.onnx", f"{models}/voices-v1.0.bin")
    # Mostly the breathy voice, warmed with a fuller one.
    blend = 0.72 * kokoro.get_voice_style("af_nicole") + 0.28 * kokoro.get_voice_style("af_bella")
    OUT.mkdir(exist_ok=True)
    for i, (said, _, _) in enumerate(LINES):
        audio, rate = kokoro.create(said.strip("/"), voice=blend, speed=0.82, lang="en-us", is_phonemes=said[0] == "/")
        loud = np.flatnonzero(np.abs(audio) > 0.01)
        sf.write(OUT / f"reel-voice-{i}.wav", audio[max(loud[0] - 600, 0):loud[-1] + 3600], rate)


@lru_cache
def voice():
    """Each line at RATE, and the second it starts: the pauses stretch so the reel lasts exactly SECONDS."""
    clips = []
    for i in range(len(LINES)):
        audio, rate = sf.read(OUT / f"reel-voice-{i}.wav")
        clips.append(resample_poly(audio, RATE, rate))
    first = 0.35
    spoken = sum(len(c) for c in clips) / RATE
    stretch = (SECONDS - first - spoken) / sum(pause for *_, pause in LINES)
    assert stretch > 0.4, "the lines are too long for the reel"
    starts, t = [], first
    for clip, (*_, pause) in zip(clips, LINES):
        starts.append(t)
        t += len(clip) / RATE + pause * stretch
    return clips, starts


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
    speech = np.stack([dry + 0.20 * r for r in room], 1)

    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", MUSIC, "-f", "f32le", "-ac", "2", "-ar", str(RATE), "-"],
                         capture_output=True, check=True).stdout
    track = np.frombuffer(raw, np.float32).reshape(-1, 2)
    fade = 2 * RATE
    ramp = np.sqrt(np.linspace(0, 1, fade))[:, None]
    music = np.zeros((n + len(track), 2))
    at = 0
    while at < n:
        part = track.copy()
        if at:
            part[:fade] *= ramp
        part[-fade:] *= ramp[::-1]
        music[at:at + len(part)] += part
        at += len(part) - fade
    music = music[:n] / np.sqrt(np.mean(music[:n] ** 2)) * 0.05
    # The music steps back while she speaks and swells a little for the sunrise.
    env = sosfilt(butter(1, 1.6, "low", fs=RATE, output="sos"), (np.abs(dry) > 0.01).astype(float))
    t = np.arange(n) / RATE
    level = (1 - 0.45 * np.clip(env, 0, 1)) * (1 + 0.5 * ease((t - starts[5]) / 5))
    edges = np.clip(t / 0.25, 0, 1) * np.clip((SECONDS - t) / 0.5, 0, 1)
    out = (speech + music * level[:, None]) * edges[:, None]
    sf.write(OUT / "reel-mix.wav", out / max(1, np.abs(out).max() / 0.95), RATE)


# ---------------------------------------------------------------- picture

def ease(x):
    x = np.clip(x, 0, 1)
    return x * x * (3 - 2 * x)


YY, XX = np.mgrid[0:H, 0:W].astype(np.float32)
CX, HORIZON = W / 2, 1130.0
LIGHT, WINE_F, DEEP = (np.array(c, np.float32) for c in ((156, 50, 82), WINE, (78, 22, 41)))


def sun(cx, cy, r, glow=1.0):
    """The NAGISEN sun with its halo, as light on black."""
    d = np.hypot(XX - cx, YY - cy)
    x = np.clip(np.hypot(XX - cx, YY - (cy - r * 0.2)) / (r * 1.2), 0, 1)[..., None]
    disc = np.where(x < 0.55, LIGHT + (WINE_F - LIGHT) * (x / 0.55), WINE_F + (DEEP - WINE_F) * ((x - 0.55) / 0.45))
    edge = np.clip(r - d + 0.5, 0, 1)[..., None]
    halo = np.exp(-np.maximum(d - r, 0) / (r * 0.75 + 40))[..., None] * WINE_F * 0.42 * glow
    return disc * edge + halo * (1 - edge)


def seascape(cy, r, t, glow=1.0):
    """The sun over still water: the lower half is its reflection, broken by slow ripples."""
    frame = sun(CX, cy, r, glow)
    top = int(HORIZON)
    depth = np.arange(1, H - top + 1, dtype=np.float32)
    near = depth / (H - top)
    wave = (np.sin(depth * 0.55 / (0.25 + near) + t * 1.7) + 0.6 * np.sin(depth * 0.21 / (0.3 + near) - t * 1.1)) * (3 + 46 * near)
    rows = np.clip(HORIZON - depth * 1.25, 0, H - 1).astype(int)
    cols = np.clip(XX[:len(depth)] + wave[:, None], 0, W - 1).astype(int)
    water = frame[rows[:, None], cols]
    glint = 0.62 + 0.38 * np.sin(depth[:, None] * 0.9 / (0.3 + near[:, None]) + np.sin(XX[:len(depth)] * 0.006 + t * 0.6) * 2.4 + t * 1.3)
    frame[top:] = water * (glint * (0.62 - 0.42 * near[:, None]))[..., None]
    line = np.exp(-np.abs(YY[:, :1] - HORIZON) / 1.1) * np.exp(-((XX - CX) / 420) ** 2)
    return frame + line[..., None] * np.array((150, 118, 118), np.float32) * min(glow, 1)


@lru_cache
def photo():
    return Image.open(HERE / "photos" / "01-dumbbells.jpg").convert("RGB")


@lru_cache
def closeup(index):
    """A dark graded close-up, a little larger than the frame so the camera can drift."""
    x, y, span = ((0.30, 0.41, 0.46), (0.40, 0.67, 0.42), (0.80, 0.58, 0.42))[index]
    src = photo()
    cw = span * src.width
    ch = cw * H / W
    left, top = np.clip(x * src.width - cw / 2, 0, src.width - cw), np.clip(y * src.height - ch / 2, 0, src.height - ch)
    crop = src.crop((int(left), int(top), int(left + cw), int(top + ch)))
    big = fill(crop, (round(W * 1.16), round(H * 1.16)), (0.5, 0.5))
    return grade(big, "wine", keep=0.08, crush=0.10)


def dumbbells(index, t, length, light):
    """A slow push in while one lamp drifts across."""
    p = ease(t / length)
    zoom = 1.0 - 0.10 * p
    src = closeup(index)
    cw, ch = src.width * zoom, src.height * zoom
    ox = (src.width - cw) * (0.2 + 0.6 * p)
    oy = (src.height - ch) * 0.5
    image = src.resize((W, H), Image.Resampling.BICUBIC, box=(ox, oy, ox + cw, oy + ch))
    lx, ly = W * (0.30 + 0.46 * p), H * 0.45
    lamp = 0.12 + 1.6 * np.exp(-(((XX - lx) / 400) ** 2 + ((YY - ly) / 520) ** 2))
    return np.asarray(image, np.float32) * lamp[..., None] * light


def stillness(t, length):
    """A voice line that settles until it is the horizon."""
    calm = 1 - ease(t / (length * 0.72))
    x = np.arange(W, dtype=np.float32)
    body = np.exp(-((x - CX) / 260) ** 2)
    y = HORIZON + calm * body * 150 * (np.sin(x * 0.045 + t * 7) * 0.6 + np.sin(x * 0.083 - t * 9.5) * 0.4)
    slope = np.sqrt(1 + np.gradient(y) ** 2)
    d = np.abs(YY - y) / slope
    spread = np.exp(-((x - CX) / 420) ** 2)
    return ((np.exp(-(d / 1.4) ** 2) * 190 + np.exp(-d / 20) * 34) * spread)[..., None] * np.array((1.0, 0.62, 0.70), np.float32)


@lru_cache
def words(text):
    """The line as an alpha mask, inside the part of a reel the interface never covers."""
    mask = Image.new("L", STORY, 0)
    d = ImageDraw.Draw(mask)
    f = font("serif-italic", 74, "Regular Italic")
    lines = text.split("\n")
    for i, line in enumerate(lines):
        assert d.textlength(line, font=f) <= 2 * (W - 230 - CX) + 60, f"too wide: {line}"
        d.text((CX, 430 + 96 * i), line, font=f, fill=255, anchor="mm")
    return mask


@lru_cache
def shade(text):
    """A soft darkness behind the line, so it reads over the photo and the sun."""
    return np.clip(np.asarray(words(text).filter(ImageFilter.GaussianBlur(26)), np.float32) / 127, 0, 1)[..., None]


@lru_cache
def mark():
    """The wordmark, and where its dot sits."""
    mask = Image.new("L", STORY, 0)
    d = ImageDraw.Draw(mask)
    f = font("sans", 92, "Semibold")
    total = sum(d.textlength(c, font=f) for c in "NAGISEN") + 30 * 6
    tracked(d, (CX + 20, 900), "NAGISEN", f, 255, 30)
    tracked(d, (CX, 1010), "THE ART OF QUIET PROGRESS", font("sans", 24, "Regular"), 150, 7)
    return np.asarray(mask, np.float32)[..., None] / 255, (CX + 20 - total / 2 - 44, 900.0)


def picture(t):
    _, starts = voice()
    cut = [0.0] + [s - 0.45 for s in starts[1:]] + [SECONDS]
    k = next(i for i in range(len(LINES)) if t < cut[i + 1] or i == len(LINES) - 1)
    u, length = t - cut[k], cut[k + 1] - cut[k]
    if k == 0:
        return dumbbells(0, u, length, 1)
    if k == 1:  # the same picture, again and again
        beat = length / 3
        i = min(int(u / beat), 2)
        v = u - i * beat
        return dumbbells((1, 2, 0)[i], v, beat, ease(v / 0.18) * (1 - 0.85 * ease((v - beat + 0.3) / 0.3)))
    if k == 2:  # in, and out
        breath = 0.5 - 0.5 * np.cos(2 * np.pi * u / length)
        return sun(CX, 960, 120 + 95 * breath, 0.7 + 0.9 * breath) * ease(u / 0.5)
    if k == 3:  # she comes closer until there is nothing else
        r = 120 * np.exp(ease(u / length) * np.log(1500 / 120))
        return sun(CX, 960, r, 0.7) * (1 - ease((u - length + 0.7) / 0.7))
    if k == 4:
        return stillness(u, length) * ease(u / 0.35)
    rise_from, rise = cut[5], cut[7] - cut[5]
    if k in (5, 6):
        p = ease((t - rise_from) / rise)
        return seascape(HORIZON + 215 - 400 * p, 205, t, 0.35 + 0.75 * p)
    text, (dx, dy) = mark()
    if k == 7:  # the sun becomes the dot of the name
        p = ease(u / 1.25)
        r = 205 * (12 / 205) ** p
        frame = sun(CX + (dx - CX) * p, HORIZON - 185 + (dy - HORIZON + 185) * p, r, 1.1 - 0.5 * p)
        return frame + text * np.array(INK, np.float32) * ease((u - 0.75) / 0.9)
    gone = 1 - ease(u / 0.7)
    dark = 1 - ease((u - length + 0.55) / 0.5)
    return (sun(dx + (CX - dx) * ease((u - 0.6) / 1.5), dy, 12, 0.6) + text * np.array(INK, np.float32) * gone) * dark


GRAIN = [np.random.default_rng(i).normal(0, 1, (H, W, 1)).astype(np.float32) for i in range(6)]


def frame(index):
    t = index / FPS
    clips, starts = voice()
    img = picture(t) + np.array(BLACK, np.float32)
    for clip, start, (_, shown, _) in zip(clips, starts, LINES):
        if not shown:
            continue
        end = start + len(clip) / RATE + 0.35
        # The first line is there from the first frame, for people scrolling past.
        inn = 1.0 if start == starts[0] else ease((t - start + 0.15) / 0.55)
        a = float(inn * (1 - ease((t - end) / 0.35)))
        if a <= 0.003:
            continue
        soft = words(shown).filter(ImageFilter.GaussianBlur(9 * (1 - a))) if a < 0.99 else words(shown)
        img = img * (1 - 0.55 * a * shade(shown))
        m = np.asarray(soft, np.float32)[..., None] / 255 * a
        img = img * (1 - m) + np.array(INK, np.float32) * m
    img += GRAIN[index % len(GRAIN)] * (2.2 + 0.02 * img.mean(2, keepdims=True))
    return np.clip(img, 0, 255).astype(np.uint8).tobytes()


def film():
    mix()
    total = int(SECONDS * FPS)
    encode = subprocess.Popen(
        ["ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
         "-i", OUT / "reel-mix.wav", "-af", "loudnorm=I=-14:TP=-1.5:LRA=11", "-ar", str(RATE),
         "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,"
         "setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709", "-c:v", "libx264", "-preset", "medium", "-crf", "18", "-maxrate", "14M", "-bufsize", "28M",
         "-c:a", "aac", "-b:a", "192k", "-t", str(SECONDS), "-movflags", "+faststart", OUT / "reel.mp4"],
        stdin=subprocess.PIPE)
    with Pool(4) as pool:
        for i, data in enumerate(pool.imap(frame, range(total), chunksize=4)):
            encode.stdin.write(data)
            if i % 150 == 0:
                print(f"{i}/{total}", flush=True)
    encode.stdin.close()
    if encode.wait():
        sys.exit("ffmpeg failed")
    Image.frombytes("RGB", STORY, frame(int((voice()[1][7] + 1.6) * FPS))).save(OUT / "reel-cover.jpg", quality=94)


if __name__ == "__main__":
    args = sys.argv[1:]
    if args[:1] == ["voice"]:
        speak(args[1])
        clips, starts = voice()
        for (said, *_), clip, start in zip(LINES, clips, starts):
            print(f"{start:5.2f}s  {len(clip) / RATE:4.2f}s  {said}")
    elif args:
        times = [float(a) for a in args]
        with Pool(4) as pool:
            for t, data in zip(times, pool.imap(frame, [int(t * FPS) for t in times])):
                Image.frombytes("RGB", STORY, data).save(OUT / f"reel-{t:04.1f}.jpg", quality=90)
    else:
        film()
