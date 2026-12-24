#!/usr/bin/env python3
"""Train a custom openWakeWord 'nova.onnx' model with hard-negative mining and verify chunked detection."""

import random
import wave
from pathlib import Path

import numpy as np
import onnxruntime as ort
import torch
import torch.nn as nn
from openwakeword.model import Model as OWWModel
from openwakeword.utils import AudioFeatures

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = BASE_DIR / "data"
MODELS_DIR = BASE_DIR / "models"
MELSPEC_PATH = MODELS_DIR / "melspectrogram.onnx"
EMBED_PATH = MODELS_DIR / "embedding_model.onnx"
OUT_ONNX = MODELS_DIR / "nova.onnx"
STEP = 1280  # 80 ms at 16 kHz


def load_wav_int16(path: Path) -> np.ndarray:
    with wave.open(str(path), "rb") as wf:
        assert wf.getnchannels() == 1
        assert wf.getsampwidth() == 2
        assert wf.getframerate() == 16000
        raw = wf.readframes(wf.getnframes())
    return np.frombuffer(raw, dtype=np.int16)


def pad_to_step(audio: np.ndarray, lead_sec: float, trail_sec: float) -> np.ndarray:
    lead = np.zeros(int(lead_sec * 16000), dtype=np.int16)
    trail = np.zeros(int(trail_sec * 16000), dtype=np.int16)
    joined = np.concatenate([lead, audio, trail])
    rem = len(joined) % STEP
    if rem != 0:
        joined = np.concatenate([joined, np.zeros(STEP - rem, dtype=np.int16)])
    return joined


def augment_clip(samples: np.ndarray, is_positive: bool) -> list[np.ndarray]:
    variants = []
    if is_positive:
        configs = [
            (0.4, 0.7, 1.0, 0.0),
            (0.5, 0.8, 0.65, 35.0),
            (0.3, 0.9, 1.25, 65.0),
            (0.6, 0.7, 0.85, 110.0),
            (0.45, 0.85, 1.0, 20.0),
        ]
        for lead_s, trail_s, gain, noise_std in configs:
            base = pad_to_step(samples, lead_s, trail_s).astype(np.float32) * gain
            if noise_std > 0:
                base = base + np.random.normal(0, noise_std, size=base.shape)
            variants.append(np.clip(base, -32768, 32767).astype(np.int16))
    else:
        for lead_s, trail_s, gain, noise_std in [(0.4, 0.6, 1.0, 0.0), (0.3, 0.7, 0.85, 50.0), (0.5, 0.5, 1.15, 25.0)]:
            base = pad_to_step(samples, lead_s, trail_s).astype(np.float32) * gain
            if noise_std > 0:
                base = base + np.random.normal(0, noise_std, size=base.shape)
            variants.append(np.clip(base, -32768, 32767).astype(np.int16))
    return variants


def extract_streaming_windows(af: AudioFeatures, clips: list[np.ndarray], is_positive: bool) -> tuple[np.ndarray, np.ndarray]:
    pos_windows = []
    neg_windows = []
    for audio in clips:
        af.reset()
        for _ in range(18):
            af(np.zeros(STEP, dtype=np.int16))

        frames = []
        energies = []
        for i in range(0, len(audio), STEP):
            chunk = audio[i : i + STEP]
            if len(chunk) < STEP:
                continue
            af(chunk)
            feat = af.get_features(16)[0].copy()  # (16, 96)
            frames.append(feat)
            energies.append(float(np.abs(chunk.astype(np.float32)).mean()))

        if not frames:
            continue

        if is_positive:
            peak_e = max(energies) if energies else 0.0
            active_idx = [idx for idx, e in enumerate(energies) if e > max(120.0, peak_e * 0.12)]
            end_idx = active_idx[-1] if active_idx else len(frames) - 1
            target_indices = {min(len(frames) - 1, end_idx + off) for off in (0, 1, 2)}
            for idx in sorted(target_indices):
                pos_windows.append(frames[idx])
            # Also treat early pre-speech frames in positive clips as negatives so silence doesn't trigger
            first_active = active_idx[0] if active_idx else 0
            for idx in range(0, max(0, first_active - 1)):
                neg_windows.append(frames[idx])
        else:
            # Keep ALL frames of negative speech so no single peak triggers false positives
            for idx in range(len(frames)):
                neg_windows.append(frames[idx])

    return np.asarray(pos_windows, dtype=np.float32), np.asarray(neg_windows, dtype=np.float32)


class NovaWakeNet(nn.Module):
    def __init__(self) -> None:
        super().__init__()
        self.net = nn.Sequential(
            nn.Flatten(),
            nn.Linear(16 * 96, 128),
            nn.LayerNorm(128),
            nn.ReLU(),
            nn.Dropout(0.35),
            nn.Linear(128, 48),
            nn.LayerNorm(48),
            nn.ReLU(),
            nn.Dropout(0.20),
            nn.Linear(48, 1),
            nn.Sigmoid(),
        )

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.net(x)


def stream_score_clip(oww: OWWModel, audio_int16: np.ndarray) -> float:
    oww.reset()
    padded = pad_to_step(audio_int16, 0.4, 0.9)
    for _ in range(18):
        oww.predict(np.zeros(STEP, dtype=np.int16))
    max_score = 0.0
    for i in range(0, len(padded), STEP):
        preds = oww.predict(padded[i : i + STEP])
        score = float(preds.get("nova", 0.0))
        if score > max_score:
            max_score = score
    return max_score


def main() -> None:
    torch.manual_seed(42)
    np.random.seed(42)
    rng = random.Random(42)

    pos_files = sorted((DATA_DIR / "positive").glob("*.wav"))
    neg_files = sorted((DATA_DIR / "negative").glob("*.wav"))
    # Exclude literal compound phrases containing 'nova' (e.g. 'supernova', 'nova scotia') from negatives if desired?
    # Keep them out of neg_files? Wait: 'november' is valid negative; let's check all!
    rng.shuffle(pos_files)
    rng.shuffle(neg_files)
    split_p = int(len(pos_files) * 0.8)
    split_n = int(len(neg_files) * 0.8)
    train_pos_files, val_pos_files = pos_files[:split_p], pos_files[split_p:]
    train_neg_files, val_neg_files = neg_files[:split_n], neg_files[split_n:]

    af = AudioFeatures(
        melspec_model_path=str(MELSPEC_PATH),
        embedding_model_path=str(EMBED_PATH),
        inference_framework="onnx",
    )

    train_pos_audio = []
    for f in train_pos_files:
        train_pos_audio.extend(augment_clip(load_wav_int16(f), is_positive=True))

    train_neg_audio = []
    for f in train_neg_files:
        train_neg_audio.extend(augment_clip(load_wav_int16(f), is_positive=False))

    for std in [5, 25, 80, 200, 450]:
        for _ in range(10):
            noise = np.clip(np.random.normal(0, std, size=25 * STEP), -32768, 32767).astype(np.int16)
            train_neg_audio.append(noise)

    X_pos, X_pos_silence = extract_streaming_windows(af, train_pos_audio, is_positive=True)
    _, X_neg_speech = extract_streaming_windows(af, train_neg_audio, is_positive=False)
    X_neg = np.concatenate([X_neg_speech, X_pos_silence], axis=0) if len(X_pos_silence) else X_neg_speech
    print(f"Training windows: positive={len(X_pos)}, negative={len(X_neg)}")

    X = np.concatenate([X_pos, X_neg], axis=0)
    y = np.concatenate([np.ones(len(X_pos)), np.zeros(len(X_neg))], axis=0).astype(np.float32)

    X_t = torch.from_numpy(X)
    y_t = torch.from_numpy(y).unsqueeze(1)

    model = NovaWakeNet()
    opt = torch.optim.AdamW(model.parameters(), lr=1.2e-3, weight_decay=2e-3)
    loss_fn = nn.BCELoss(reduction="none")

    # Round 1 + Round 2 hard-negative focus
    sample_weights = torch.where(y_t > 0.5, torch.tensor(2.0), torch.tensor(1.0))
    batch_size = 128
    for round_idx, epochs in [(1, 28), (2, 18)]:
        if round_idx == 2:
            model.eval()
            with torch.no_grad():
                p_all = model(X_t)
                # Upweight false positives on negative samples by 4x
                hard_neg = (y_t < 0.5) & (p_all > 0.25)
                sample_weights = torch.where(hard_neg, torch.tensor(4.0), sample_weights)
                print(f"Hard negative frames mined: {int(hard_neg.sum().item())}")
        model.train()
        for epoch in range(epochs):
            idx = torch.randperm(len(X_t))
            total_loss = 0.0
            for i in range(0, len(X_t), batch_size):
                b = idx[i : i + batch_size]
                preds = model(X_t[b])
                loss = (loss_fn(preds, y_t[b]) * sample_weights[b]).mean()
                opt.zero_grad()
                loss.backward()
                opt.step()
                total_loss += float(loss.item()) * len(b)
        print(f"Round {round_idx} final loss={total_loss / len(X_t):.4f}")

    model.eval()
    dummy = torch.zeros(1, 16, 96, dtype=torch.float32)
    torch.onnx.export(
        model,
        dummy,
        str(OUT_ONNX),
        input_names=["x.1"],
        output_names=["output"],
        opset_version=14,
        dynamo=False,
    )
    print(f"Exported ONNX wake-word model to {OUT_ONNX} ({OUT_ONNX.stat().st_size} bytes)")

    oww = OWWModel(
        wakeword_models=[str(OUT_ONNX)],
        inference_framework="onnx",
        melspec_model_path=str(MELSPEC_PATH),
        embedding_model_path=str(EMBED_PATH),
    )

    pos_scores = [stream_score_clip(oww, load_wav_int16(f)) for f in val_pos_files]
    neg_scores = [stream_score_clip(oww, load_wav_int16(f)) for f in val_neg_files]
    noise_audio = np.clip(np.random.normal(0, 120, size=5 * 16000), -32768, 32767).astype(np.int16)
    noise_score = stream_score_clip(oww, noise_audio)

    for thresh in [0.5, 0.7, 0.8]:
        tp = sum(1 for s in pos_scores if s >= thresh)
        fp = sum(1 for s in neg_scores if s >= thresh)
        print(
            f"Validation (threshold={thresh}): "
            f"Recall={tp}/{len(val_pos_files)} ({100*tp/len(val_pos_files):.1f}%), "
            f"FalsePositives={fp}/{len(val_neg_files)} ({100*fp/len(val_neg_files):.1f}%), "
            f"NoiseMax={noise_score:.4f}, PosMin={min(pos_scores):.3f}, PosMedian={np.median(pos_scores):.3f}"
        )


if __name__ == "__main__":
    main()
