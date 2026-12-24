#!/usr/bin/env python3
"""Generate synthetic positive ('Nova') and hard-negative 16kHz mono WAV samples using macOS voices."""

import random
import subprocess
import wave
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = BASE_DIR / "data"
POS_DIR = DATA_DIR / "positive"
NEG_DIR = DATA_DIR / "negative"

# Diverse English voices built into macOS (US, UK, IN, AU, IE, ZA, etc.)
PREFERRED_VOICES = [
    "Albert", "Aman", "Daniel", "Eddy (English (US))", "Eddy (English (UK))",
    "Flo (English (US))", "Flo (English (UK))", "Grandma (English (US))",
    "Grandpa (English (US))", "Karen", "Kathy", "Moira", "Reed (English (US))",
    "Reed (English (UK))", "Rishi", "Rocko (English (US))", "Rocko (English (UK))",
    "Samantha", "Sandy (English (US))", "Sandy (English (UK))",
    "Shelley (English (US))", "Shelley (English (UK))", "Soumya", "Tessa",
]

POSITIVE_PHRASES = [
    "Nova",
    "Nova.",
    "Hey Nova",
    "Okay Nova",
    "Nova!",
]

NEGATIVE_PHRASES = [
    "no",
    "know",
    "no way",
    "know what",
    "over",
    "sofa",
    "open",
    "never",
    "another",
    "not now",
    "november",
    "supernova",
    "nova scotia",
    "hello there",
    "good morning",
    "what time is it",
    "cut the timeline here",
    "export the video",
    "render this sequence",
    "turn up the volume",
    "check the audio levels",
    "open safari",
    "checking director",
    "hey google",
    "hey siri",
    "alexa",
    "computer",
    "never mind",
    "move over",
    "look over there",
    "no problem at all",
    "starting the edit now",
    "playback looks smooth",
    "save the project",
]


def get_available_voices() -> list[str]:
    out = subprocess.check_output(["say", "-v", "?"], text=True)
    installed = set()
    for line in out.splitlines():
        if not line.strip():
            continue
        parts = line.split("#")[0].rstrip()
        tokens = parts.rsplit(None, 1)
        if len(tokens) == 2:
            voice_name, locale = tokens[0].strip(), tokens[1].strip()
            if locale.startswith("en_"):
                installed.add(voice_name)
    chosen = [v for v in PREFERRED_VOICES if v in installed]
    if len(chosen) < 8:
        chosen = sorted(installed)[:20]
    return chosen


def synth_wav(text: str, voice: str, rate: int, out_wav: Path) -> bool:
    cmd_say = [
        "say", "-v", voice, "-r", str(rate),
        "--file-format=WAVE", "--data-format=LEI16@16000",
        "-o", str(out_wav), text,
    ]
    res = subprocess.run(cmd_say, capture_output=True)
    if res.returncode != 0 or not out_wav.exists() or out_wav.stat().st_size < 2000:
        out_wav.unlink(missing_ok=True)
        return False
    with wave.open(str(out_wav), "rb") as wf:
        if wf.getnframes() < 1600 or wf.getframerate() != 16000 or wf.getnchannels() != 1:
            out_wav.unlink(missing_ok=True)
            return False
    return True


def main() -> None:
    random.seed(42)
    for d in (POS_DIR, NEG_DIR):
        d.mkdir(parents=True, exist_ok=True)
        for old in d.glob("*.wav"):
            if old.stat().st_size < 2000:
                old.unlink()

    voices = get_available_voices()
    print(f"Using {len(voices)} macOS voices: {voices[:8]}...")

    pos_count = 0
    rates = [155, 175, 195]
    for v_idx, voice in enumerate(voices):
        for p_idx, phrase in enumerate(POSITIVE_PHRASES):
            rate = rates[(v_idx + p_idx) % len(rates)]
            out_wav = POS_DIR / f"pos_{pos_count:04d}.wav"
            if out_wav.exists() and out_wav.stat().st_size >= 2000:
                pos_count += 1
            elif synth_wav(phrase, voice, rate, out_wav):
                pos_count += 1

    neg_count = 0
    for phrase in NEGATIVE_PHRASES:
        sampled_voices = random.sample(voices, min(4, len(voices)))
        for voice in sampled_voices:
            rate = random.choice([150, 175, 200])
            out_wav = NEG_DIR / f"neg_{neg_count:04d}.wav"
            if out_wav.exists() and out_wav.stat().st_size >= 2000:
                neg_count += 1
            elif synth_wav(phrase, voice, rate, out_wav):
                neg_count += 1

    assert pos_count >= 50, f"Too few positive clips generated: {pos_count}"
    assert neg_count >= 80, f"Too few negative clips generated: {neg_count}"
    print(f"Generated {pos_count} positive clips and {neg_count} negative clips in {DATA_DIR}")


if __name__ == "__main__":
    main()
