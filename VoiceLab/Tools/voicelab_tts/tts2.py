"""Minimal Volcengine TTS 2.0 bilateral-streaming test client.

This is a test harness. It uses the public X-Api-Key header and the
`seed-tts-2.0` resource id described by the task book's official docs. The
API key is sent only in the WebSocket handshake headers and is never logged.
"""

from __future__ import annotations

import asyncio
import copy
import json
import time
import uuid
from dataclasses import dataclass, field
from typing import Any, Optional

import websockets

from .protocol import (
    EventType,
    MsgFlag,
    MsgType,
    TTS2Message,
    TTS2ProtocolError,
)

DEFAULT_TTS2_URL = "wss://openspeech.bytedance.com/api/v3/tts/bidirection"
DEFAULT_TTS2_RESOURCE_ID = "seed-tts-2.0"


class TTS2Error(RuntimeError):
    pass


@dataclass
class TTS2Result:
    pcm: bytes
    sample_rate: int
    connect_ms: Optional[float]
    first_audio_ms: Optional[float]
    total_ms: float
    usage: Optional[dict] = None
    events: list[str] = field(default_factory=list)


async def _open_websocket(
    url: str,
    headers: dict[str, str],
    timeout: float,
) -> Any:
    """Connect across both websockets 13.x and 14/15 header APIs."""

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


class TTS2Client:
    def __init__(
        self,
        api_key: str,
        *,
        resource_id: str = DEFAULT_TTS2_RESOURCE_ID,
        url: str = DEFAULT_TTS2_URL,
        connect_timeout: float = 20.0,
        request_timeout: float = 60.0,
    ) -> None:
        if not api_key:
            raise TTS2Error("TTS 2.0 API key is empty")
        self.api_key = api_key
        self.resource_id = resource_id
        self.url = url
        self.connect_timeout = connect_timeout
        self.request_timeout = request_timeout
        self.connect_ms: Optional[float] = None
        self._ws = None
        self._connected = False
        self._connect_id = ""

    async def connect(self) -> None:
        if self._connected and self._ws is not None:
            return
        if self._ws is not None:
            await self.close()

        self._connect_id = str(uuid.uuid4())
        headers = {
            "X-Api-Key": self.api_key,
            "X-Api-Resource-Id": self.resource_id,
            "X-Api-Connect-Id": self._connect_id,
            "X-Control-Require-Usage-Tokens-Return": "*",
        }

        started = time.perf_counter()
        self._ws = await _open_websocket(self.url, headers, self.connect_timeout)
        try:
            await self._send(
                TTS2Message(
                    msg_type=int(MsgType.FULL_CLIENT),
                    flag=int(MsgFlag.WITH_EVENT),
                    event=int(EventType.START_CONNECTION),
                    payload=b"{}",
                )
            )
            await self._wait_for(int(EventType.CONNECTION_STARTED))
            self.connect_ms = (time.perf_counter() - started) * 1000.0
            self._connected = True
        except Exception:
            await self._close_socket()
            raise

    async def synthesize(
        self,
        text: str,
        voice: str,
        *,
        sample_rate: int = 16000,
        explicit_language: Optional[str] = None,
    ) -> TTS2Result:
        if not text.strip():
            raise TTS2Error("text is empty")
        await self.connect()

        session_id = str(uuid.uuid4())
        req_params: dict[str, Any] = {
            "speaker": voice,
            "audio_params": {
                "format": "pcm",
                "sample_rate": sample_rate,
            },
        }
        if explicit_language:
            req_params["additions"] = json.dumps(
                {"explicit_language": explicit_language},
                ensure_ascii=False,
            )

        start_payload = {
            "event": int(EventType.START_SESSION),
            "namespace": "BidirectionalTTS",
            "req_params": req_params,
        }
        await self._send(
            TTS2Message(
                msg_type=int(MsgType.FULL_CLIENT),
                flag=int(MsgFlag.WITH_EVENT),
                event=int(EventType.START_SESSION),
                session_id=session_id,
                payload=json.dumps(start_payload, ensure_ascii=False).encode("utf-8"),
            )
        )
        await self._wait_for(int(EventType.SESSION_STARTED))

        task_params = copy.deepcopy(req_params)
        task_params["text"] = text
        task_payload = {
            "event": int(EventType.TASK_REQUEST),
            "namespace": "BidirectionalTTS",
            "req_params": task_params,
        }
        request_start = time.perf_counter()
        await self._send(
            TTS2Message(
                msg_type=int(MsgType.FULL_CLIENT),
                flag=int(MsgFlag.WITH_EVENT),
                event=int(EventType.TASK_REQUEST),
                session_id=session_id,
                payload=json.dumps(task_payload, ensure_ascii=False).encode("utf-8"),
            )
        )
        await self._send(
            TTS2Message(
                msg_type=int(MsgType.FULL_CLIENT),
                flag=int(MsgFlag.WITH_EVENT),
                event=int(EventType.FINISH_SESSION),
                session_id=session_id,
                payload=b"{}",
            )
        )

        pcm = bytearray()
        events: list[str] = []
        usage: Optional[dict] = None
        first_audio_ms: Optional[float] = None

        while True:
            message = await self._receive()
            events.append(message.text_summary())

            if message.msg_type == int(MsgType.ERROR):
                raise TTS2Error(
                    f"TTS 2.0 error code {message.error_code}: "
                    + message.payload.decode("utf-8", "replace")[:500]
                )
            if message.event == int(EventType.SESSION_FAILED):
                raise TTS2Error(
                    "TTS 2.0 session failed: "
                    + message.payload.decode("utf-8", "replace")[:500]
                )
            if message.event == int(EventType.USAGE):
                try:
                    usage = message.json_payload()
                except (ValueError, UnicodeDecodeError):
                    usage = None
            if message.msg_type == int(MsgType.AUDIO_ONLY_SERVER):
                if message.payload:
                    if first_audio_ms is None:
                        first_audio_ms = (time.perf_counter() - request_start) * 1000.0
                    pcm.extend(message.payload)
            if message.event == int(EventType.SESSION_FINISHED):
                break

        if not pcm:
            raise TTS2Error("TTS 2.0 finished the session without any audio")

        return TTS2Result(
            pcm=bytes(pcm),
            sample_rate=sample_rate,
            connect_ms=self.connect_ms,
            first_audio_ms=first_audio_ms,
            total_ms=(time.perf_counter() - request_start) * 1000.0,
            usage=usage,
            events=events,
        )

    async def _send(self, message: TTS2Message) -> None:
        if self._ws is None:
            raise TTS2Error("not connected")
        await self._ws.send(message.marshal())

    async def _receive(self) -> TTS2Message:
        if self._ws is None:
            raise TTS2Error("not connected")
        raw = await asyncio.wait_for(self._ws.recv(), timeout=self.request_timeout)
        if isinstance(raw, str):
            raise TTS2Error(f"unexpected text WebSocket frame: {raw[:200]}")
        try:
            return TTS2Message.parse(raw)
        except TTS2ProtocolError as exc:
            raise TTS2Error(f"invalid TTS 2.0 binary frame: {exc}") from exc

    async def _wait_for(self, event: int) -> TTS2Message:
        while True:
            message = await self._receive()
            if message.msg_type == int(MsgType.ERROR):
                raise TTS2Error(
                    f"TTS 2.0 error code {message.error_code}: "
                    + message.payload.decode("utf-8", "replace")[:500]
                )
            if message.event == int(EventType.SESSION_FAILED) or message.event == int(
                EventType.CONNECTION_FAILED
            ):
                raise TTS2Error(
                    "TTS 2.0 connection/session failed: "
                    + message.payload.decode("utf-8", "replace")[:500]
                )
            if message.event == event:
                return message

    async def close(self) -> None:
        if self._ws is None:
            return
        if self._connected:
            try:
                await self._send(
                    TTS2Message(
                        msg_type=int(MsgType.FULL_CLIENT),
                        flag=int(MsgFlag.WITH_EVENT),
                        event=int(EventType.FINISH_CONNECTION),
                        payload=b"{}",
                    )
                )
                await self._wait_for(int(EventType.CONNECTION_FINISHED))
            except Exception:
                pass
        await self._close_socket()

    async def _close_socket(self) -> None:
        ws = self._ws
        self._ws = None
        self._connected = False
        if ws is not None:
            try:
                await ws.close()
            except Exception:
                pass
