"""Minimal Volcengine Doubao Seed TTS 3.0 streaming test client.

The endpoint is voice-specific and uses text JSON WebSocket messages (unlike
the binary TTS 2.0 protocol). Only synthetic/public test text is sent by the
VoiceLab probe. Credentials are sent only in the WebSocket handshake.
"""

from __future__ import annotations

import asyncio
import base64
import json
import time
import uuid
from dataclasses import dataclass, field
from typing import Any, Optional
from urllib.parse import quote

import websockets

DEFAULT_TTS3_MODEL_ID = "doubao-seed-tts-3.0"
DEFAULT_TTS3_BASE_URL = (
    "wss://voice.cn-beijing.volces.com/api/v3/text-to-speech"
)


class TTS3Error(RuntimeError):
    pass


@dataclass
class TTS3Result:
    pcm: bytes
    sample_rate: int
    connect_ms: Optional[float]
    first_audio_ms: Optional[float]
    total_ms: float
    events: list[str] = field(default_factory=list)


async def _open_websocket(
    url: str,
    headers: dict[str, str],
    timeout: float,
) -> Any:
    kwargs = {
        "max_size": 32 * 1024 * 1024,
        "open_timeout": timeout,
        "close_timeout": timeout,
    }
    try:
        return await websockets.connect(
            url,
            additional_headers=headers,
            **kwargs,
        )
    except TypeError as exc:
        if "additional_headers" not in str(exc):
            raise
        return await websockets.connect(
            url,
            extra_headers=headers,
            **kwargs,
        )


class TTS3Client:
    def __init__(
        self,
        api_key: str,
        voice: str,
        *,
        model_id: str = DEFAULT_TTS3_MODEL_ID,
        base_url: str = DEFAULT_TTS3_BASE_URL,
        connect_timeout: float = 20.0,
        request_timeout: float = 90.0,
    ) -> None:
        if not api_key:
            raise TTS3Error("TTS 3.0 API key is empty")
        if not voice:
            raise TTS3Error("TTS 3.0 voice id is empty")
        self.api_key = api_key
        self.voice = voice
        self.model_id = model_id
        self.base_url = base_url.rstrip("/")
        self.connect_timeout = connect_timeout
        self.request_timeout = request_timeout
        self.connect_ms: Optional[float] = None
        self._ws = None

    async def synthesize(
        self,
        text: str,
        *,
        language: str,
        sample_rate: int = 16000,
    ) -> TTS3Result:
        if not text.strip():
            raise TTS3Error("text is empty")

        encoded_voice = quote(self.voice, safe="")
        url = f"{self.base_url}/{encoded_voice}/streaming-input"
        headers = {
            "X-Api-Key": self.api_key,
            "X-Request-Id": str(uuid.uuid4()),
        }

        started = time.perf_counter()
        self._ws = await _open_websocket(url, headers, self.connect_timeout)
        self.connect_ms = (time.perf_counter() - started) * 1000.0

        try:
            session_id = str(uuid.uuid4())
            init = {
                "event": "init",
                "session_id": session_id,
                "model_id": self.model_id,
                "language_code": language,
                "output_format": {
                    "format": "pcm",
                    "sample_rate": sample_rate,
                },
                "voice_settings": {
                    "speed": 1.0,
                    "volume": 1.0,
                    "pitch": 0,
                },
                "text_normalization": True,
                "enable_subtitle": False,
            }
            await self._ws.send(json.dumps(init, ensure_ascii=False))

            events: list[str] = []
            while True:
                message = await self._receive()
                event = message.get("event")
                events.append(str(event))
                if event == "ready":
                    break
                if event == "error":
                    raise TTS3Error(
                        f"TTS 3.0 error before ready: "
                        f"{json.dumps(message, ensure_ascii=False)[:500]}"
                    )

            request_start = time.perf_counter()
            await self._ws.send(
                json.dumps(
                    {"event": "text", "content": text},
                    ensure_ascii=False,
                )
            )
            await self._ws.send(json.dumps({"event": "flush"}))
            await self._ws.send(json.dumps({"event": "close"}))

            pcm = bytearray()
            first_audio_ms: Optional[float] = None
            closed = False

            while not closed:
                message = await self._receive()
                event = message.get("event")
                events.append(str(event))
                if event == "audio":
                    encoded = message.get("audio")
                    if not isinstance(encoded, str):
                        raise TTS3Error("TTS 3.0 audio event has no base64 audio")
                    try:
                        chunk = base64.b64decode(encoded, validate=True)
                    except Exception as exc:
                        raise TTS3Error(
                            "TTS 3.0 audio event is not valid base64"
                        ) from exc
                    if chunk:
                        if first_audio_ms is None:
                            first_audio_ms = (
                                time.perf_counter() - request_start
                            ) * 1000.0
                        pcm.extend(chunk)
                elif event == "final":
                    reason = message.get("reason")
                    if reason == "TTS_STREAM_FINAL_REASON_CLOSED":
                        closed = True
                elif event == "error":
                    raise TTS3Error(
                        "TTS 3.0 error: "
                        + json.dumps(message, ensure_ascii=False)[:500]
                    )

            if not pcm:
                raise TTS3Error("TTS 3.0 finished without any audio")

            return TTS3Result(
                pcm=bytes(pcm),
                sample_rate=sample_rate,
                connect_ms=self.connect_ms,
                first_audio_ms=first_audio_ms,
                total_ms=(time.perf_counter() - request_start) * 1000.0,
                events=events,
            )
        finally:
            await self.close()

    async def _receive(self) -> dict:
        if self._ws is None:
            raise TTS3Error("not connected")
        raw = await asyncio.wait_for(self._ws.recv(), timeout=self.request_timeout)
        if isinstance(raw, bytes):
            raw = raw.decode("utf-8", "replace")
        try:
            message = json.loads(raw)
        except json.JSONDecodeError as exc:
            raise TTS3Error(f"non-JSON TTS 3.0 message: {raw[:200]}") from exc
        if not isinstance(message, dict):
            raise TTS3Error("TTS 3.0 message is not a JSON object")
        return message

    async def close(self) -> None:
        ws = self._ws
        self._ws = None
        if ws is not None:
            try:
                await ws.close()
            except Exception:
                pass
