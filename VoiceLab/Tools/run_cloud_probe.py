#!/usr/bin/env python3
"""Manual, budget-capped Volcengine TTS probe.

Only the public test sentences in VoiceLab/Fixtures/test_sentences.json are
sent. Credentials are read from GitHub Actions Secrets through environment
variables; they are never printed or written to the report.
"""

from __future__ import annotations

import argparse
import asyncio
import hashlib
import json
import os
import sys
import time
from pathlib import Path
from typing import Any, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))

from voicelab_tts.audio import write_wav  # noqa: E402
from voicelab_tts.tts2 import (  # noqa: E402
    DEFAULT_TTS2_RESOURCE_ID,
    TTS2Client,
)
from voicelab_tts.tts3 import (  # noqa: E402
    DEFAULT_TTS3_MODEL_ID,
    TTS3Client,
)

ROOT = Path(__file__).resolve().parents[1]
SENTENCES = ROOT / "Fixtures" / "test_sentences.json"

TTS3_DEFAULT_VOICES = [
    "multi_female_tuanzi_v3_uranus_bigtts",
    "multi_male_taocheng_v3_uranus_bigtts",
]
TTS2_DEFAULT_VOICES = [
    "zh_female_vv_uranus_bigtts",
    "zh_female_gaolengyujie_uranus_bigtts",
]


def safe_name(value: str) -> str:
    return "".join(character if character.isalnum() or character in "._-" else "_" for character in value)


def safe_error(exc: BaseException, secret: str) -> str:
    message = f"{type(exc).__name__}: {exc}"
    if secret:
        message = message.replace(secret, "***")
    return message[:800]


def resolve_api_key(model: str, override_env: Optional[str]) -> tuple[str, str]:
    candidates: list[str]
    if override_env:
        candidates = [override_env]
    elif model == "tts3":
        candidates = ["VOLC_TTS3_API_KEY", "VOLC_TTS_API_KEY"]
    else:
        candidates = ["VOLC_TTS2_API_KEY", "VOLC_TTS_API_KEY"]
    for env_name in candidates:
        value = os.environ.get(env_name, "").strip()
        if value:
            return value, env_name
    raise KeyError(" or ".join(candidates))


async def run(args: argparse.Namespace) -> int:
    if not 1 <= args.max_calls <= 20:
        raise ValueError("max_calls must be between 1 and 20")
    if not 1 <= args.max_chars <= 2000:
        raise ValueError("max_chars must be between 1 and 2000")
    if args.sample_rate not in (8000, 16000, 22050, 24000, 32000, 44100, 48000):
        raise ValueError("unsupported sample_rate")

    output_dir = Path(args.out)
    output_dir.mkdir(parents=True, exist_ok=True)
    report_path = output_dir / "cloud_probe.json"
    sentences = json.loads(SENTENCES.read_text(encoding="utf-8"))["texts"]
    selected_languages = [
        item.strip() for item in args.languages.split(",") if item.strip()
    ]
    sentences = [
        item for item in sentences if item["language"] in selected_languages
    ]
    if not sentences:
        raise ValueError("No test sentences selected")

    default_voices = (
        TTS3_DEFAULT_VOICES if args.model == "tts3" else TTS2_DEFAULT_VOICES
    )
    voices = [
        args.voice_a or default_voices[0],
        args.voice_b or default_voices[1],
    ]

    try:
        api_key, api_key_env = resolve_api_key(args.model, args.api_key_env)
    except KeyError as exc:
        report = {
            "module": "VoiceLab",
            "kind": "controlled_cloud_tts_probe",
            "status": "not_run_missing_credentials",
            "timestamp_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "model": args.model,
            "voices": voices,
            "languages": selected_languages,
            "calls": [],
            "notes": [
                f"Missing secret in environment: {exc}.",
                "No network request was made.",
            ],
        }
        report_path.write_text(
            json.dumps(report, ensure_ascii=False, indent=2),
            encoding="utf-8",
        )
        print(
            f"NOT RUN: missing credential ({exc}); no API request made.",
            file=sys.stderr,
        )
        return 2

    calls: list[dict[str, Any]] = []
    total_calls = 0
    total_chars = 0
    tts2_client: Optional[TTS2Client] = None

    try:
        if args.model == "tts2":
            tts2_client = TTS2Client(
                api_key,
                resource_id=args.resource_id,
            )

        for voice_index, voice in enumerate(voices):
            for sentence in sentences:
                text = sentence["text"]
                explicit_language = sentence.get("tts2_explicit_language")
                if args.model == "tts2" and not explicit_language:
                    calls.append(
                        {
                            "voice": voice,
                            "voice_index": voice_index,
                            "language": sentence["language"],
                            "text_id": sentence["id"],
                            "text_sha256": hashlib.sha256(
                                text.encode("utf-8")
                            ).hexdigest(),
                            "status": "not_run_documented_unsupported",
                            "reason": (
                                "TTS 2.0 public explicit_language list does not "
                                "include Urdu; TTS 3.0 must be used for Urdu."
                            ),
                        }
                    )
                    continue

                if total_calls + 1 > args.max_calls:
                    calls.append(
                        {
                            "voice": voice,
                            "voice_index": voice_index,
                            "language": sentence["language"],
                            "text_id": sentence["id"],
                            "status": "skipped_budget",
                            "reason": f"max_calls={args.max_calls}",
                        }
                    )
                    continue
                if total_chars + len(text) > args.max_chars:
                    calls.append(
                        {
                            "voice": voice,
                            "voice_index": voice_index,
                            "language": sentence["language"],
                            "text_id": sentence["id"],
                            "status": "skipped_budget",
                            "reason": f"max_chars={args.max_chars}",
                        }
                    )
                    continue

                total_calls += 1
                total_chars += len(text)
                audio_path = output_dir / (
                    f"{args.model}__{safe_name(voice)}__{sentence['id']}"
                    f"__{args.sample_rate}.wav"
                )
                record: dict[str, Any] = {
                    "voice": voice,
                    "voice_index": voice_index,
                    "language": sentence["language"],
                    "text_id": sentence["id"],
                    "text_sha256": hashlib.sha256(
                        text.encode("utf-8")
                    ).hexdigest(),
                    "text": text,
                    "audio_path": str(audio_path),
                }

                try:
                    if args.model == "tts2":
                        assert tts2_client is not None
                        result = await tts2_client.synthesize(
                            text,
                            voice,
                            sample_rate=args.sample_rate,
                            explicit_language=explicit_language,
                        )
                        record.update(
                            {
                                "status": "ok",
                                "connection_setup_ms": result.connect_ms,
                                "connection_reused": total_calls > 1,
                                "first_audio_ms": result.first_audio_ms,
                                "total_ms": result.total_ms,
                                "usage": result.usage,
                            }
                        )
                    else:
                        client = TTS3Client(
                            api_key,
                            voice,
                            model_id=args.model_id,
                        )
                        result = await client.synthesize(
                            text,
                            language=sentence["language"],
                            sample_rate=args.sample_rate,
                        )
                        record.update(
                            {
                                "status": "ok",
                                "connection_setup_ms": result.connect_ms,
                                "connection_reused": False,
                                "first_audio_ms": result.first_audio_ms,
                                "total_ms": result.total_ms,
                            }
                        )

                    write_wav(
                        audio_path,
                        result.pcm,
                        sample_rate=args.sample_rate,
                        channels=1,
                    )
                    record.update(
                        {
                            "audio_bytes": len(result.pcm),
                            "sample_rate": args.sample_rate,
                            "channels": 1,
                            "pcm_sha256": hashlib.sha256(result.pcm).hexdigest(),
                        }
                    )
                except Exception as exc:  # noqa: BLE001 - probe must record every failure
                    record.update(
                        {
                            "status": "error",
                            "error": safe_error(exc, api_key),
                        }
                    )

                calls.append(record)
    finally:
        if tts2_client is not None:
            await tts2_client.close()

    report = {
        "module": "VoiceLab",
        "kind": "controlled_cloud_tts_probe",
        "status": "completed_with_errors"
        if any(item.get("status") == "error" for item in calls)
        else "completed",
        "timestamp_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "model": args.model,
        "model_id": args.model_id if args.model == "tts3" else None,
        "resource_id": args.resource_id if args.model == "tts2" else None,
        "voices": voices,
        "languages": selected_languages,
        "sample_rate": args.sample_rate,
        "api_key_env": api_key_env,
        "budget": {
            "max_calls": args.max_calls,
            "max_chars": args.max_chars,
            "calls_attempted": total_calls,
            "chars_attempted": total_chars,
        },
        "calls": calls,
        "notes": [
            "This is a candidate-only cloud probe; it does not contain the original World Freetalk voice.",
            "A successful cloud call does not establish device speaker output, AEC, latency, or naturalness.",
            "Original-voice comparison and real iPhone external-microphone measurements remain separate acceptance items.",
        ],
        "github": {
            "repository": os.environ.get("GITHUB_REPOSITORY"),
            "sha": os.environ.get("GITHUB_SHA"),
            "run_id": os.environ.get("GITHUB_RUN_ID"),
            "workflow_ref": os.environ.get("GITHUB_WORKFLOW_REF"),
        },
    }
    report_path.write_text(
        json.dumps(report, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0 if report["status"] == "completed" else 1


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", choices=["tts3", "tts2"], default="tts3")
    parser.add_argument("--out", required=True)
    parser.add_argument("--max-calls", type=int, default=8)
    parser.add_argument("--max-chars", type=int, default=600)
    parser.add_argument("--voice-a", default="")
    parser.add_argument("--voice-b", default="")
    parser.add_argument("--sample-rate", type=int, default=16000)
    parser.add_argument("--languages", default="zh,ur,ar,en")
    parser.add_argument("--model-id", default=DEFAULT_TTS3_MODEL_ID)
    parser.add_argument("--resource-id", default=DEFAULT_TTS2_RESOURCE_ID)
    parser.add_argument("--api-key-env", default=None)
    args = parser.parse_args()
    return asyncio.run(run(args))


if __name__ == "__main__":
    raise SystemExit(main())
