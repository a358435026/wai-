"""Local mock tests for the TTS 2.0/3.0 protocol islands.

These tests use loopback WebSocket servers and synthetic PCM. They never call
the real Volcengine service and therefore cannot be used as evidence that an
account, model or voice is permitted. Real calls are made only by the manual
GitHub Actions cloud workflow when its Secrets are configured.
"""

from __future__ import annotations

import asyncio
import base64
import json
import sys
import unittest
from pathlib import Path

import websockets

sys.path.insert(0, str(Path(__file__).resolve().parent))

from voicelab_tts.protocol import (  # noqa: E402
    EventType,
    MsgFlag,
    MsgType,
    TTS2Message,
)
from voicelab_tts.tts2 import TTS2Client  # noqa: E402
from voicelab_tts.tts3 import TTS3Client  # noqa: E402


TTS2_AUDIO_ONE = b"\x01\x00\x02\x00"
TTS2_AUDIO_TWO = b"\x03\x00\x04\x00"


class TTS2MockServer:
    def __init__(self) -> None:
        self.server = None
        self.connection_count = 0
        self.connection_id = "mock-tts2-connection"

    async def handler(self, websocket) -> None:
        self.connection_count += 1
        async for raw in websocket:
            if not isinstance(raw, bytes):
                raise AssertionError("TTS 2.0 client sent a text frame")
            message = TTS2Message.parse(raw)
            if message.event == int(EventType.START_CONNECTION):
                await websocket.send(
                    TTS2Message(
                        msg_type=int(MsgType.FULL_SERVER),
                        flag=int(MsgFlag.WITH_EVENT),
                        event=int(EventType.CONNECTION_STARTED),
                        connect_id=self.connection_id,
                        payload=b"{}",
                    ).marshal()
                )
            elif message.event == int(EventType.START_SESSION):
                await websocket.send(
                    TTS2Message(
                        msg_type=int(MsgType.FULL_SERVER),
                        flag=int(MsgFlag.WITH_EVENT),
                        event=int(EventType.SESSION_STARTED),
                        session_id=message.session_id,
                        payload=b"{}",
                    ).marshal()
                )
            elif message.event == int(EventType.TASK_REQUEST):
                for chunk in (TTS2_AUDIO_ONE, TTS2_AUDIO_TWO):
                    await websocket.send(
                        TTS2Message(
                            msg_type=int(MsgType.AUDIO_ONLY_SERVER),
                            flag=int(MsgFlag.WITH_EVENT),
                            event=int(EventType.TTS_RESPONSE),
                            session_id=message.session_id,
                            payload=chunk,
                            serialization=0,
                        ).marshal()
                    )
            elif message.event == int(EventType.FINISH_SESSION):
                await websocket.send(
                    TTS2Message(
                        msg_type=int(MsgType.FULL_SERVER),
                        flag=int(MsgFlag.WITH_EVENT),
                        event=int(EventType.SESSION_FINISHED),
                        session_id=message.session_id,
                        payload=b"{}",
                    ).marshal()
                )
            elif message.event == int(EventType.FINISH_CONNECTION):
                await websocket.send(
                    TTS2Message(
                        msg_type=int(MsgType.FULL_SERVER),
                        flag=int(MsgFlag.WITH_EVENT),
                        event=int(EventType.CONNECTION_FINISHED),
                        connect_id=self.connection_id,
                        payload=b"{}",
                    ).marshal()
                )
                break

    async def start(self) -> int:
        self.server = await websockets.serve(self.handler, "127.0.0.1", 0)
        return self.server.sockets[0].getsockname()[1]

    async def stop(self) -> None:
        if self.server is not None:
            self.server.close()
            await self.server.wait_closed()


class TTS2ClientTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        self.mock = TTS2MockServer()
        self.port = await self.mock.start()
        self.url = f"ws://127.0.0.1:{self.port}/api/v3/tts/bidirection"

    async def asyncTearDown(self) -> None:
        await self.mock.stop()

    async def test_roundtrip_and_timing(self) -> None:
        client = TTS2Client("test-only-key", url=self.url)
        try:
            await client.connect()
            self.assertIsNotNone(client.connect_ms)
            result = await client.synthesize(
                "hello",
                "mock_voice",
                sample_rate=16000,
                explicit_language="en",
            )
            self.assertEqual(result.pcm, TTS2_AUDIO_ONE + TTS2_AUDIO_TWO)
            self.assertIsNotNone(result.first_audio_ms)
            self.assertGreaterEqual(result.total_ms, result.first_audio_ms or 0)
            self.assertEqual(result.sample_rate, 16000)
            self.assertTrue(result.events)
        finally:
            await client.close()

    async def test_connection_reuse_across_sessions(self) -> None:
        client = TTS2Client("test-only-key", url=self.url)
        try:
            await client.connect()
            first = await client.synthesize("first", "mock_voice")
            second = await client.synthesize("second", "mock_voice")
            self.assertEqual(first.pcm, second.pcm)
            self.assertEqual(self.mock.connection_count, 1)
        finally:
            await client.close()


class TTS3MockServer:
    def __init__(self) -> None:
        self.server = None
        self.audio_one = b"\x05\x00\x06\x00"
        self.audio_two = b"\x07\x00\x08\x00"
        self.received_text = ""

    async def handler(self, websocket) -> None:
        async for raw in websocket:
            message = json.loads(raw)
            event = message.get("event")
            if event == "init":
                await websocket.send(
                    json.dumps({"event": "ready", "session_id": "mock"})
                )
            elif event == "text":
                self.received_text = message.get("content", "")
                await websocket.send(
                    json.dumps(
                        {
                            "event": "audio",
                            "audio": base64.b64encode(self.audio_one).decode("ascii"),
                        }
                    )
                )
                await websocket.send(
                    json.dumps(
                        {
                            "event": "audio",
                            "audio": base64.b64encode(self.audio_two).decode("ascii"),
                        }
                    )
                )
            elif event == "flush":
                await websocket.send(
                    json.dumps(
                        {
                            "event": "final",
                            "is_final": True,
                            "reason": "TTS_STREAM_FINAL_REASON_FLUSHED",
                        }
                    )
                )
            elif event == "close":
                await websocket.send(
                    json.dumps(
                        {
                            "event": "final",
                            "is_final": True,
                            "reason": "TTS_STREAM_FINAL_REASON_CLOSED",
                        }
                    )
                )
                break

    async def start(self) -> int:
        self.server = await websockets.serve(self.handler, "127.0.0.1", 0)
        return self.server.sockets[0].getsockname()[1]

    async def stop(self) -> None:
        if self.server is not None:
            self.server.close()
            await self.server.wait_closed()


class TTS3ClientTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        self.mock = TTS3MockServer()
        self.port = await self.mock.start()
        self.base_url = f"ws://127.0.0.1:{self.port}/api/v3/text-to-speech"

    async def asyncTearDown(self) -> None:
        await self.mock.stop()

    async def test_roundtrip_and_events(self) -> None:
        client = TTS3Client(
            "test-only-key",
            "mock_voice",
            base_url=self.base_url,
        )
        result = await client.synthesize(
            "hello",
            language="en",
            sample_rate=16000,
        )
        self.assertEqual(
            result.pcm,
            b"\x05\x00\x06\x00\x07\x00\x08\x00",
        )
        self.assertIsNotNone(result.connect_ms)
        self.assertIsNotNone(result.first_audio_ms)
        self.assertIn("ready", result.events)
        self.assertIn("audio", result.events)
        self.assertIn("final", result.events)
        self.assertEqual(self.mock.received_text, "hello")


if __name__ == "__main__":
    unittest.main()
