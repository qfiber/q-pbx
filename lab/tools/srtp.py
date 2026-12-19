"""SRTP (AES_CM_128_HMAC_SHA1_80, RFC 3711) and mu-law audio for the lab's simulated phones, written
here and not with FreeSWITCH's library, so both must follow the standard. Needs python3-cryptography."""

import base64
import hmac
import math
import struct

from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes


class Srtp:
    """One direction of AES_CM_128_HMAC_SHA1_80 (RFC 3711). Received packet numbers may wrap once or
    more (they start anywhere); sent ones start at 0, for calls shorter than 65536 packets."""

    def __init__(self, inline):
        self.newest = {}  # per SSRC: the highest packet index seen (wraps << 16 | number)
        raw = base64.b64decode(inline)
        key, self.salt = raw[:16], int.from_bytes(raw[16:30], "big")
        self.key, self.auth = self.aes(key, self.salt << 16, 16), self.aes(key, (self.salt ^ 1 << 48) << 16, 20)
        self.salt = int.from_bytes(self.aes(key, (self.salt ^ 2 << 48) << 16, 14), "big")

    @staticmethod
    def aes(key, iv, data):
        data = bytes(data) if isinstance(data, int) else data
        return Cipher(algorithms.AES(key), modes.CTR(iv.to_bytes(16, "big"))).encryptor().update(data)

    def index(self, packet):
        """A received packet's index: its number, with the wraps guessed from the newest one."""
        seq, ssrc = struct.unpack("!H", packet[2:4])[0], struct.unpack("!I", packet[8:12])[0]
        newest = self.newest.get(ssrc, seq)
        near = [(newest & ~0xFFFF) + seq + wrap for wrap in (0, 0x10000, -0x10000)]
        return min((i for i in near if i >= 0), key=lambda i: abs(i - newest))

    def crypt(self, head, body, index=None):
        ssrc = struct.unpack("!I", head[8:12])[0]
        index = struct.unpack("!H", head[2:4])[0] if index is None else index
        return self.aes(self.key, self.salt << 16 ^ ssrc << 64 ^ index << 16, body)

    def mark(self, packet, index=0):
        return hmac.digest(self.auth, packet + (index >> 16).to_bytes(4, "big"), "sha1")[:10]

    def whole(self, packet):
        """The packet's index when its signature is right, else None."""
        index, ssrc = self.index(packet), struct.unpack("!I", packet[8:12])[0]
        if not hmac.compare_digest(self.mark(packet[:-10], index), packet[-10:]):
            return None
        self.newest[ssrc] = max(index, self.newest.get(ssrc, index))
        return index

    def seal(self, head, body):
        packet = head + self.crypt(head, body)
        return packet + self.mark(packet)

    def open(self, packet):
        """The audio in it, or None when its signature is wrong."""
        index = self.whole(packet)
        return None if index is None else self.crypt(packet[:12], packet[12:-10], index)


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


if __name__ == "__main__":  # self-check: packet numbers that wrap, one late, one forged
    here, there, sound = Srtp(base64.b64encode(bytes(range(30))).decode()), Srtp(base64.b64encode(bytes(range(30))).decode()), bytes(160)
    packets = []
    for i in range(65530, 65545):
        rtp = struct.pack("!BBHII", 128, 8, i & 0xFFFF, i * 160 & 0xFFFFFFFF, 7)
        sealed = rtp + here.crypt(rtp, sound, i)
        packets.append(sealed + here.mark(sealed, i))
    packets[7], packets[8] = packets[8], packets[7]
    assert all(there.open(p) == sound for p in packets)
    assert there.open(packets[-1][:-1] + bytes([packets[-1][-1] ^ 1])) is None
    print("ok")
