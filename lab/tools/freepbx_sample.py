#!/usr/bin/env python3
"""Lab only (#74): a sample company on a FreePBX 16 or 17 test server, made through FreePBX's own
web forms as an admin would (and its module functions where the page is built by JavaScript), so
its backup looks like a real one. Everything is made up. Runs again without duplicating.

usage: lab/tools/freepbx_sample.py <freepbx-ip>
The admin password is in ~/.local/share/qpbx-lab/mig/freepbx-admin-password (made if missing);
a fresh server gets that admin, its first-run wizards skipped and its firewall off.
"""
import html.parser
import json
import http.cookiejar
import os
import re
import secrets
import shlex
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402

IP = sys.argv[1]
BASE = f"http://{IP}"
VIA = lab.ssh_to(IP)
PW_FILE = f"{lab.LAB}/mig/freepbx-admin-password"


def sh(cmd, check=True):
    r = lab.run(VIA, "sudo bash -c " + shlex.quote(cmd))
    if check and r.returncode:
        raise SystemExit(f"{cmd}: {r.stderr}")
    return r.stdout


def sql(query):
    return [line.split("\t") for line in sh(f"mysql -N asterisk -e {shlex.quote(query)}").splitlines()]


def php(code):
    # FreePBX's bootstrap leaves a non-zero exit status (151) even when all went well.
    return sh("php -r " + shlex.quote('include "/etc/freepbx.conf"; ' + code), check=False)


class Form(html.parser.HTMLParser):
    """The fields of each <form> as a browser would send them, and each select's options."""

    def __init__(self):
        super().__init__()
        self.forms, self.cur, self.sel, self.text = [], None, None, None

    def handle_starttag(self, tag, a):
        a = dict(a)
        if tag == "form":
            self.cur = {"attrs": a, "fields": [], "selects": {}}
            self.forms.append(self.cur)
        if self.cur is None:
            return
        name = a.get("name")
        if tag == "input" and name:
            kind = (a.get("type") or "text").lower()
            if kind in ("submit", "button", "image", "file", "reset"):
                return
            if kind in ("radio", "checkbox") and "checked" not in a:
                return
            self.cur["fields"].append((name, a.get("value", "on" if kind == "checkbox" else "")))
        elif tag == "select" and name:
            self.sel = {"name": name, "first": None, "chosen": None, "multiple": "multiple" in a}
            self.cur["selects"][name] = []
        elif tag == "option" and self.sel:
            v = a.get("value", "")
            self.cur["selects"][self.sel["name"]].append(v)
            self.sel["first"] = v if self.sel["first"] is None else self.sel["first"]
            if "selected" in a:
                if self.sel["multiple"]:
                    self.cur["fields"].append((self.sel["name"], v))
                else:
                    self.sel["chosen"] = v
        elif tag == "textarea" and name:
            self.text = [name, ""]

    def handle_data(self, d):
        if self.text:
            self.text[1] += d

    def handle_endtag(self, tag):
        if tag == "select" and self.sel:
            v = self.sel["chosen"] if self.sel["chosen"] is not None else self.sel["first"]
            if not self.sel["multiple"] and v is not None:
                self.cur["fields"].append((self.sel["name"], v))
            self.sel = None
        elif tag == "textarea" and self.text:
            self.cur["fields"].append(tuple(self.text))
            self.text = None
        elif tag == "form":
            self.cur = None


class FreePBX:
    def __init__(self):
        jar = http.cookiejar.CookieJar()
        self.op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
        # FreePBX refuses a change whose Referer is not its own page (CHECKREFERER).
        self.op.addheaders = [("Referer", BASE + "/admin/config.php"),
                              ("User-Agent", "Mozilla/5.0 (X11; Linux x86_64) qpbx-lab")]
        os.makedirs(os.path.dirname(PW_FILE), exist_ok=True)
        if not os.path.exists(PW_FILE):
            with open(os.open(PW_FILE, os.O_WRONLY | os.O_CREAT, 0o600), "w") as f:
                f.write(secrets.token_urlsafe(14))
        self.pw = open(PW_FILE).read().strip()

    def req(self, path, data=None):
        body = urllib.parse.urlencode(data, doseq=True).encode() if data is not None else None
        try:
            return self.op.open(BASE + path, body, timeout=180).read().decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            page = re.sub(r"(?s)<script.*?</script>|<style.*?</style>|<[^>]+>", " ", e.read().decode())
            raise SystemExit(f"{path}: {e.code} {' '.join(page.split())[:600]}")

    def login(self):
        if "setup_admin" in self.req("/admin/config.php"):
            self.req("/admin/config.php", {
                "action": "setup_admin", "username": "admin", "password1": self.pw,
                "password2": self.pw, "email": "admin@example.test", "system_ident": "Sample",
                "auto_module_updates": "disabled", "auto_module_security_updates": "emailonly",
                "unsigned_module_emails": "disabled", "update_every": "saturday",
                "update_period": "0to4"})
        self.req("/admin/config.php", {"username": "admin", "password": self.pw})
        php('FreePBX::Firewall()->setConfig("abortoobe", true);')
        sh("fwconsole firewall disable >/dev/null 2>&1 || true")
        for _ in range(15):
            page = self.req("/admin/config.php")
            f = self.form_of(page)
            if not f or "oobesubmit" not in dict(f["fields"]):
                return
            data = dict(f["fields"])
            for b in re.findall(r"""<button[^>]*skip-button[^>]*name=["']([^"']+)""", page):
                data[b] = "1"
            self.req("/admin/config.php", data)

    @staticmethod
    def form_of(page):
        p = Form()
        p.feed(page)
        forms = [f for f in p.forms if f["fields"]]
        return max(forms, key=lambda f: len(f["fields"])) if forms else None

    def form(self, path):
        return self.form_of(self.req(path))

    def submit(self, path, values, drop=()):
        f = self.form(path)
        data = [(k, v) for k, v in f["fields"] if k not in values and k not in drop]
        for k, v in values.items():
            data += [(k, x) for x in (v if isinstance(v, list) else [v])]
        action = f["attrs"].get("action") or path
        action = "/admin/config.php" + action if action.startswith("?") else action
        action = action if action.startswith("/") else "/admin/" + action
        return self.req(action, data)

    def dests(self):
        """Every destination a form offers: category => its values."""
        f = self.form("/admin/config.php?display=ringgroups&view=form")
        return {k[:-1]: v for k, v in f["selects"].items() if k.endswith("0") and k != "goto0"}


def main():
    fp = FreePBX()
    fp.login()
    exists = lambda q: bool(sql(q))  # noqa: E731

    # Recordings: files where an upload lands, then saved as FreePBX's page saves them.
    tones = {"welcome": 440, "main-menu": 550, "closed": 660, "holiday": 770, "support-wait": 880,
             "billing-menu": 990}
    for name, hz in tones.items():
        if not exists(f"select 1 from recordings where displayname='{name}'"):
            sh(f"d=/var/lib/asterisk/sounds/en/custom; mkdir -p $d && sox -n -r 8000 -c 1 -b 16 "
               f"$d/{name}.wav synth 3 sine {hz} && chown -R asterisk:asterisk $d")
            fp.req("/admin/ajax.php?module=recordings&command=save", {
                "id": "", "name": name, "description": name.replace("-", " ").capitalize(),
                "playback[]": "custom/" + name, "fcode": "0", "fcode_pass": "", "language": "en"})
    rec = {n: i for i, n in sql("select id, displayname from recordings")}

    # Extensions (PJSIP): voicemail, caller IDs, call waiting, follow-me; names in three scripts.
    exts = [
        ("101", "Reception", dict(vm="4821", email="reception@example.test", attach="yes",
                                  outboundcid="035551000")),
        ("102", "Dr. Cohen", dict(vm="7310", email="cohen@example.test", attach="no",
                                  followme=["102", "0521110002#"])),
        ("103", "Dr. Levi", dict(vm="2468", email="levi@example.test", attach="yes")),
        ("104", "Hygienist", dict(vm="1357")),
        ("105", "Billing", dict(vm="9182", email="billing@example.test", attach="no")),
        ("106", "Support A", dict(callwaiting="disabled")),
        ("107", "Support B", dict()),
        ("108", "Lobby / לובי / الردهة", dict()),
    ]
    for num, name, o in exts:
        if exists(f"select 1 from users where extension='{num}'"):
            continue
        v = {"extension": num, "name": name, "devinfo_secret": f"Sample-{num}-{secrets.token_hex(6)}",
             "callwaiting": o.get("callwaiting", "enabled"), "outboundcid": o.get("outboundcid", "")}
        if "vm" in o:
            v.update(vm="enabled", vmpwd=o["vm"], email=o.get("email", ""),
                     attach="attach=" + o.get("attach", "no"))
        else:
            v["vm"] = "disabled"
        if "followme" in o:
            v.update(fmfm_ddial="enabled", fmfm_grplist="\n".join(o["followme"]),
                     fmfm_grptime="25", fmfm_strategy="ringallv2-prim")
        fp.submit("/admin/config.php?display=extensions&tech_hardware=pjsip_generic", v)
    # States phones set with feature codes: forward always (*72) on 103, do not disturb on 104.
    sh("asterisk -rx 'database put CF 103 0521110003' >/dev/null; "
       "asterisk -rx 'database put DND 104 YES' >/dev/null")
    # Greetings and one message, as Asterisk writes them.
    for box in ("101", "102"):
        sh(f"d=/var/spool/asterisk/voicemail/default/{box}; mkdir -p $d/INBOX && "
           f"sox -n -r 8000 -c 1 -b 16 $d/unavail.wav synth 2 sine 300 && "
           f"sox -n -r 8000 -c 1 -b 16 $d/busy.wav synth 2 sine 350 && "
           f"chown -R asterisk:asterisk /var/spool/asterisk/voicemail")
    D = fp.dests()

    def dest(i, cat, suffix):
        val = next(x for x in D[cat] if x == suffix or suffix in x.split(","))
        return {f"goto{i}": cat, f"{cat}{i}": val}

    # Music on hold: a class of its own with two tracks.
    if not exists("select 1 from music where category='dental'"):
        fp.req("/admin/config.php?display=music", {"action": "addnew", "category": "dental",
                                                   "type": "files"})
        sh("d=/var/lib/asterisk/moh/dental; mkdir -p $d && "
           "sox -n -r 8000 -c 1 -b 16 $d/calm-1.wav synth 20 sine 500 && "
           "sox -n -r 8000 -c 1 -b 16 $d/calm-2.wav synth 20 sine 600 && chown -R asterisk: $d")

    # Announcements.
    for desc, r, skip, d in [("Closed", "closed", "", ("Terminate_Call", "hangup")),
                             ("Holiday", "holiday", "1", ("Voicemail", "vmu101"))]:
        if not exists(f"select 1 from announcement where description='{desc}'"):
            fp.submit("/admin/config.php?display=announcement&view=form",
                      {"description": desc, "recording_id": rec[r], "allow_skip": skip,
                       **dest(0, *d)})
    D = fp.dests()

    # Ring groups, one per strategy, one with an outside number.
    groups = [("600", "Front desk", "ringall", ["101", "102", "0521110009#"], ("Voicemail", "vmu101")),
              ("601", "Doctors", "hunt", ["102", "103"], ("Voicemail", "vmu102")),
              ("602", "Support hunt", "memoryhunt", ["106", "107"], ("Terminate_Call", "hangup")),
              ("603", "Assistants", "random", ["104", "105"], ("Extensions", "101"))]
    for num, desc, strat, members, d in groups:
        if not exists(f"select 1 from ringgroups where grpnum='{num}'"):
            fp.submit("/admin/config.php?display=ringgroups&view=form",
                      {"account": num, "description": desc, "strategy": strat,
                       "grplist": "\n".join(members), "grptime": "25", **dest(0, *d)})

    # A queue: static and dynamic agents, join announcement, its own hold music, failover.
    if not exists("select 1 from queues_config where extension='700'"):
        fp.submit("/admin/config.php?display=queues&view=form", {
            "account": "700", "name": "Support", "strategy": "rrmemory", "members": "106,0\n107,0",
            "dynmembers": "105,1", "joinannounce_id": rec["support-wait"], "music": "dental",
            "maxwait": "300", "timeout": "20", "announcefreq": "30", "announceposition": "yes",
            "announceholdtime": "yes", **dest(0, "Voicemail", "vmu105")})

    if not exists("select 1 from meetme where exten='800'"):
        fp.submit("/admin/config.php?display=conferences&view=form",
                  {"account": "800", "name": "Staff meeting", "userpin": "1234", "adminpin": "9876"})
    if not exists("select 1 from paging_config where page_group='900'"):
        fp.submit("/admin/config.php?display=paging&view=form",
                  {"pagenbr": "900", "description": "All desks", "pagelist[]": ["101", "102", "103", "104"]})
    if not exists("select 1 from miscdests where description='Doctor mobile'"):
        fp.req("/admin/config.php?display=miscdests",
               {"action": "add", "description": "Doctor mobile", "destdial": "0521110002"})
    D = fp.dests()

    # IVRs: a billing menu inside the main menu.
    def ivr(name, ann, entries, timeout_dest):
        # The page's JavaScript copies each row's destination into entries[goto][] and the
        # timeout and invalid ones into their hidden fields; this sends what it would. An IVR
        # already here is saved again through its edit page.
        found = sql(f"select id from ivr_details where name='{name}'")
        path = (f"/admin/config.php?display=ivr&action=edit&id={found[0][0]}" if found
                else "/admin/config.php?display=ivr&action=add")
        value = lambda d: dest(0, *d)[f"{d[0]}0"]  # noqa: E731
        fp.submit(path, {
            "name": name, "description": name, "announcement": rec[ann], "directdial": "ext-local",
            "timeout_time": "7", "timeout_destination": value(timeout_dest),
            "invalid_destination": value(("Terminate_Call", "hangup")),
            "entries[ext][]": [k for k, _ in entries], "entries[goto][]": [value(d) for _, d in entries],
            "entries[ivr_ret][]": ["0"] * len(entries)}, drop=("entries[ivr_ret][DESTID]",))

    ivr("Billing menu", "billing-menu", [("1", ("Extensions", "105")),
                                         ("2", ("Announcements", "app-announcement-2"))],
        ("Extensions", "105"))
    D = fp.dests()
    ivr_id = lambda name: "ivr-" + sql(f"select id from ivr_details where name='{name}'")[0][0]  # noqa: E731
    ivr("Main menu", "main-menu", [("1", ("Ring_Groups", "600")), ("2", ("Queues", "700")),
                                   ("3", ("Ring_Groups", "601")), ("4", ("Misc_Destinations", "ext-miscdests")),
                                   ("5", ("Conferences", "800")), ("6", ("IVR", ivr_id("Billing menu"))),
                                   ("0", ("Extensions", "101"))],
        ("Voicemail", "vmu101"))
    D = fp.dests()

    # Time groups (hours, weekdays, dates) and time conditions, one inside the other.
    def timegroup(name, rows):
        if exists(f"select 1 from timegroups_groups where description='{name}'"):
            return
        v = {"description": name}
        for i, r in enumerate(rows):
            for k, x in r.items():
                v[f"times[{i}][{k}]"] = x
        fp.submit("/admin/config.php?display=timegroups&view=form", v,
                  drop=tuple(f"times[0][{k}]" for k in ("hour_start", "minute_start", "hour_finish",
                             "minute_finish", "wday_start", "wday_finish", "mday_start", "mday_finish",
                             "month_start", "month_finish")))

    day = {"mday_start": "-", "mday_finish": "-", "month_start": "-", "month_finish": "-"}
    timegroup("Office hours", [
        {"hour_start": "8", "minute_start": "0", "hour_finish": "17", "minute_finish": "0",
         "wday_start": "sun", "wday_finish": "thu", **day},
        {"hour_start": "8", "minute_start": "0", "hour_finish": "13", "minute_finish": "0",
         "wday_start": "fri", "wday_finish": "fri", **day}])
    any_time = {"hour_start": "-", "minute_start": "-", "hour_finish": "-", "minute_finish": "-",
                "wday_start": "-", "wday_finish": "-"}
    timegroup("Holidays", [
        {**any_time, "mday_start": "25", "mday_finish": "25", "month_start": "dec", "month_finish": "dec"},
        {**any_time, "mday_start": "10", "mday_finish": "12", "month_start": "apr", "month_finish": "apr"}])
    tg = {n: i for i, n in sql("select id, description from timegroups_groups")}

    def timecondition(name, group, yes, no):
        if not exists(f"select 1 from timeconditions where displayname='{name}'"):
            fp.submit("/admin/config.php?display=timeconditions&view=form",
                      {"displayname": name, "mode": "time-group", "time": tg[group],
                       "timezone": "Asia/Jerusalem", **dest(0, *yes), **dest(1, *no)})

    timecondition("Business hours", "Office hours", ("IVR", ivr_id("Main menu")), ("Announcements", "app-announcement-1"))
    D = fp.dests()
    business = sql("select timeconditions_id from timeconditions where displayname='Business hours'")[0][0]
    timecondition("Holiday check", "Holidays", ("Announcements", "app-announcement-2"),
                  ("Time_Conditions", f"timeconditions,{business},1"))
    D = fp.dests()
    holiday = sql("select timeconditions_id from timeconditions where displayname='Holiday check'")[0][0]

    # Day/night (Call Flow Control, *280): day follows the holiday check, night is closed.
    if not exists("select 1 from daynight where ext='0' and dmode='fc_description'"):
        fp.submit("/admin/config.php?display=daynight&view=form",
                  {"action": "add", "itemid": "0", "fc_description": "Night mode",
                   **dest(0, "Time_Conditions", f"timeconditions,{holiday},1"),
                   **dest(1, "Announcements", "app-announcement-1")})
    D = fp.dests()

    # Blocked numbers and the shared phonebook.
    for num, desc in [("0599999999", "Spam caller"), ("0598888888", "Robocall")]:
        fp.req("/admin/ajax.php?module=blacklist&command=add", {"number": num, "description": desc})
    php('$cm = FreePBX::Contactmanager(); foreach ($cm->getGroups() as $g) { if ($g["name"] == "Suppliers") exit; }'
        '$g = $cm->addGroup("Suppliers", "external");'
        '$cm->addEntryByGroupID($g["id"], ["displayname" => "Dental Supply Ltd", "fname" => "Dental",'
        ' "lname" => "Supply", "company" => "Dental Supply Ltd", "numbers" => [["number" => "035559001",'
        ' "type" => "work", "flags" => []]], "emails" => [], "websites" => [], "xmpps" => []]);'
        '$cm->addEntryByGroupID($g["id"], ["displayname" => "Lab Services", "fname" => "Lab",'
        ' "lname" => "Services", "company" => "Lab Services", "numbers" => [["number" => "0521119002",'
        ' "type" => "cell", "flags" => []], ["number" => "035559002", "type" => "work", "flags" => []]],'
        ' "emails" => [], "websites" => [], "xmpps" => []]);')

    # A carrier trunk and the outbound routes through it.
    if not exists("select 1 from trunks where channelid='Carrier A'"):
        fp.submit("/admin/config.php?display=trunks&tech=pjsip", {
            "trunk_name": "Carrier A", "outcid": "035551000", "username": "sample", "secret": "carrier-secret",
            "sip_server": "carrier.example.test", "sip_server_port": "5060"})
    trunk = sql("select trunkid from trunks where channelid='Carrier A'")[0][0]
    for name, patterns, emergency in [("Israel", ["0XXXXXXXX", "0XXXXXXXXX"], ""), ("Emergency", ["1XX"], "YES")]:
        if not exists(f"select 1 from outbound_routes where name='{name}'"):
            fp.submit("/admin/config.php?display=routing&view=form", {
                "routename": name, "emergency": emergency, "trunkpriority[]": [trunk],
                # The page sends its pattern rows as JSON.
                "dialpatterndata": json.dumps([{"prepend_digit": "", "pattern_prefix": "",
                                                "pattern_pass": p, "match_cid": ""} for p in patterns])})

    # Numbers: the main one through day/night, direct ones, a VIP caller, and any other number.
    dids = [("035551000", "", "Main number", ("Call_Flow_Control", "app-daynight,0,1"), "dental"),
            ("035551000", "0521234567", "VIP to Dr. Cohen", ("Extensions", "102"), "default"),
            ("035551001", "", "Billing direct", ("Extensions", "105"), "default"),
            ("035551002", "", "Support line", ("Queues", "700"), "dental"),
            ("", "", "Any other number", ("Ring_Groups", "600"), "default")]
    for did, cid, desc, d, moh in dids:
        if not exists(f"select 1 from incoming where extension='{did}' and cidnum='{cid}'"):
            fp.submit("/admin/config.php?display=did&view=form",
                      {"extension": did, "cidnum": cid, "description": desc, "mohclass": moh, **dest(0, *d)})

    fp.submit("/admin/config.php?display=parking&action=modify&id=1", {"numslots": "10"})
    sh("fwconsole reload >/dev/null")
    counts = {t: sql(f"select count(*) from {t}")[0][0] for t in
              ("users", "ringgroups", "queues_config", "ivr_details", "timeconditions", "announcement",
               "incoming", "meetme", "paging_config", "daynight", "miscdests", "outbound_routes")}
    print(counts)
    backup(fp)


def backup(fp):
    """A backup of every module by FreePBX's Backup module, copied to the lab folder."""
    jobs = [i for i, n in sql("select `id`, `val` from kvstore_FreePBX_modules_Backup "
                              "where `key`='backup_name'")]
    if not jobs:
        items = fp.req("/admin/ajax.php?module=backup&command=backupItems&id=")
        storage = re.search(r'"value":"(Local_[^"]+)"',
                            fp.req("/admin/ajax.php?module=backup&command=backupStorage&id=")).group(1)
        fp.req("/admin/config.php?display=backup", {
            "backup_name": "sample", "backup_description": "Sample company", "backup_items": items,
            "backup_storage[]": storage, "schedule_enabled": "no", "maintage": "0", "maintruns": "0"})
        jobs = [i for i, n in sql("select `id`, `val` from kvstore_FreePBX_modules_Backup "
                                  "where `key`='backup_name'")]
    sh(f"fwconsole backup --backup={jobs[0]} >/dev/null 2>&1")
    newest = sh("ls -t $(find /var/spool/asterisk/backup -name '*.tar.gz') | head -1").strip()
    version = sh("fwconsole -V | grep -o '[0-9][0-9.]*' | head -1").strip()
    out = f"{lab.LAB}/mig/freepbx-{version}-sample.tar.gz"
    with open(out, "wb") as f:
        subprocess.run(VIA + [f"sudo cat {shlex.quote(newest)}"], stdout=f, check=True)
    print(out)


if __name__ == "__main__":
    main()
