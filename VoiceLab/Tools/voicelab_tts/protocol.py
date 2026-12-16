"""Volcengine bilateral streaming TTS binary framing.

The frame layout follows the public TTS 2.0 protocol sample linked from the
task book (TTS Websocket Bidirection protocols.zip). This file intentionally
contains only framing/parsing; credentials and network I/O live in tts2.py.

Protocol frame:
  byte 0: protocol version (high nibble) | header size in 4-byte units
  byte 1: message type (high nibble) | flags (low nibble)
  byte 2: serialization (high nibble) | compression (low nibble)
  byte 3: reserved
  optional event, session/connect id, sequence/error code
  uint32 payload length followed by payload
"""

from __future__ import annotations

import gzip
import json
import struct
from dataclasses import dataclass
from enum import IntEnum
from typing import Optional


class TTS2ProtocolError(RuntimeError):
    pass


class MsgType(IntEnum):
    FULL_CLIENT = 0b0001
    AUDIO_ONLY_CLIENT = 0b0010
    FULL_SERVER = 0b1001
    AUDIO_ONLY_SERVER = 0b1011
    ERROR = 0b1111


class MsgFlag(IntEnum):
    NO_SEQUENCE = 0b0000
    POSITIVE_SEQUENCE = 0b0001
    LAST_NO_SEQUENCE = 0b0010
    NEGATIVE_SEQUENCE = 0b0011
    WITH_EVENT = 0b0100


class EventType(IntEnum):
    NONE = 0
    START_CONNECTION = 1
    FINISH_CONNECTION = 2
    CONNECTION_STARTED = 50
    CONNECTION_FAILED = 51
    CONNECTION_FINISHED = 52
    START_SESSION = 100
    FINISH_SESSION = 102
    SESSION_STARTED = 150
    SESSION_FINISHED = 152
    SESSION_FAILED = 153
    USAGE = 154
    TASK_REQUEST = 200
    TTS_SENTENCE_START = 350
    TTS_SENTENCE_END = 351
    TTS_RESPONSE = 352
    TTS_ENDED = 359


# Names kept friendly for callers that only need a few events.
CONNECTION_EVENTS = {
    EventType.START_CONNECTION,
    EventType.FINISH_CONNECTION,
    EventType.CONNECTION_STARTED,
    EventType.CONNECTION_FAILED,
    EventType.CONNECTION_FINISHED,
}
SERVER_CONNECTION_RESPONSE_EVENTS = {
    EventType.CONNECTION_STARTED,
    EventType.CONNECTION_FAILED,
    EventType.CONNECTION_FINISHED,
}


def _pack_id(value: str) -> bytes:
    raw = value.encode("utf-8")
    return struct.pack(">I", len(raw)) + raw


@dataclass
class TTS2Message:
    msg_type: int
    flag: int
    event: int = 0
    session_id: str = ""
    connect_id: str = ""
    payload: bytes = b""
    serialization: int = 1
    compression: int = 0
    error_code: int = 0

    def marshal(self) -> bytes:
        header = bytearray(
            [
                (1 << 4) | 1,
                ((int(self.msg_type) & 0x0F) << 4) | (int(self.flag) & 0x0F),
                ((int(self.serialization) & 0x0F) << 4)
                | (int(self.compression) & 0x0F),
                0,
            ]
        )
        if int(self.msg_type) == int(MsgType.ERROR):
            header.extend(struct.pack(">I", self.error_code))
        if int(self.flag) == int(MsgFlag.WITH_EVENT):
            header.extend(struct.pack(">i", int(self.event)))
            server_connection = (
                int(self.msg_type)
                in (int(MsgType.FULL_SERVER), int(MsgType.AUDIO_ONLY_SERVER))
                and int(self.event) in {int(item) for item in SERVER_CONNECTION_RESPONSE_EVENTS}
            )
            if server_connection:
                header.extend(_pack_id(self.connect_id))
            elif int(self.event) not in {1, 2}:
                header.extend(_pack_id(self.session_id))
        header.extend(struct.pack(">I", len(self.payload)))
        header.extend(self.payload)
        return bytes(header)

    @classmethod
    def parse(cls, data: bytes) -> "TTS2Message":
        if len(data) < 4:
            raise TTS2ProtocolError(f"frame too short: {len(data)} bytes")
        version = data[0] >> 4
        header_size = data[0] & 0x0F
        msg_type = data[1] >> 4
        flag = data[1] & 0x0F
        serialization = data[2] >> 4
        compression = data[2] & 0x0F
        if version != 1 or header_size != 1:
            raise TTS2ProtocolError(
                f"unsupported header version={version} size={header_size}"
            )

        offset = header_size * 4
        message = cls(
            msg_type=msg_type,
            flag=flag,
            serialization=serialization,
            compression=compression,
        )

        if msg_type == int(MsgType.ERROR):
            if offset + 4 > len(data):
                raise TTS2ProtocolError("truncated error code")
            message.error_code = struct.unpack(">I", data[offset : offset + 4])[0]
            offset += 4

        if flag == int(MsgFlag.WITH_EVENT):
            if offset + 4 > len(data):
                raise TTS2ProtocolError("truncated event")
            event = struct.unpack(">i", data[offset : offset + 4])[0]
            message.event = event
            offset += 4

            server_connection = (
                msg_type in (int(MsgType.FULL_SERVER), int(MsgType.AUDIO_ONLY_SERVER))
                and event in {50, 51, 52}
            )
            if server_connection:
                if offset + 4 > len(data):
                    raise TTS2ProtocolError("truncated connect id length")
                length = struct.unpack(">I", data[offset : offset + 4])[0]
                offset += 4
                if offset + length > len(data):
                    raise TTS2ProtocolError("truncated connect id")
                message.connect_id = data[offset : offset + length].decode("utf-8")
                offset += length
            elif event not in (1, 2):
                if offset + 4 > len(data):
                    raise TTS2ProtocolError("truncated session id length")
                length = struct.unpack(">I", data[offset : offset + 4])[0]
                offset += 4
                if offset + length > len(data):
                    raise TTS2ProtocolError("truncated session id")
                message.session_id = data[offset : offset + length].decode("utf-8")
                offset += length

        if offset + 4 > len(data):
            raise TTS2ProtocolError("truncated payload length")
        payload_length = struct.unpack(">I", data[offset : offset + 4])[0]
        offset += 4
        if offset + payload_length > len(data):
            raise TTS2ProtocolError("truncated payload")
        payload = data[offset : offset + payload_length]
        if compression == 1:
            payload = gzip.decompress(payload)
        message.payload = payload
        return message

    def json_payload(self) -> dict:
        if not self.payload:
            return {}
        return json.loads(self.payload.decode("utf-8"))

    def text_summary(self) -> str:
        event = self.event
        try:
            event = EventType(event).name
        except ValueError:
            pass
        return (
            f"type={self.msg_type} flag={self.flag} event={event} "
            f"session={bool(self.session_id)} payload={len(self.payload)}"
        )
