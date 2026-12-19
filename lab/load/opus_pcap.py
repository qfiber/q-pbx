#!/usr/bin/env python3
"""Turns SIPp's G.711 A-law sample into an Opus one, for the transcoding load test.

usage: opus_pcap.py <g711a.pcap> <out.pcap>

Takes the A-law speech out of the sample's RTP packets, encodes it as Opus (48 kHz, 20 ms
frames, 24 kbit/s, as a softphone sends) with sox and opusenc, and writes the packets as RTP
payload type 96 in a pcap that SIPp's play_pcap_audio replays at the right pace.
"""
import os
import struct
import subprocess
import sys
import tempfile

PT, FRAME_MS, CLOCK = 96, 20, 48000


def alaw_payloads(path):
    data = open(path, "rb").read()
    assert struct.unpack("<I", data[:4])[0] == 0xA1B2C3D4 and struct.unpack("<I", data[20:24])[0] == 1
    off, out = 24, bytearray()
    while off < len(data):
        incl = struct.unpack("<I", data[off + 8:off + 12])[0]
        frame = data[off + 16:off + 16 + incl]
        off += 16 + incl
        ihl = (frame[14] & 0x0F) * 4
        out += frame[14 + ihl + 8 + 12:]  # Ethernet, IPv4, UDP, RTP headers
    return bytes(out)


def ogg_packets(path):
    """The packets of an Ogg stream (pages joined by their lacing values)."""
    data, off, packets, cur = open(path, "rb").read(), 0, [], b""
    while off < len(data):
        assert data[off:off + 4] == b"OggS"
        nseg = data[off + 26]
        lacing = data[off + 27:off + 27 + nseg]
        off += 27 + nseg
        for size in lacing:
            cur += data[off:off + size]
            off += size
            if size < 255:
                packets.append(cur)
                cur = b""
    return packets[2:]  # without OpusHead and OpusTags


def pcap(packets, path):
    out = bytearray(struct.pack("<IHHiIII", 0xA1B2C3D4, 2, 4, 0, 0, 65535, 1))
    for i, payload in enumerate(packets):
        rtp = struct.pack("!BBHII", 0x80, PT, i & 0xFFFF, (i * CLOCK * FRAME_MS // 1000) & 0xFFFFFFFF, 0x51A7E) + payload
        udp = struct.pack("!HHHH", 4000, 4002, 8 + len(rtp), 0) + rtp
        ip = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(udp), i & 0xFFFF, 0, 64, 17, 0,
                         bytes([10, 0, 0, 1]), bytes([10, 0, 0, 2])) + udp
        eth = b"\x00\x00\x00\x00\x00\x02" + b"\x00\x00\x00\x00\x00\x01" + b"\x08\x00" + ip
        usec = i * FRAME_MS * 1000
        out += struct.pack("<IIII", usec // 1_000_000, usec % 1_000_000, len(eth), len(eth)) + eth
    open(path, "wb").write(out)


def main():
    src, dst = sys.argv[1], sys.argv[2]
    with tempfile.TemporaryDirectory() as tmp:
        raw, wav, ogg = (os.path.join(tmp, n) for n in ("in.al", "in.wav", "out.opus"))
        open(raw, "wb").write(alaw_payloads(src))
        subprocess.run(["sox", "-t", "al", "-r", "8000", "-c", "1", raw, "-e", "signed-integer", "-b", "16", "-r", "48000", wav], check=True)
        subprocess.run(["opusenc", "--quiet", "--framesize", str(FRAME_MS), "--bitrate", "24", wav, ogg], check=True)
        packets = ogg_packets(ogg)
    pcap(packets, dst)
    print(f"{len(packets)} Opus packets ({len(packets) * FRAME_MS / 1000:.1f} s) in {dst}")


if __name__ == "__main__":
    main()
