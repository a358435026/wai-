"""Small PCM/WAV helpers for VoiceLab test artifacts."""

from __future__ import annotations

import hashlib
import wave
from pathlib import Path


def write_wav(
    path: str | Path,
    pcm_bytes: bytes,
    *,
    sample_rate: int,
    channels: int = 1,
) -> None:
    """Write raw signed 16-bit little-endian PCM as a WAV file."""

    if len(pcm_bytes) % 2 != 0:
        raise ValueError("PCM input must contain an even number of bytes")
    if channels <= 0 or sample_rate <= 0:
        raise ValueError("channels and sample_rate must be positive")

    destination = Path(path)
    destination.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(destination), "wb") as writer:
        writer.setnchannels(channels)
        writer.setsampwidth(2)
        writer.setframerate(sample_rate)
        writer.writeframes(pcm_bytes)


def sha256_file(path: str | Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()
