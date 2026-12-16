#!/usr/bin/env python3
"""Offline audio-regression driver for the VoiceLab Swift module.

Generates deterministic, speech-like synthetic PCM (not recorded speech), asks
VoiceLabCLI to run the route-aware DSP, and measures the resulting WAVs with
ffmpeg. It covers rate/channel/packet-size matrices, ten sentences, rapid
speaker changes, silence gaps (network-loss simulation), duplicated PCM events,
and route switching. This is a module test and is not evidence of World
Freetalk host playback or real iPhone speaker/AEC performance.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import platform
import random
import subprocess
import sys
import time
import wave
from array import array
from pathlib import Path
from typing import Any, Iterable

from measure_audio import resolve_ffmpeg

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_CLI = ROOT / ".build" / "release" / ("VoiceLabCLI.exe" if os.name == "nt" else "VoiceLabCLI")
MEASURE = ROOT / "Tools" / "measure_audio.py"
GENERATOR_VERSION = 1


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def write_frames(path: Path, frames: Iterable[int], sample_rate: int, channels: int) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    values = array("h", frames)
    if sys.byteorder != "little":
        values.byteswap()
    with wave.open(str(path), "wb") as writer:
        writer.setnchannels(channels)
        writer.setsampwidth(2)
        writer.setframerate(sample_rate)
        writer.writeframes(values.tobytes())


def clamp_int16(value: float) -> int:
    return max(-32768, min(32767, int(round(value * 32768.0))))


def synthesize_segment(
    sample_rate: int,
    channels: int,
    f0: float,
    duration: float,
    amplitude: float,
    rng: random.Random,
) -> list[int]:
    frames = int(round(duration * sample_rate))
    harmonics = (1.0, 0.45, 0.22, 0.10)
    syllable_period = 0.17
    result: list[int] = []
    channel_f0 = [f0 * (1.0 + 0.012 * index) for index in range(channels)]
    channel_offsets = [index * 0.35 for index in range(channels)]
    for frame in range(frames):
        t = frame / sample_rate
        for channel in range(channels):
            phase = (
                2.0 * math.pi * channel_f0[channel] * t
                + channel_offsets[channel]
            )
            harmonic = 0.0
            for index, weight in enumerate(harmonics, start=1):
                harmonic += weight * math.sin(index * phase)
            syllable = 0.5 - 0.5 * math.cos(
                2.0 * math.pi * t / syllable_period
            )
            syllable = syllable ** 1.3
            noise = rng.uniform(-1.0, 1.0) * 0.015
            value = amplitude * 0.55 * harmonic * syllable + noise
            result.append(clamp_int16(value))
    return result


def add_gap(frames: list[int], sample_rate: int, channels: int, gap: float) -> None:
    frames.extend([0] * (int(round(gap * sample_rate)) * channels))


def generate_sentences(
    sample_rate: int,
    channels: int,
    *,
    seed: int,
    count: int = 10,
) -> list[int]:
    rng = random.Random(seed)
    f0s = [115, 170, 205, 135, 185, 150, 220, 125, 195, 160]
    frames: list[int] = []
    for index in range(count):
        f0 = f0s[index % len(f0s)]
        duration = 0.34 + 0.04 * (index % 4)
        amplitude = 0.22 + 0.025 * (index % 3)
        frames.extend(
            synthesize_segment(
                sample_rate,
                channels,
                f0,
                duration,
                amplitude,
                rng,
            )
        )
        add_gap(frames, sample_rate, channels, 0.08 + 0.02 * (index % 3))
    return frames


def generate_rapid_turns(sample_rate: int, channels: int, seed: int) -> list[int]:
    rng = random.Random(seed)
    frames: list[int] = []
    for index in range(10):
        f0 = 100.0 if index % 2 == 0 else 220.0
        amplitude = 0.20 if index % 2 == 0 else 0.45
        frames.extend(
            synthesize_segment(
                sample_rate,
                channels,
                f0,
                0.22,
                amplitude,
                rng,
            )
        )
    return frames


def zero_interval(
    frames: list[int],
    sample_rate: int,
    channels: int,
    start: float,
    end: float,
) -> None:
    first = max(0, int(round(start * sample_rate)) * channels)
    last = min(len(frames), int(round(end * sample_rate)) * channels)
    if last > first:
        frames[first:last] = [0] * (last - first)


def duplicate_pcm_event(
    frames: list[int],
    sample_rate: int,
    channels: int,
) -> list[int]:
    # Take a 0.45 s slice that contains speech and repeat it once, emulating a
    # duplicated PCM/event delivery. This is not a host-level dedup result.
    first = int(round(0.55 * sample_rate)) * channels
    last = min(len(frames), first + int(round(0.45 * sample_rate)) * channels)
    return frames[:last] + frames[first:last] + frames[last:]


def run_cli(
    cli: Path,
    name: str,
    input_path: Path,
    output_path: Path,
    report_path: Path,
    *,
    preset: str,
    route: str,
    chunk_frames: int,
    schedule: str = "",
) -> dict[str, Any]:
    command = [
        str(cli),
        "process",
        "--input",
        str(input_path),
        "--output",
        str(output_path),
        "--preset",
        preset,
        "--route",
        route,
        "--chunk-frames",
        str(chunk_frames),
        "--json",
        str(report_path),
        "--label",
        name,
    ]
    if schedule:
        command.extend(["--schedule", schedule])

    completed = subprocess.run(
        command,
        capture_output=True,
        text=True,
        timeout=300,
        check=False,
    )
    if completed.returncode != 0:
        raise RuntimeError(
            f"VoiceLabCLI failed for {name}:\n{completed.stderr}\n{completed.stdout}"
        )
    report = json.loads(report_path.read_text(encoding="utf-8"))
    report["name"] = name
    report["input_sha256"] = sha256_file(input_path)
    report["output_sha256"] = sha256_file(output_path)
    return report


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", default=str(DEFAULT_CLI))
    parser.add_argument("--out", default=str(ROOT / "artifacts" / "offline"))
    args = parser.parse_args()

    cli = Path(args.cli).resolve()
    if not cli.exists():
        raise FileNotFoundError(f"VoiceLabCLI not found: {cli}")
    try:
        ffmpeg_path = resolve_ffmpeg()
    except Exception as exc:
        raise RuntimeError(
            "ffmpeg/ebur128 is required for loudness/true-peak measurement"
        ) from exc

    output_root = Path(args.out).resolve()
    input_root = output_root / "inputs"
    output_dir = output_root / "outputs"
    report_dir = output_root / "reports"
    for directory in (input_root, output_dir, report_dir):
        directory.mkdir(parents=True, exist_ok=True)

    inputs: dict[str, Path] = {}
    scenarios: list[dict[str, Any]] = []

    for sample_rate in (16000, 24000, 44100, 48000):
        for channels in (1, 2):
            name = f"ten_sentences_{sample_rate}_{channels}ch"
            path = input_root / f"{name}.wav"
            frames = generate_sentences(
                sample_rate,
                channels,
                seed=1000 + sample_rate + channels,
            )
            write_frames(path, frames, sample_rate, channels)
            inputs[name] = path

    # Additional inputs for the other required scenarios.
    rapid_rate, rapid_channels = 24000, 2
    rapid_frames = generate_rapid_turns(rapid_rate, rapid_channels, seed=2402)
    rapid_path = input_root / "rapid_turns_24000_2ch.wav"
    write_frames(rapid_path, rapid_frames, rapid_rate, rapid_channels)
    inputs["rapid_turns_24000_2ch"] = rapid_path

    loss_rate, loss_channels = 16000, 1
    loss_frames = generate_sentences(loss_rate, loss_channels, seed=1601)
    zero_interval(loss_frames, loss_rate, loss_channels, 1.2, 1.8)
    zero_interval(loss_frames, loss_rate, loss_channels, 2.9, 4.4)
    loss_path = input_root / "loss_recovery_16000_1ch.wav"
    write_frames(loss_path, loss_frames, loss_rate, loss_channels)
    inputs["loss_recovery_16000_1ch"] = loss_path

    silence_rate, silence_channels = 16000, 1
    silence_path = input_root / "silence_16000_1ch.wav"
    write_frames(
        silence_path,
        [0] * (silence_rate * 2 * silence_channels),
        silence_rate,
        silence_channels,
    )
    inputs["silence_16000_1ch"] = silence_path

    duplicate_rate, duplicate_channels = 16000, 1
    duplicate_frames = generate_sentences(
        duplicate_rate,
        duplicate_channels,
        seed=1603,
    )
    duplicate_frames = duplicate_pcm_event(
        duplicate_frames,
        duplicate_rate,
        duplicate_channels,
    )
    duplicate_path = input_root / "duplicate_pcm_16000_1ch.wav"
    write_frames(duplicate_path, duplicate_frames, duplicate_rate, duplicate_channels)
    inputs["duplicate_pcm_16000_1ch"] = duplicate_path

    def add_run(
        name: str,
        input_key: str,
        *,
        preset: str = "clarity",
        route: str = "speaker",
        chunk_frames: int = 512,
        schedule: str = "",
        sample_rate: int,
        channels: int,
    ) -> None:
        input_path = inputs[input_key]
        output_path = output_dir / f"{name}_output.wav"
        report_path = report_dir / f"{name}.json"
        report = run_cli(
            cli,
            name,
            input_path,
            output_path,
            report_path,
            preset=preset,
            route=route,
            chunk_frames=chunk_frames,
            schedule=schedule,
        )
        report["expected_sample_rate"] = sample_rate
        report["expected_channels"] = channels
        scenarios.append(report)

    # Required rate/channel matrix (chunk size 512).
    for sample_rate in (16000, 24000, 44100, 48000):
        for channels in (1, 2):
            add_run(
                f"matrix_{sample_rate}_{channels}ch",
                f"ten_sentences_{sample_rate}_{channels}ch",
                chunk_frames=512,
                sample_rate=sample_rate,
                channels=channels,
            )

    # Packet/chunk-size study on the 16 kHz mono stream.
    for chunk in (64, 160, 1024, 2048):
        add_run(
            f"chunk_{chunk}_16000_1ch",
            "ten_sentences_16000_1ch",
            chunk_frames=chunk,
            sample_rate=16000,
            channels=1,
        )

    # Both presets on representative rates.
    add_run(
        "preset_strong_16000_1ch",
        "ten_sentences_16000_1ch",
        preset="strong",
        chunk_frames=512,
        sample_rate=16000,
        channels=1,
    )
    add_run(
        "preset_strong_48000_2ch",
        "ten_sentences_48000_2ch",
        preset="strong",
        chunk_frames=1024,
        sample_rate=48000,
        channels=2,
    )

    # Route switches: speaker -> headphones -> speaker -> Bluetooth -> speaker.
    add_run(
        "route_switches_48000_2ch",
        "ten_sentences_48000_2ch",
        chunk_frames=512,
        schedule="0.8:headphones,1.6:speaker,2.4:bluetooth,3.2:speaker",
        sample_rate=48000,
        channels=2,
    )

    add_run(
        "rapid_turns_24000_2ch",
        "rapid_turns_24000_2ch",
        chunk_frames=160,
        sample_rate=24000,
        channels=2,
    )
    add_run(
        "loss_recovery_16000_1ch",
        "loss_recovery_16000_1ch",
        chunk_frames=160,
        sample_rate=16000,
        channels=1,
    )
    add_run(
        "silence_16000_1ch",
        "silence_16000_1ch",
        chunk_frames=1024,
        sample_rate=16000,
        channels=1,
    )
    add_run(
        "duplicate_pcm_16000_1ch",
        "duplicate_pcm_16000_1ch",
        chunk_frames=160,
        sample_rate=16000,
        channels=1,
    )

    measurements_csv = output_root / "measurements.csv"
    measured = subprocess.run(
        [
            sys.executable,
            str(MEASURE),
            "--input",
            str(input_root),
            "--input",
            str(output_dir),
            "--output",
            str(measurements_csv),
        ],
        capture_output=True,
        text=True,
        timeout=600,
        check=False,
    )
    if measured.returncode != 0:
        raise RuntimeError(
            "measure_audio.py failed:\n"
            + measured.stderr
            + "\n"
            + measured.stdout
        )

    run_list = []
    for scenario in scenarios:
        run_list.append(
            {
                "name": scenario.get("name"),
                "input": scenario.get("input"),
                "output": scenario.get("output"),
                "preset": scenario.get("preset"),
                "initial_route": scenario.get("initialRoute"),
                "chunk_frames": scenario.get("chunkFrames"),
                "sample_rate": scenario.get("sampleRate"),
                "channels": scenario.get("channels"),
                "frames": scenario.get("frames"),
                "chunks": scenario.get("chunks"),
                "dsp_p50_ms": scenario.get("dspP50Ms"),
                "dsp_p95_ms": scenario.get("dspP95Ms"),
                "dsp_max_ms": scenario.get("dspMaxMs"),
                "dsp_total_ms": scenario.get("dspTotalMs"),
                "warnings": scenario.get("warnings", []),
                "input_sha256": scenario.get("input_sha256"),
                "output_sha256": scenario.get("output_sha256"),
            }
        )

    p95_values = [
        scenario["dspP95Ms"]
        for scenario in scenarios
        if isinstance(scenario.get("dspP95Ms"), (int, float))
    ]
    coverage = [
        "16/24/44.1/48 kHz",
        "mono and stereo",
        "chunk frames 64/160/512/1024/2048",
        "ten-sentence continuous stream",
        "rapid speaker changes",
        "silence gaps used as network-loss/recovery simulation",
        "duplicate PCM/event simulation",
        "speaker/headphones/Bluetooth route switches",
        "clarity and strong module presets",
    ]
    report = {
        "module": "VoiceLab",
        "kind": "offline_swift_module_regression",
        "label": (
            "Module test only: deterministic speech-like synthetic PCM, not "
            "World Freetalk host output and not real microphone/speaker evidence"
        ),
        "generated_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "generator_version": GENERATOR_VERSION,
        "platform": platform.platform(),
        "python": platform.python_version(),
        "swift_cli": str(cli),
        "ffmpeg": ffmpeg_path,
        "coverage": coverage,
        "input_scenarios": [
            {
                "name": name,
                "path": str(path),
                "sha256": sha256_file(path),
            }
            for name, path in sorted(inputs.items())
        ],
        "runs": run_list,
        "dsp_p95_ms_max": max(p95_values) if p95_values else None,
        "measurements_csv": str(measurements_csv),
        "notes": [
            "Synthetic speech-like audio is used for deterministic CI; it is not a recording of any person.",
            "Network loss/recovery and duplicate events are simulated at the PCM stream, not in the World Freetalk host.",
            "This module test cannot prove actual host TTS engine/voice, audio-session route, AEC, or external speaker behavior.",
            "Cloud TTS candidate audio and real-device external-microphone measurements are separate workflows.",
        ],
        "github": {
            "repository": os.environ.get("GITHUB_REPOSITORY"),
            "sha": os.environ.get("GITHUB_SHA"),
            "run_id": os.environ.get("GITHUB_RUN_ID"),
            "workflow_ref": os.environ.get("GITHUB_WORKFLOW_REF"),
        },
    }
    report_path = output_root / "offline_report.json"
    report_path.write_text(
        json.dumps(report, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    print(f"offline regression complete: {report_path}")
    print(f"runs: {len(run_list)}; max DSP p95: {report['dsp_p95_ms_max']} ms")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
