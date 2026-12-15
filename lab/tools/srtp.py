"""SRTP (AES_CM_128_HMAC_SHA1_80, RFC 3711) and mu-law audio for the lab's simulated phones, written
here and not with FreeSWITCH's library, so both must follow the standard. Needs python3-cryptography."""

import base64
import hmac
import math
import struct

from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes


class Srtp:
    """One direction of AES_CM_128_HMAC_SHA1_80 (RFC 3711), for calls shorter than 65536 packets."""

    def __init__(self, inline):
        raw = base64.b64decode(inline)
        key, self.salt = raw[:16], int.from_bytes(raw[16:30], "big")
        self.key, self.auth = self.aes(key, self.salt << 16, 16), self.aes(key, (self.salt ^ 1 << 48) << 16, 20)
        self.salt = int.from_bytes(self.aes(key, (self.salt ^ 2 << 48) << 16, 14), "big")

    @staticmethod
    def aes(key, iv, data):
        data = bytes(data) if isinstance(data, int) else data
        return Cipher(algorithms.AES(key), modes.CTR(iv.to_bytes(16, "big"))).encryptor().update(data)

    def crypt(self, head, body):
        seq, ssrc = struct.unpack("!H", head[2:4])[0], struct.unpack("!I", head[8:12])[0]
        return self.aes(self.key, self.salt << 16 ^ ssrc << 64 ^ seq << 16, body)

    def mark(self, packet):
        return hmac.new(self.auth, packet + bytes(4), "sha1").digest()[:10]

    def seal(self, head, body):
        packet = head + self.crypt(head, body)
        return packet + self.mark(packet)

    def open(self, packet):
        """The audio in it, or None when its signature is wrong."""
        if self.mark(packet[:-10]) != packet[-10:]:
            return None
        return self.crypt(packet[:12], packet[12:-10])


def ulaw(x):
    sign, x = (0x80, -x) if x < 0 else (0, x)
    x = min(x, 32635) + 132
    e = x.bit_length() - 8
    return ~(sign | e << 4 | x >> e + 3 & 15) & 255


def linear(u):
    u = ~u & 255
    x = ((u & 15) << 3) + 132 << (u >> 4 & 7)
    return 132 - x if u & 0x80 else x - 132


def share(audio, hz):
    """How much of the audio's energy is at `hz` (0 to 1)."""
    w = 2 * math.pi * hz / 8000
    a, b = (sum(x * f(w * i) for i, x in enumerate(audio)) for f in (math.sin, math.cos))
    return 2 * (a * a + b * b) / (len(audio) * sum(x * x for x in audio) or 1)
