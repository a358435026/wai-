#!/usr/bin/env python3
"""Render macOS system TTS references for the four acceptance texts.

This is a same-Apple-TTS reference only. It is not an iPhone capture and does
not claim to reproduce the exact voice installed on the user's device.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
from pathlib import Path

TEXTS = {
    "zh": ("zh_CN", "这款电动三轮车可以定制颜色。最低起订量是五十辆。收到定金后十五天发货。"),
    "en": ("en_US", "Can you hear me clearly?"),
    "ur": ("ur_PK", "کیا آپ میری آواز صاف سن سکتے ہیں؟"),
    "ar": ("ar_SA", "هل تسمع صوتي بوضوح؟"),
}
PREFERRED = {
    "zh_CN": ["Ting-Ting", "Tingting"],
    "en_US": ["Samantha"],
    "ar_SA": ["Majed", "Mariam"],
    "ur_PK": ["Zubair", "Ayesha"],
}


def list_voices() -> list[tuple[str, str]]:
    proc = subprocess.run(["say", "-v", "?"], check=True, capture_output=True, text=True)
    voices: list[tuple[str, str]] = []
    for line in proc.stdout.splitlines():
        left = line.split("#", 1)[0].strip()
        m = re.match(r"^(.+?)\s+([a-zA-Z]{2}_[A-Z]{2})\s*$", left)
        if m:
            voices.append((m.group(1).strip(), m.group(2)))
    return voices


def pick_voice(voices: list[tuple[str, str]], locale: str) -> str | None:
    exact = {name for name, loc in voices if loc == locale}
    for wanted in PREFERRED.get(locale, []):
        if wanted in exact:
            return wanted
    for name, loc in voices:
        if loc == locale:
            return name
    return None


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="system_voice_reference")
    args = ap.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    voices = list_voices()
    print("VOICES", json.dumps(voices, ensure_ascii=False)[:4000])

    manifest = {
        "kind": "macOS_system_say_reference",
        "warning": "Not an iPhone local capture; Apple voice availability and exact voice may differ on the device.",
        "rate": "say default",
        "items": [],
    }
    for key, (locale, text) in TEXTS.items():
        voice = pick_voice(voices, locale)
        item = {"key": key, "locale": locale, "text": text, "voice": voice}
        if voice is None:
            item["status"] = "not_run_missing_locale_voice"
            manifest["items"].append(item)
            print("MISSING", item)
            continue
        wav = out / f"system_{key}.wav"
        aiff = out / f"system_{key}.aiff"
        direct = subprocess.run(
            ["say", "-v", voice, "-o", str(wav), "--file-format=WAVE", "--data-format=LEI16@16000", text],
            capture_output=True, text=True,
        )
        if direct.returncode != 0 or not wav.exists():
            subprocess.run(["say", "-v", voice, "-o", str(aiff), text], check=True)
            subprocess.run(
                ["afconvert", "-f", "WAVE", "-d", "LEI16@16000", str(aiff), str(wav)],
                check=True,
            )
            aiff.unlink(missing_ok=True)
        item.update({"status": "rendered", "output": str(wav)})
        manifest["items"].append(item)
        print("RENDERED", item)
    (out / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")


if __name__ == "__main__":
    main()
