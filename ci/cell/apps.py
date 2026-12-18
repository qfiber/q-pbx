"""Two app servers in the cell (cells step 6): one Erlang cluster, one leader for call control and
what runs once, files in S3 (Garage on the backup container). The leader stopped: the other takes
over at once, and calls, registrations, live views and jobs go on through it."""

import json
import os
import shlex

import qpbx_lab as lab
from cell import check, echo_call, ended, ip_of, on, sh, sipp, wait, PHONES

GARAGE = "docker.io/dxflrs/garage:v1.1.0"
STORE = "cell-backup"
APPS = ["cell-app", "cell-data-b"]


def s3_store(work):
    """Garage on the backup container, HTTPS on port 9000 through nginx with a throwaway CA, a
    bucket and a key: the playbook's storage settings into work/s3.json."""
    ip = ip_of(STORE)
    sh(f"cd {work} && openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 -subj /CN=cell-ca "
       "-keyout ca.key -out ca.pem 2>/dev/null && openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes "
       "-subj /CN=s3 -keyout s3.key -out s3.csr 2>/dev/null && openssl x509 -req -in s3.csr -CA ca.pem -CAkey ca.key "
       f"-CAcreateserial -days 2 -extfile <(printf 'subjectAltName=IP:{ip}') -out s3.pem 2>/dev/null",
       executable="/bin/bash")
    ctr = sh(["podman", "create", GARAGE]).stdout.strip()
    sh(["podman", "cp", f"{ctr}:/garage", f"{work}/garage"])
    sh(["podman", "rm", ctr])
    for f, dest in (("garage", "/usr/local/bin/garage"), ("s3.pem", "/etc/s3.pem"), ("s3.key", "/etc/s3.key")):
        sh(["podman", "cp", f"{work}/{f}", f"{STORE}:{dest}"])
    secret = os.urandom(32).hex()
    on(STORE, f"""set -e
apt-get -qq update
DEBIAN_FRONTEND=noninteractive apt-get -qq install -y nginx >/dev/null
mkdir -p /var/lib/garage
cat > /etc/garage.toml <<TOML
metadata_dir = "/var/lib/garage/meta"
data_dir = "/var/lib/garage/data"
db_engine = "sqlite"
replication_factor = 1
rpc_bind_addr = "127.0.0.1:3901"
rpc_public_addr = "127.0.0.1:3901"
rpc_secret = "{secret}"
[s3_api]
s3_region = "garage"
api_bind_addr = "127.0.0.1:3900"
root_domain = ".s3.garage.localhost"
TOML
systemd-run --unit garage /usr/local/bin/garage server
g() {{ RUST_LOG=warn garage "$@"; }}
for _ in $(seq 30); do g status >/dev/null 2>&1 && break; sleep 1; done
g layout assign -z dc1 -c 1G "$(g node id -q | cut -d@ -f1)" >/dev/null
g layout apply --version 1 >/dev/null
g bucket create qpbx-files >/dev/null
g key create qpbx >/dev/null
g bucket allow --read --write qpbx-files --key qpbx >/dev/null
cat > /etc/nginx/sites-enabled/s3 <<'NGINX'
server {{
  listen 9000 ssl;
  ssl_certificate /etc/s3.pem;
  ssl_certificate_key /etc/s3.key;
  client_max_body_size 0;
  location / {{ proxy_pass http://127.0.0.1:3900; proxy_set_header Host $http_host; }}
}}
NGINX
systemctl reload-or-restart nginx""", check=True, timeout=300)
    keys = on(STORE, "RUST_LOG=warn garage key info qpbx --show-secret", check=True).stdout
    settings = {
        "qpbx_storage_type": "s3", "qpbx_storage_s3_endpoint": ip, "qpbx_storage_s3_port": 9000,
        "qpbx_storage_s3_bucket": "qpbx-files", "qpbx_storage_s3_region": "garage",
        "qpbx_storage_s3_uri_style": "path",
        "qpbx_storage_s3_access_key": keys.split("Key ID:")[1].split()[0],
        "qpbx_storage_s3_secret_key": keys.split("Secret key:")[1].split()[0],
        "qpbx_storage_s3_ca_pem": open(f"{work}/ca.pem").read(),
    }
    with open(f"{work}/s3.json", "w") as f:
        json.dump(settings, f)


def rpc(host, code):
    return lab.app(["podman", "exec", host, "bash", "-c"], code)


def state(host):
    """`{nodes, leader}` of the app on host, or None when it does not answer."""
    try:
        return rpc(host, 'IO.puts("JSON" <> Jason.encode!(%{nodes: Node.list(), leader: QPBX.Core.Leader.leader?()}))')
    except SystemExit:
        return None


def leads(host):
    s = state(host)
    return s is not None and s["leader"]


def run(dom, pw):
    a, b = APPS
    # cell-app leads from here (Kamailio reports to it first, so stopping it also tests the switch).
    if leads(b):
        on(b, "systemctl restart qpbx")
    wait(lambda: leads(a) and state(b) is not None, 90)
    sa, sb = state(a), state(b)
    check("two app servers, one cluster", sa and sb and f"qpbx@{ip_of(b)}" in sa["nodes"]
          and f"qpbx@{ip_of(a)}" in sb["nodes"], f"{sa} {sb}")
    check("one leader", sa and sb and sa["leader"] and not sb["leader"], f"{sa} {sb}")
    # The cluster's link is TLS with the cell's certificate (a node on plain TCP is refused by
    # inet_tls itself).
    proto = 'IO.puts("JSON" <> Jason.encode!(:init.get_argument(:proto_dist) |> elem(1) |> hd() |> hd() |> to_string()))'
    protos = [rpc(h, proto) for h in (a, b)]
    check("the app servers talk over TLS", protos == ["inet_tls", "inet_tls"], f"{protos}")

    key = rpc(b, '{:ok, k} = QPBX.Storage.put("prompts", "from site B"); IO.puts("JSON" <> Jason.encode!(k))')
    got = rpc(a, f'{{:ok, d}} = QPBX.Storage.get("{key}"); :ok = QPBX.Storage.delete("{key}"); '
                 'IO.puts("JSON" <> Jason.encode!(d))')
    check("a file one app server stores, the other reads (S3)", got == "from site B", got)

    call = echo_call(5078, pw["101"], 8000)
    n = wait(lambda: rpc(b, 'IO.puts("JSON" <> Jason.encode!(QPBX.Telephony.active_calls()))') == 1, 6)
    check("the other app server sees the leader's live calls", n is not None)
    ended(call)

    # The leader stops.
    on(a, "systemctl stop qpbx", timeout=90)
    t = wait(lambda: leads(b), 30)
    check("the leader stopped: the other takes over", t is not None, f"{t:.0f} s" if t is not None else "")
    up = wait(lambda: all(m["connected"] for m in rpc(b, 'IO.puts("JSON" <> Jason.encode!(QPBX.Telephony.media_servers()))')), 30)
    check("the new leader drives both media servers", up is not None)
    new = on(PHONES, sipp("cell-app", "call_phone", 5079, "101", {"to": "*43", "domain": dom},
                          f"-au 101 -ap {shlex.quote(pw['101'])} -d 1000", 20), timeout=50)
    check("a call goes through the new leader", "EXIT 0" in new.stdout, new.stdout.strip())
    # The first report after the stop is lost (Kamailio then switches app servers); the phone's
    # next registration reaches the new leader.
    for _ in range(2):
        on(PHONES, sipp("cell-app", "register", 5064, "102", {"domain": dom}, f"-au 102 -ap {shlex.quote(pw['102'])}"),
           timeout=40)
    edge = rpc(b, f'IO.puts("JSON" <> Jason.encode!(QPBX.Core.Leader.run(QPBX.Telephony.DeviceFamilies, :edge, ["102", "{dom}"])))')
    check("a phone's registration reaches the new leader", edge == ip_of("cell-app"), edge)
    job = rpc(b, 'IO.puts("JSON" <> Jason.encode!(Oban.insert!(QPBX.Fax.Prune.new(%{})).id))')
    done = wait(lambda: rpc(b, f'IO.puts("JSON" <> Jason.encode!(QPBX.Repo.get(Oban.Job, {job}).state))') == "completed",
                30)
    check("jobs run on the new leader (the fax queue moved)", done is not None)

    on(a, "systemctl start qpbx", timeout=90)
    back = wait(lambda: (state(a) or {}).get("nodes") == [f"qpbx@{ip_of(b)}"], 90)
    check("the stopped server back: it rejoins, the leader stays", back is not None and leads(b) and not leads(a))
