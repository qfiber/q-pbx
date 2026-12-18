#!/usr/bin/env python3
"""Lab only (#74): two sample companies (FusionPBX domains) on a FusionPBX test server, made
through FusionPBX's own pages as an admin would, so what an export reads looks like a real
server's. Everything is made up. Runs again without duplicating.

usage: lab/tools/fusionpbx_sample.py <fusionpbx-ip>
The superadmin's password is read from ~/.local/share/qpbx-lab/fusionpbx-install-notes.txt (the
installer's closing notes).
"""
import io
import math
import os
import re
import struct
import subprocess
import uuid
import wave
import shlex
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
import web_forms  # noqa: E402

IP = sys.argv[1]
VIA = lab.ssh_to(IP)
NOTES = f"{lab.LAB}/fusionpbx-install-notes.txt"


def sh(cmd):
    r = lab.run(VIA, "sudo bash -c " + shlex.quote(cmd))
    if r.returncode:
        raise SystemExit(f"{cmd}: {r.stderr}")
    return r.stdout


def sql(query):
    out = sh(f"cd /tmp && sudo -u postgres psql -d fusionpbx -At -F '\t' -c {shlex.quote(query)}")
    return [line.split("\t") for line in out.splitlines()]


def q(text):
    return text.replace("'", "''")


class FusionPBX(web_forms.Browser):
    def __init__(self):
        super().__init__(f"https://{IP}")
        self.pw = re.search(r"password:\s*(\S+)", open(NOTES).read()).group(1)

    def login(self):
        self.submit("/login.php", {"username": "admin", "password": self.pw}, drop=("remember_me",))
        if "logout" not in self.req("/core/dashboard/").lower():
            raise SystemExit("FusionPBX login failed")

    def use_domain(self, name):
        uuid = sql(f"select domain_uuid from v_domains where domain_name='{q(name)}'")[0][0]
        self.req(f"/core/domains/domains.php?domain_uuid={uuid}&domain_change=true")
        return uuid

    def save(self, page, values, drop=()):
        """A page's form posted to itself (FusionPBX's forms have no action)."""
        return self.submit(page, values, drop=drop, page_dir=os.path.dirname(page.split("?")[0]) + "/")


def to(num, domain):
    return "transfer:hangup" if num == "hangup" else f"transfer:{num} XML {domain}"


def tone(hz, seconds=3):
    """A WAV file of one tone (8 kHz, 16-bit mono), as a recording an admin uploads."""
    out = io.BytesIO()
    with wave.open(out, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(8000)
        w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * hz * i / 8000)))
                               for i in range(8000 * seconds)))
    return out.getvalue()


def multipart(f):
    return "multipart" in (f["attrs"].get("enctype") or "")


def company(fp, domain, s):
    """One domain's sample: `s` lists what it has."""
    du = fp.use_domain(domain)
    has = lambda table, where: bool(sql(f"select 1 from {table} where domain_uuid='{du}' and {where}"))  # noqa: E731

    for num, name, o in s["extensions"]:
        if has("v_extensions", f"extension='{num}'"):
            continue
        v = {"extension": num, "effective_caller_id_name": name, "effective_caller_id_number": num,
             "directory_first_name": name, "voicemail_enabled": "true" if "vm" in o else "false",
             "outbound_caller_id_number": o.get("outbound", ""), "call_timeout": "25",
             "description": name}
        if "vm" in o:
            v.update(voicemail_password=o["vm"], voicemail_mail_to=o.get("email", ""),
                     voicemail_file="attach" if o.get("attach") else "link")
        if "phone" in o:
            mac, template = o["phone"]
            v.update({"devices[0][line_number]": "1", "devices[0][device_address]": mac,
                      "devices[0][device_template]": template})
        fp.save("/app/extensions/extension_edit.php", v)
    ext_uuid = lambda n: sql(f"select extension_uuid from v_extensions where domain_uuid='{du}' and extension='{n}'")[0][0]  # noqa: E731

    # Recordings and hold music, uploaded through their pages.
    for i, name in enumerate(s["recordings"]):
        if not has("v_recordings", f"recording_filename='{name}.wav'"):
            fp.upload("/app/recordings/recordings.php", {"action": "upload"}, "file", f"{name}.wav",
                      tone(440 + 110 * i), pick=multipart)
    if s.get("music") and not sql(f"select 1 from v_music_on_hold where domain_uuid='{du}' and music_on_hold_name='{s['music']}'"):
        for i, track in enumerate(("calm-1", "calm-2")):
            fp.upload("/app/music_on_hold/music_on_hold.php",
                      {"action": "upload", "name_new": s["music"], "rate": "8000"} if i == 0 else
                      {"action": "upload", "name": sql(f"select music_on_hold_uuid from v_music_on_hold where domain_uuid='{du}' and music_on_hold_name='{s['music']}'")[0][0]},
                      "file", f"{track}.wav", tone(500 + 100 * i, 20), pick=multipart)

    # Forwarding, do not disturb and follow-me, as each phone's user sets them.
    for num, o in s.get("forwarding", {}).items():
        v = {}
        if "all" in o:
            v.update(forward_all_enabled="true", forward_all_destination=o["all"])
        if o.get("dnd"):
            v["do_not_disturb"] = "true"
        if "follow" in o:
            v["follow_me_enabled"] = "true"
            for i, d in enumerate(o["follow"]):
                v[f"destinations[{i}][destination]"] = d
                v[f"destinations[{i}][timeout]"] = "25"
        fp.save(f"/app/call_forward/call_forward_edit.php?id={ext_uuid(num)}", v)

    # Busy-lamp keys on a phone.
    for mac, keys in s.get("keys", {}).items():
        dev = sql(f"select device_uuid, device_vendor from v_devices where device_address='{mac}'")[0]
        if not sql(f"select 1 from v_device_keys where device_uuid='{dev[0]}'"):
            v = {}
            for i, (key_id, ext, label) in enumerate(keys):
                v.update({f"device_keys[{i}][device_key_category]": "programmable",
                          f"device_keys[{i}][device_key_id]": str(key_id),
                          f"device_keys[{i}][device_key_vendor]": dev[1],
                          f"device_keys[{i}][device_key_type]": "blf",
                          f"device_keys[{i}][device_key_line]": "1",
                          f"device_keys[{i}][device_key_value]": ext,
                          f"device_keys[{i}][device_key_label]": label})
            fp.save(f"/app/devices/device_edit.php?id={dev[0]}", v)

    for num, name, strategy, members, timeout in s.get("ring_groups", []):
        if not has("v_ring_groups", f"ring_group_extension='{num}'"):
            v = {"ring_group_name": name, "ring_group_extension": num, "ring_group_strategy": strategy,
                 "ring_group_timeout_action": to(timeout, domain), "ring_group_call_timeout": "30"}
            for i, m in enumerate(members):
                v.update({f"ring_group_destinations[{i}][destination_number]": m,
                          f"ring_group_destinations[{i}][destination_delay]": str(0 if strategy != "sequence" else 0),
                          f"ring_group_destinations[{i}][destination_timeout]": "20",
                          f"ring_group_destinations[{i}][destination_enabled]": "true"})
            fp.save("/app/ring_groups/ring_group_edit.php", v)

    if "queue" in s and not has("v_call_center_queues", f"queue_extension='{s['queue']['number']}'"):
        qd = s["queue"]
        for a in qd["agents"]:
            if not has("v_call_center_agents", f"agent_name='{a}'"):
                fp.save("/app/call_centers/call_center_agent_edit.php",
                        {"agent_name": a, "agent_id": a, "agent_password": "1" + a,
                         "agent_contact": f"user/{a}@{domain}", "agent_status": "Available"})
        fp.save("/app/call_centers/call_center_queue_edit.php", {
            "queue_name": qd["name"], "queue_extension": qd["number"], "queue_strategy": "round-robin",
            "queue_greeting": f"{qd['greeting']}.wav", "queue_moh_sound": f"local_stream://{domain}/{s['music']}" if s.get("music") else "",
            "queue_max_wait_time": "300", "queue_timeout_action": to(qd["timeout"], domain)})
        qu = sql(f"select call_center_queue_uuid from v_call_center_queues where domain_uuid='{du}' and queue_extension='{qd['number']}'")[0][0]
        tiers = {}
        for i, a in enumerate(qd["agents"]):
            au = sql(f"select call_center_agent_uuid from v_call_center_agents where domain_uuid='{du}' and agent_name='{a}'")[0][0]
            tiers.update({f"call_center_tiers[{i}][call_center_agent_uuid]": au,
                          f"call_center_tiers[{i}][tier_level]": "1", f"call_center_tiers[{i}][tier_position]": str(i + 1)})
        fp.save(f"/app/call_centers/call_center_queue_edit.php?id={qu}", tiers)

    if "conference" in s and not has("v_conference_centers", f"conference_center_extension='{s['conference']['number']}'"):
        c = s["conference"]
        fp.save("/app/conference_centers/conference_center_edit.php",
                {"conference_center_name": c["name"], "conference_center_extension": c["number"], "conference_center_pin_length": "4"})
        cu = sql(f"select conference_center_uuid from v_conference_centers where domain_uuid='{du}'")[0][0]
        fp.save(f"/app/conference_centers/conference_room_edit.php?conference_center_uuid={cu}",
                {"conference_center_uuid": cu, "conference_room_name": c["name"], "moderator_pin": c["moderator_pin"],
                 "participant_pin": c["pin"], "max_members": "20"})

    if "paging" in s and not has("v_paging_groups", f"paging_group_extension='{s['paging']['number']}'"):
        g = s["paging"]
        v = {"paging_group_name": g["name"], "paging_group_extension": g["number"]}
        for i, m in enumerate(g["members"]):
            v.update({f"paging_group_destinations[{i}][destination_number]": m,
                      f"paging_group_destinations[{i}][destination_enabled]": "true"})
        fp.save("/app/paging_groups/paging_group_edit.php", v)

    # IVRs last among these: FusionPBX keeps a key only if its destination exists.
    for name, num, greeting, options, exit_to, extra in s.get("ivrs", []):
        if not has("v_ivr_menus", f"ivr_menu_extension='{num}'"):
            v = {"ivr_menu_name": name, "ivr_menu_extension": num, "ivr_menu_greet_long": f"{greeting}.wav",
                 "ivr_menu_exit_action": to(exit_to, domain), "ivr_menu_timeout": "7000",
                 "ivr_menu_max_failures": "3", "ivr_menu_max_timeouts": "3", **extra}
            for i, (digits, target) in enumerate(options):
                v.update({f"ivr_menu_options[{i}][ivr_menu_option_digits]": digits,
                          f"ivr_menu_options[{i}][ivr_menu_option_param]": f"menu-exec-app:transfer {target} XML {domain}",
                          f"ivr_menu_options[{i}][ivr_menu_option_order]": str(i),
                          f"ivr_menu_options[{i}][ivr_menu_option_enabled]": "true"})
            fp.save("/app/ivr_menus/ivr_menu_edit.php", v)

    if "time_condition" in s and not has("v_dialplans", f"dialplan_number='{s['time_condition']['number']}'"):
        t = s["time_condition"]
        v = {"dialplan_name": t["name"], "dialplan_number": t["number"],
             "dialplan_anti_action": to(t["otherwise"], domain), "dialplan_time_zone": "Asia/Jerusalem"}
        for group, (conds, target) in t["groups"].items():
            v[f"dialplan_action[{group}]"] = to(target, domain)
            v[f"group_{group}"] = str(group)
            for n, (var, start, stop) in enumerate(conds):
                v.update({f"variable[custom][{group}][{n}]": var,
                          f"value[{group}][{n}][start]": start, f"value[{group}][{n}][stop]": stop})
        fp.save("/app/time_conditions/time_condition_edit.php", v)

    if "call_flow" in s and not has("v_call_flows", f"call_flow_extension='{s['call_flow']['number']}'"):
        c = s["call_flow"]
        fp.save("/app/call_flows/call_flow_edit.php", {
            "call_flow_name": c["name"], "call_flow_extension": c["number"], "call_flow_feature_code": c["code"],
            "call_flow_status": "true", "call_flow_label": "Day", "call_flow_alternate_label": "Night",
            "call_flow_destination": to(c["day"], domain), "call_flow_alternate_destination": to(c["night"], domain)})

    for number, cid, target, desc in s.get("numbers", []):
        if not sql(f"select 1 from v_destinations where domain_uuid='{du}' and destination_number='{number}' "
                   f"and coalesce(destination_description, '')='{q(desc)}'"):
            v = {"destination_type": "inbound", "destination_number": number, "domain_uuid": du,
                 "destination_actions[0]": to(target, domain), "destination_description": desc}
            if cid:
                v.update({"destination_conditions[0][condition_field]": "caller_id_number",
                          "destination_conditions[0][condition_expression]": cid[0],
                          "destination_conditions[0][condition_action]": to(cid[1], domain)})
            fp.save("/app/destinations/destination_edit.php", v)

    for number, name in s.get("blocked", []):
        if not has("v_call_block", f"call_block_number='{number}'"):
            fp.save("/app/call_block/call_block_edit.php", {"call_block_name": name, "call_block_number": number,
                                                          "call_block_action": "reject", "domain_uuid": du})

    for org, given, family, phones in s.get("contacts", []):
        if not has("v_contacts", f"contact_organization='{q(org)}'"):
            v = {"contact_organization": org, "contact_name_given": given, "contact_name_family": family}
            for i, (label, number) in enumerate(phones):
                v.update({f"contact_phones[{i}][phone_label]": label, f"contact_phones[{i}][phone_number]": number})
                if i:  # rows past the first get their ids from the page's script
                    row = str(uuid.uuid4())
                    v.update({f"contact_phones[{i}][uuid]": row, f"contact_phones[{i}][contact_phone_uuid]": row,
                              f"contact_phones[{i}][domain_uuid]": du})
            fp.save("/core/contacts/contact_edit.php", v)

    if "gateway" in s and not sql(f"select 1 from v_gateways where gateway='{s['gateway']}'"):
        fp.save("/app/gateways/gateway_edit.php", {
            "gateway": s["gateway"], "username": "sample", "password": "carrier-secret",
            "proxy": "carrier.example.test", "register": "true", "domain_uuid": du})
    if "gateway" in s and not has("v_dialplans", "dialplan_description='Israel'"):
        gw = sql(f"select gateway_uuid from v_gateways where gateway='{s['gateway']}'")[0][0]
        fp.save("/app/dialplan_outbound/dialplan_outbound_add.php", {
            "gateway": f"{gw}:{s['gateway']}", "dialplan_expression": "^(0\\d{8,9})$",
            "dialplan_description": "Israel"})

    print(domain, sql(f"select extension, effective_caller_id_name from v_extensions where domain_uuid='{du}' order by 1"))
    print(domain, sql(f"select d.device_address, d.device_template, l.user_id from v_devices d "
                      f"left join v_device_lines l using (device_uuid) where d.domain_uuid='{du}'"))


SAMPLES = {
    "dental.lab.test": {
        "extensions": [
            ("101", "Reception", dict(vm="4821", email="reception@example.test", attach=True,
                                      outbound="035551000", phone=("805ec0aa0101", "yealink/t46u"))),
            ("102", "Dr. Cohen", dict(vm="7310", email="cohen@example.test",
                                      phone=("000b82aa0102", "grandstream/grp2612"))),
            ("103", "Dr. Levi", dict(vm="2468", email="levi@example.test", attach=True,
                                     phone=("0c383eaa0103", "fanvil/x4u"))),
            ("104", "Hygienist", dict(vm="1357", phone=("64167faa0104", "polycom/5.x"))),
            ("105", "Billing", dict(vm="9182", email="billing@example.test")),
            ("106", "Support A", dict()),
            ("107", "Support B", dict()),
            ("108", "Lobby / לובי / الردهة", dict()),
        ],
        "recordings": ["welcome", "main-menu", "closed", "holiday", "support-wait", "billing-menu"],
        "music": "dental",
        "forwarding": {"102": {"follow": ["102", "0521110002"]}, "103": {"all": "0521110003"},
                       "104": {"dnd": True}},
        "keys": {"805ec0aa0101": [(1, "102", "Dr. Cohen"), (2, "103", "Dr. Levi")],
                 "000b82aa0102": [(1, "101", "Reception")]},
        "ring_groups": [("600", "Front desk", "simultaneous", ["101", "102", "0521110009"], "*99101"),
                        ("601", "Doctors", "sequence", ["102", "103"], "*99102"),
                        ("602", "Support hunt", "rollover", ["106", "107"], "hangup"),
                        ("603", "Assistants", "random", ["104", "105"], "101")],
        "queue": {"number": "700", "name": "Support", "agents": ["106", "107"], "greeting": "support-wait",
                  "timeout": "*99105"},
        "conference": {"number": "800", "name": "Staff meeting", "pin": "1234", "moderator_pin": "9876"},
        "paging": {"number": "900", "name": "All desks", "members": ["101", "102", "103", "104"]},
        "ivrs": [("Closed", "5009", "closed", [], "hangup", {}),
                 ("Holiday", "5008", "holiday", [], "*99101", {}),
                 ("Billing menu", "5001", "billing-menu", [("1", "105"), ("2", "*99105")], "105", {}),
                 ("Main menu", "5000", "main-menu",
                  [("1", "600"), ("2", "700"), ("3", "601"), ("4", "603"), ("5", "800"),
                   ("6", "5001"), ("0", "101")], "*99101", {"ivr_menu_direct_dial": "true"})],
        # FreeSWITCH counts weekdays from Sunday (1).
        "time_condition": {"name": "Business hours", "number": "7000", "otherwise": "5009", "groups": {
            100: ([("mon", "12", "12"), ("mday", "25", "25")], "5008"),
            105: ([("mon", "4", "4"), ("mday", "10", "12")], "5008"),
            500: ([("wday", "1", "5"), ("time-of-day", "08:00", "17:00")], "5000"),
            505: ([("wday", "6", "6"), ("time-of-day", "08:00", "13:00")], "5000")}},
        "call_flow": {"name": "Night mode", "number": "30", "code": "*30", "day": "7000", "night": "5009"},
        # A caller ID condition sends one caller elsewhere (FusionPBX keeps one row per number).
        "numbers": [("035551000", ("0521234567", "102"), "30", "Main number"),
                    ("035551001", "", "105", "Billing direct"),
                    ("035551002", "", "700", "Support line")],
        "blocked": [("0599999999", "Spam caller"), ("0598888888", "Robocall")],
        "contacts": [("Dental Supply Ltd", "Dental", "Supply", [("work", "035559001")]),
                     ("Lab Services", "Lab", "Services", [("mobile", "0521119002"), ("work", "035559002")])],
        "gateway": "Carrier-A",
    },
    "law.lab.test": {
        "extensions": [
            ("201", "Front office", dict(vm="5150", email="office@example.test",
                                         phone=("805ec0bb0201", "yealink/t54w"))),
            ("202", "Partner", dict(vm="6262")),
            ("203", "Paralegal", dict()),
        ],
        "recordings": ["law-welcome"],
        "ring_groups": [("600", "Lawyers", "simultaneous", ["201", "202"], "*99201")],
        "ivrs": [("Law main", "5000", "law-welcome", [("1", "202"), ("2", "203"), ("0", "201")], "600", {})],
        "numbers": [("039990000", "", "5000", "Main number")],
    },
}


def main():
    fp = FusionPBX()
    fp.login()
    for domain in SAMPLES:
        if not sql(f"select 1 from v_domains where domain_name='{domain}'"):
            fp.save("/core/domains/domain_edit.php", {"domain_name": domain, "domain_description": "Sample"})
    for domain, s in SAMPLES.items():
        company(fp, domain, s)
    save_copy()


def save_copy():
    """FusionPBX keeps no backup of one company: its database and its files, as found, for #78."""
    version = sh("cd /var/www/fusionpbx && git describe --tags 2>/dev/null || echo unknown").strip()
    sh("cd /tmp && rm -f /tmp/fusionpbx.dump /tmp/fusionpbx-files.tar.gz && "
       "sudo -u postgres pg_dump -Fc fusionpbx > /tmp/fusionpbx.dump && "
       "tar czf /tmp/fusionpbx-files.tar.gz -C / var/lib/freeswitch/recordings var/lib/freeswitch/storage "
       "$(cd / && ls -d usr/share/freeswitch/sounds/music/*.*)")
    for name in ("fusionpbx.dump", "fusionpbx-files.tar.gz"):
        out = f"{lab.LAB}/mig/fusionpbx-{version}-sample-{name}"
        with open(out, "wb") as f:
            subprocess.run(VIA + [f"sudo cat /tmp/{name}"], stdout=f, check=True)
        print(out)


if __name__ == "__main__":
    main()
