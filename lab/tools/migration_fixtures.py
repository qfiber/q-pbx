#!/usr/bin/env python3
"""#74: trims the lab test servers' backups and exports into test fixtures.

A FreePBX backup keeps only what the import reads (lib/qpbx/migration/freepbx/backup.ex and
unread.ex: the modules' JSON, the devices dump, voicemail.conf, custom recordings, greetings
and music), every recording replaced by a short silence and each music track by one silent
WAV; anything else (keys, certificates, system files, Endpoint Manager's 30 MB) is left out,
and user manager passwords are blanked. A FusionPBX export (already only the tables and files
our export script takes) gets its audio silenced the same way. Addresses of the lab network are
replaced by documentation ones (`*.lab.test` names by `*.example.test`). Every value in them was made up by the sample scripts.

usage: migration_fixtures.py <source.tar.gz> <fixture.tar.gz>
"""
import io
import json
import re
import struct
import sys
import tarfile

MODULES = """Core Ringgroups Ivr Announcement Recordings Timeconditions Voicemail Findmefollow
    Callwaiting Callforward Donotdisturb Queues Conferences Paging Daynight Miscdests Blacklist
    Contactmanager Parking Allowlist Areminder Broadcast Callback Callrecording Directory Disa
    Dynroute Extensionroutes Languages Miscapps Pinsets Queueprio Setcid Vmblast Webcallback
    Cidlookup Userman Fax""".split()

KEEP = [
    re.compile(r"\Amodulejson/(%s)\.json\Z" % "|".join(MODULES)),
    re.compile(r"\Afiles/(tmp/Devices_dump/Devices\.sql|etc/asterisk/voicemail\.conf)\Z"),
    re.compile(r"\Afiles/var/lib/asterisk/sounds/[A-Za-z_]+/custom/[^/]+\.wav\Z"),
    re.compile(r"\Afiles/var/spool/asterisk/voicemail/default/\d+/(unavail|busy|temp)\.wav\Z"),
]
MUSIC = re.compile(r"\A(files/var/lib/asterisk/moh/(?:[^/.][^/]*/)?[^/]+)\.(wav|sln16|ulaw|alaw)\Z")
FUSION = re.compile(r"\A(qpbx-export\.json|db/[a-z_]+\.json|files/.+)\Z")
LAB_NET = re.compile(rb"192\.168\.10\.(\d{1,3})")


def silence(ms=300):
    data = b"\0\0" * (8000 * ms // 1000)
    fmt = struct.pack("<IHHIIHH", 16, 1, 1, 8000, 16000, 2, 16)
    return b"RIFF" + struct.pack("<I", 36 + len(data)) + b"WAVEfmt " + fmt + b"data" + struct.pack("<I", len(data)) + data


def blank_passwords(obj):
    if isinstance(obj, dict):
        return {k: ("" if "password" in k.lower() else blank_passwords(v)) for k, v in obj.items()}
    if isinstance(obj, list):
        return [blank_passwords(v) for v in obj]
    return obj


def files_of(src):
    """(name, bytes) of every file to keep, trimmed."""
    with tarfile.open(src) as tar:
        members = [m for m in tar.getmembers() if m.isfile()]
        names = {m.name.removeprefix("./") for m in members}
        fusion = "qpbx-export.json" in names
        music = set()
        for m in members:
            name = m.name.removeprefix("./")
            audio = name.endswith((".wav", ".sln16", ".ulaw", ".alaw", ".mp3", ".g722"))
            if fusion:
                if FUSION.match(name):
                    yield name, silence() if audio else tar.extractfile(m).read()
                continue
            track = MUSIC.match(name)
            if track:
                if track.group(1) not in music:
                    music.add(track.group(1))
                    yield track.group(1) + ".wav", silence()
            elif any(k.match(name) for k in KEEP):
                data = silence() if audio else tar.extractfile(m).read()
                if name == "modulejson/Userman.json":
                    data = json.dumps(blank_passwords(json.loads(data))).encode()
                yield name, data


def main(src, dst):
    count = 0
    with tarfile.open(dst, "w:gz") as out:
        for name, data in files_of(src):
            data = LAB_NET.sub(lambda m: b"192.0.2." + m.group(1), data).replace(b".lab.test", b".example.test")
            info = tarfile.TarInfo(name)
            info.size, info.mtime, info.mode = len(data), 0, 0o644
            out.addfile(info, io.BytesIO(data))
            count += 1
    print(f"{dst}: {count} files")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
