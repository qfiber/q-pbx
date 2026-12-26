#!/usr/bin/env bash
# What a directory server (#9, docs/DIRECTORY.md) must do, run on it as root by test.sh, whose
# second playbook run made the app trust the server's web certificate: the installation joins
# itself as one cell, over its own nginx; openssl and curl play another cell and the strangers.
set -uo pipefail
export LANG=C.UTF-8
host=$1
url=https://$host
work=$(mktemp -d) && cd "$work" || exit 1
trap 'rm -rf "$work"' EXIT
grep -q " $host$" /etc/hosts || echo "127.0.0.1 $host" >> /etc/hosts
failed=0
check() { # what, got, wanted
  if [[ $2 == "$3" ]]; then echo "ok directory: $1"; else echo "FAIL directory: $1: got '$2', wanted '$3'"; failed=1; fi
}
rpc() { qpbx rpc "$1"; }
# The status of a POST to $1; the rest goes to curl.
post() { curl -s -o answer -w '%{http_code}' --cacert /etc/qpbx/outbound-ca.pem -X POST "$url$1" "${@:2}"; }
beat() { post /directory/heartbeat "$@"; }
new_key() { openssl ecparam -name prime256v1 -genkey -noout -out "$1"; }

# Healthy without telephony (free disk space is the machine's under the container).
token=$(sed -n 's/^QPBX_HEALTH_TOKEN=//p' /etc/qpbx/qpbx.env)
curl -s -H "Authorization: Bearer $token" http://127.0.0.1:4000/health/details > health.json
judged=$(python3 -c '
import json
c = json.load(open("health.json"))["components"]
print(c["freeswitch"]["status"], c["kamailio"]["status"], c["postgres"]["status"], c["nginx"]["status"],
      [n for n in c if c[n]["status"] in ("warning", "error") and n != "disk"])')
check "healthy without FreeSWITCH and Kamailio" "$judged" "not_configured not_configured ok ok []"
check "no error in the app's log since it started" \
  "$(journalctl --no-pager "_SYSTEMD_INVOCATION_ID=$(systemctl show -P InvocationID qpbx)" | grep -c '\[error\]')" 0

# The authority: the certificate only, the same however often and by however many it is asked for.
ca=/etc/nginx/qpbx-directory-ca.pem
qpbx eval 'QPBX.Release.directory_authority()' > one &
qpbx eval 'QPBX.Release.directory_authority()' > two
wait
check "one authority, as nginx has it" "$(for f in one two "$ca"; do openssl x509 -noout -fingerprint -sha256 -in "$f"; done | sort -u | wc -l)" 1
check "its key is not printed" "$(cat one two "$ca" | grep -c KEY)" 0

# A cell, the app's own way.
rpc 'QPBX.Release.directory_invite("cell-1", "https://cell-1.example.com")' > token
check "a cell joins" "$(rpc "QPBX.Release.directory_join(\"$url\")" < token | grep -o 'joined .*')" "joined $url"
rpc 'QPBX.Directory.Membership.beat()' > /dev/null
check "its heartbeat is taken" "$(rpc 'QPBX.Release.directory_status()' | sed -n 's/^last error\t//p')" none
rpc 'QPBX.Release.directory_remove("cell-1")' > /dev/null
rpc 'QPBX.Directory.Membership.beat()' > /dev/null
check "and refused once it is removed" \
  "$(rpc 'QPBX.Release.directory_status()' | grep -c '^last error.*refused by the directory')" 1

# Another cell, from outside.
token=$(rpc 'QPBX.Release.directory_invite("cell-2", "https://cell-2.example.com")')
new_key cell.key
openssl req -new -key cell.key -subj /CN=cell-2 -outform DER -out cell.csr
printf '{"token": "%s", "request": "%s"}' "$token" "$(base64 -w0 cell.csr)" > join.json
check "joining with a token" "$(post /directory/join -H 'Content-Type: application/json' -d @join.json)" 200
python3 -c 'import base64, json, sys; sys.stdout.buffer.write(base64.b64decode(json.load(open("answer"))["certificate"]))' \
  | openssl x509 -inform DER -out cell.pem
check "the token works once" "$(post /directory/join -H 'Content-Type: application/json' -d @join.json)" 401
forged="X-Cell-Certificate: $(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(open("cell.pem").read(), safe=""))')"
cell=(--cert cell.pem --key cell.key)
new_key own.key
openssl req -x509 -new -key own.key -subj /CN=cell-2 -days 1 -out own.pem
own=(--cert own.pem --key own.key)

check "heartbeat with the certificate" "$(beat "${cell[@]}")" 200
check "with it and a header of the caller's" "$(beat "${cell[@]}" -H 'X-Cell-Certificate: x')" 200
check "without a certificate" "$(beat)" 401
check "the certificate in a header only" "$(beat -H "$forged")" 401
check "with a self-made certificate" "$(beat "${own[@]}")" 400
check "self-made, the real one in a header" "$(beat "${own[@]}" -H "$forged")" 400
check "a header only, by another path" "$(post //directory/heartbeat/ -H "$forged")" 401
# The index: a third cell wants the second one's number.
token=$(rpc 'QPBX.Release.directory_invite("cell-3", "https://cell-3.example.com")')
new_key third.key
openssl req -new -key third.key -subj /CN=cell-3 -outform DER -out third.csr
printf '{"token": "%s", "request": "%s"}' "$token" "$(base64 -w0 third.csr)" > join.json
post /directory/join -H 'Content-Type: application/json' -d @join.json > /dev/null
python3 -c 'import base64, json, sys; sys.stdout.buffer.write(base64.b64decode(json.load(open("answer"))["certificate"]))' \
  | openssl x509 -inform DER -out third.pem
third=(--cert third.pem --key third.key)
names() { # reserve|release, ticket, curl's arguments: the status and how many names are taken
  printf '%s %s' "$(post "/directory/index/$1" -H 'Content-Type: application/json' "${@:3}" \
    -d '{"entries": [{"kind": "number", "value": "+12025550123", "organization": null}], "ticket": '"$2"'}')" \
    "$(python3 -c 'import json; print(len(json.load(open("answer")).get("taken", [])))')"
}
check "a cell reserves a number" "$(names reserve 1 "${cell[@]}")" "200 0"
check "another cell is told it is taken" "$(names reserve 1 "${third[@]}")" "200 1"
names release 9 "${third[@]}" > /dev/null
check "and cannot release it" "$(names reserve 2 "${third[@]}")" "200 1"
check "nobody asks the index without a certificate" "$(names reserve 3 -H "$forged")" "401 0"

rpc 'QPBX.Release.directory_remove("cell-2")' > /dev/null
check "after the cell's removal" "$(beat "${cell[@]}")" 401
check "its number stays taken" "$(names reserve 4 "${third[@]}")" "200 1"
rpc 'QPBX.Release.directory_release("cell-2")' > /dev/null
check "until it is freed" "$(names reserve 5 "${third[@]}")" "200 0"

for path in /directory/join /directory/join/; do
  codes=$(for _ in $(seq 25); do post "$path"; echo; done | sort | uniq -c | tr -s ' \n' ' ')
  check "joining is limited ($path)" "$(grep -c ' 429' <<< "$codes")" 1
done
exit $failed
