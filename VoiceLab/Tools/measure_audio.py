#!/usr/bin/env python3
"""Measure WAV loudness, true peak, sample peak and RMS with ffmpeg.

ffmpeg's ebur128 filter provides integrated loudness and oversampled true peak.
The small sample-peak/RMS calculations use only the WAV bytes. This script is a
measurement aid; device speaker measurements still require an external
microphone on the real iPhone.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import math
import os
import re
import shutil
import subprocess
import sys
import wave
from pathlib import Path
from typing import Optional


def resolve_ffmpeg() -> str:
    configured = os.environ.get("FFMPEG_BINARY")
    if configured:
        return configured
    system = shutil.which("ffmpeg")
    if system:
        return system
    try:
        import imageio_ffmpeg
    except ImportError as exc:
        raise RuntimeError(
            "ffmpeg not found. Install ffmpeg or the imageio-ffmpeg package."
        ) from exc
    return imageio_ffmpeg.get_ffmpeg_exe()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def wav_basic(path: Path) -> tuple[int, int, int, float, Optional[float], Optional[float]]:
    with wave.open(str(path), "rb") as reader:
        channels = reader.getnchannels()
        sample_rate = reader.getframerate()
        frames = reader.getnframes()
        sample_width = reader.getsampwidth()
        raw = reader.readframes(frames)

    duration = frames / sample_rate if sample_rate else 0.0
    if sample_width != 2 or not raw:
        return channels, sample_rate, frames, duration, None, None

    peak = 0
    energy = 0.0
    count = len(raw) // 2
    # Read little-endian signed samples without a numpy dependency.
    for offset in range(0, count * 2, 2):
        value = int.from_bytes(raw[offset : offset + 2], "little", signed=True)
        magnitude = abs(value)
        if magnitude > peak:
            peak = magnitude
        energy += float(value) * float(value)

    peak_db = 20.0 * math.log10(peak / 32768.0) if peak else -math.inf
    rms = math.sqrt(energy / count) / 32768.0 if count else 0.0
    rms_db = 20.0 * math.log10(rms) if rms else -math.inf
    return channels, sample_rate, frames, duration, peak_db, rms_db


def ebur128(path: Path) -> tuple[Optional[float], Optional[float]]:
    command = [
        resolve_ffmpeg(),
        "-hide_banner",
        "-nostats",
        "-i",
        str(path),
        "-af",
        "ebur128=peak=true",
        "-f",
        "null",
        "-",
    ]
    completed = subprocess.run(
        command,
        capture_output=True,
        text=True,
        timeout=120,
        check=False,
    )
    text = completed.stderr
    integrated_matches = re.findall(
        r"Integrated loudness:\s*\n\s*I:\s*(-?[0-9.]+)\s*LUFS",
        text,
    )
    true_peak_matches = re.findall(
        r"True peak:\s*\n\s*Peak:\s*(-?[0-9.]+)\s*dBFS",
        text,
    )
    integrated = float(integrated_matches[-1]) if integrated_matches else None
    true_peak = float(true_peak_matches[-1]) if true_peak_matches else None
    return integrated, true_peak


def measure(path: Path, role: str) -> dict:
    channels, sample_rate, frames, duration, sample_peak, rms = wav_basic(path)
    integrated, true_peak = ebur128(path)
    return {
        "file": str(path),
        "role": role,
        "sample_rate": sample_rate,
        "channels": channels,
        "frames": frames,
        "duration_seconds": f"{duration:.3f}",
        "integrated_lufs": "" if integrated is None else f"{integrated:.3f}",
        "true_peak_dbfs": "" if true_peak is None else f"{true_peak:.3f}",
        "sample_peak_dbfs": "" if sample_peak is None else f"{sample_peak:.3f}",
        "rms_dbfs": "" if rms is None else f"{rms:.3f}",
        "sha256": sha256_file(path),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--input",
        action="append",
        required=True,
        help="WAV file or directory; repeatable",
    )
    parser.add_argument("--output", required=True, help="CSV output path")
    args = parser.parse_args()

    paths: list[Path] = []
    for raw in args.input:
        path = Path(raw)
        if path.is_dir():
            paths.extend(sorted(path.glob("*.wav")))
        else:
            paths.append(path)
    paths = sorted({path.resolve() for path in paths})

    rows = []
    for path in paths:
        role = "output" if "output" in path.name or "__" in path.name else "input"
        rows.append(measure(path, role))

    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    if rows:
        with output.open("w", newline="", encoding="utf-8") as handle:
            writer = csv.DictWriter(handle, fieldnames=list(rows[0].keys()))
            writer.writeheader()
            writer.writerows(rows)

    print(f"measured {len(rows)} WAV files -> {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
