#!/usr/bin/env python3
"""#74: trims the lab test servers' backups and exports into test fixtures.

A FreePBX backup keeps only what the import reads (lib/qpbx/migration/freepbx/backup.ex and
unread.ex: the modules' JSON, the devices dump, voicemail.conf, custom recordings, greetings
and music), every recording replaced by a short silence and each music track by one silent
WAV; anything else (keys, certificates, system files, Endpoint Manager's 30 MB) is left out,
and user manager passwords are blanked. A FusionPBX export (already only the tables and files
our export script takes) gets its audio silenced the same way. Addresses of the lab network are
replaced by documentation ones (`*.lab.test` names by `*.example.test`). Every value in them was made up by the sample scripts.

A 3CX backup (.zip) holds the licence, the certificate's key, sign-in keys and the installer's
name and email, so it is written anew: only the settings the import reads (THREECX), with
made-up passwords and PINs, the first user renamed, and the recordings and greetings silenced.

usage: migration_fixtures.py <source.tar.gz|source.zip> <fixture of the same kind>
"""
import io
import json
import re
import struct
import sys
import tarfile
import xml.etree.ElementTree as ET
import zipfile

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


# Every element and setting the 3CX import reads; anything else is dropped.
THREECX = set("""PhoneSystem header version Parameters Parameter Tenants Tenant Properties TenantProperty
    DNProperty Name Value Description PhoneBookEntries PhoneBookEntry FirstName LastName CompanyName
    PhoneNumber AddressNumberOrData3 Groups Group Members Member Number Hours BreakTime PeriodsOfDay
    PeriodOfDay OfficeHolidays OfficeHoliday Day DayEnd Month MonthEnd Year YearEnd IsRecurrent
    OutboundRules OutboundRule OutboundRoutes OutboundRoute StripDigits Gateway Prepend DNGroups DNRanges
    NumberLengthRanges Prefix DN Extension RingGroup Queue IVR ExternalLine EmailAddress Enabled
    AuthPassword CurrentProfile FwdProfiles FwdProfile AvailableRoute NoAnswer Busy AllCalls To Internal
    External NoAnswerTimeout RingMyMobile OutboundCallerID PhoneDevices PhoneDevice MAC
    ProvisioningFilename2 VMEmailOptions VMEnabled VMPIN Destination RingStrategy RingTime
    PollingStrategy RingTimeout MasterTimeout OnHoldFile AnnounceQueuePosition AnnouncementInterval
    EnableIntro Forwards IVRForward ForwardType ForwardDN PromptFilename Timeout TimeoutForwardType
    TimeoutForwardDN DIDNumbers ExternalNumber RoutingRules ExternalLineRule Conditions Condition Data
    ForwardDestinations OfficeHoursDestination OutOfOfficeHoursDestination HolidaysDestination
    AlterDestinationDuringOutOfOfficeHours AlterDestinationDuringHolidays HolidaysRoute
    HolidaysRoutePromptEnabled BreakTimeRoute BreakTimeRoutePromptEnabled OutOfOfficeHoursRoute
    OutOfOfficeHoursRoutePromptEnabled""".split())
SETTINGS = set("""MUSICONHOLDFILE MOBILENUMBER SHARED_BLFS IVRTYPE TRANSFER_ENABLE REDIRECT_UNKNOWN_TO
    WRAPUP_TIME CALLBACK_ENABLE_TIME WEBRTC_ACTIVE_BRIDGE DEPARTMENT_MOH_SOURCE""".split())


def threecx_xml(data):
    root = ET.fromstring(data)

    def trim(node):
        for child in list(node):
            name = child.findtext("Name") or ""
            setting = child.tag in ("Parameter", "DNProperty", "TenantProperty")
            if child.tag not in THREECX or (
                setting and name not in SETTINGS and not name.startswith("BLACKLIST_")
            ):
                node.remove(child)
            else:
                trim(child)

    trim(root)
    for e in root.iter():
        n = e.findtext("Number")
        if e.find("AuthPassword") is not None:
            e.find("AuthPassword").text = f"Fixture-{n}"
        if e.find("VMPIN") is not None:
            e.find("VMPIN").text = f"58{n}7"
    users = [e for e in root.iter("Extension") if e.find("AuthPassword") is not None]
    owner = min(users, key=lambda e: e.findtext("Number"))
    owner.find("FirstName").text, owner.find("LastName").text = "Clinic", "Owner"
    owner.find("EmailAddress").text = "owner@clinic.example"
    ET.indent(root, "")
    return ET.tostring(root, encoding="utf-8", xml_declaration=True)


def threecx(src, dst):
    keep = re.compile(r"\A(\d+Db\.xml|httpprompts/[^/]+\.wav|vmailprompts/\d+/[^/]+\.(wav|xml))\Z")
    with zipfile.ZipFile(src) as old, zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as new:
        names = sorted({n for n in old.namelist() if keep.match(n)})
        for name in names:
            data = silence() if name.endswith(".wav") else old.read(name)
            if name.endswith("Db.xml"):
                name, data = "1Db.xml", threecx_xml(data)
            new.writestr(zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0)), data, zipfile.ZIP_DEFLATED)
    print(f"{dst}: {len(names)} files")


def main(src, dst):
    if zipfile.is_zipfile(src):
        return threecx(src, dst)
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
