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
check "with a self-made certificate" "$(beat "${own[@]}")" 401
check "self-made, the real one in a header" "$(beat "${own[@]}" -H "$forged")" 401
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

# What the platform decides once: the app once more as a real cell, on a copy of the database, asks the
# directory through its nginx.
hba=$(runuser -u postgres -- psql -tAc 'show hba_file')
cp -a "$hba" "$work/hba"
echo 'host far qpbx samehost scram-sha-256' >> "$hba"
runuser -u postgres -- createdb -O qpbx_owner far
runuser -u postgres -- pg_dump qpbx | runuser -u postgres -- psql -q far > /dev/null
systemctl reload postgresql
given=/var/lib/qpbx/directory/authority.pem
site=/etc/nginx/qpbx-directory.d/client-certificates.conf
sum=$(sha256sum "$ca" "$site")
taken() { # until root's job has taken what the app left, and ended
  for _ in $(seq 50); do
    [[ -e $given || -L $given || $(systemctl is-active qpbx-directory-authority.service) == activating ]] || break
    sleep 0.2
  done
}
far() { # Elixir, run in the cell
  (
    set -a
    # shellcheck source=/dev/null
    . /etc/qpbx/qpbx.env
    set +a
    export DATABASE_URL=${DATABASE_URL%/qpbx}/far QPBX_DIRECTORY=false HOME=/var/lib/qpbx RELEASE_TMP=/tmp
    cd /var/lib/qpbx && runuser -u qpbx -- /opt/qpbx/bin/qpbx eval "
      Application.load(:qpbx)
      {:ok, _} = Application.ensure_all_started([:cloak_ecto, :phoenix_pubsub, :plug_crypto, :req, :ecto_sql, :postgrex])
      {:ok, _} = Supervisor.start_link([QPBX.Core.Vault, {Phoenix.PubSub, name: QPBX.PubSub}, QPBX.Repo], strategy: :one_for_one)
      $1"
  )
}
plans='for p <- QPBX.Core.list_plans(), do: IO.puts("plan #{p.name} #{p.max_users} #{p.from_directory}")'
settings() { post /directory/settings -H 'Content-Type: application/json' -d '{"part": 0}' "$@"; }
rpc 'QPBX.Release.directory_invite("far", "https://far.example.com")' > token
check "a cell of its own joins" "$(far "QPBX.Release.directory_join(\"$url\")" < token | grep -o 'joined .*')" "joined $url"
rpc 'QPBX.Core.create_plan(%{name: "Office", max_users: 10}, {:system, "ci"})' > /dev/null
platform='s = %QPBX.Core.Scope{kind: :platform}; a = {:system, "ci"}'
far "$platform; {:ok, _} = QPBX.Core.create_destination_class(s, %{key: \"costly\", name: \"Costly\", position: 900, risky: true, abroad: true}, a)" > /dev/null
check "a copy that makes calls abroad cheaper is refused, all of it" \
  "$(far "QPBX.Directory.Membership.beat(); QPBX.Release.directory_status(); $plans" | grep -oE 'abroad are costly here|^plan .*' | sort -u)" "abroad are costly here"
far "$platform; [c] = for %{key: \"international\"} = c <- QPBX.Core.list_destination_classes(), do: c
  {:ok, _} = QPBX.Core.update_destination_class(s, c, %{abroad: true}, a)" > /dev/null
check "a plan made on the directory is there after a heartbeat" \
  "$(far "QPBX.Directory.Membership.beat(); $plans" | grep ^plan)" "plan Office 10 true"
rpc '[p] = QPBX.Core.list_plans(); QPBX.Core.update_plan(p, %{max_users: 20}, {:system, "ci"})' > /dev/null
check "the directory says which cell refused, and why" "$(rpc 'QPBX.Release.directory_cells()' | grep -c 'settings refused: .*costly')" 1
check "and a change of it" "$(far "QPBX.Directory.Membership.beat(); $plans" | grep ^plan)" "plan Office 20 true"
check "which the cell itself cannot make" \
  "$(far 'QPBX.Directory.Membership.beat(); [p] = QPBX.Core.list_plans(); IO.inspect(QPBX.Core.update_plan(p, %{max_users: 1}, {:system, "ci"}))' | tail -1)" \
  "{:error, :directory}"
check "its status says so" "$(far 'QPBX.Release.directory_status()' | grep -cE '^settings (copied.20|error.none)')" 2
check "having left it changes them itself" \
  "$(far "QPBX.Release.directory_leave(); [p] = QPBX.Core.list_plans(); {:ok, p} = QPBX.Core.update_plan(p, %{max_users: 1}, {:system, \"ci\"}); IO.inspect(p.max_users)" | tail -1)" 1
taken
check "and its nginx trusts the directory no more" \
  "$([[ -e $ca || -e $site ]] || echo gone) $(nginx -t 2>&1 | grep -c successful) $(systemctl is-active nginx)" "gone 1 active"
far 'QPBX.Directory.Nginx.leave()' > /dev/null
taken
check "told again, it does nothing" "$(systemctl show -P Result qpbx-directory-authority.service)" success
rpc 'QPBX.Release.directory_remove("far")' > /dev/null
rpc 'QPBX.Release.directory_invite("far", "https://far.example.com", :same_cell)' | tail -1 > token
check "it joins again" "$(far "QPBX.Release.directory_join(\"$url\")" < token | grep -o 'joined .*')" "joined $url"
taken
check "and its nginx trusts the directory at once" "$(sha256sum "$ca" "$site")" "$sum"
check "a cell with its certificate gets them" "$(settings "${third[@]}")" 200
check "without one nobody does" "$(settings) $(settings -H "$forged") $(settings "${own[@]}")" "401 401 401"
runuser -u postgres -- dropdb far
cat "$work/hba" > "$hba"
systemctl reload postgresql

# The front door: this server is also a cell again, at its own address, with a company of its own. The
# client has an address of its own; the access log has a line for each time nginx got the request.
ip addr add 198.51.100.7/32 dev lo
rpc "QPBX.Release.directory_invite(\"home\", \"$url\")" > token
rpc "QPBX.Release.directory_join(\"$url\")" < token > /dev/null
mac=000b82aabbcc
rpc "a = {:system, \"ci\"}
{:ok, plan} = QPBX.Core.create_plan(%{name: \"ci\", max_extensions: 10}, a)
{:ok, t} = QPBX.Core.create_tenant(%{name: \"CI\", slug: \"ci\", timezone: \"UTC\", locale: \"en\", plan_id: plan.id}, a)
scope = %QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}
{:ok, ext} = QPBX.Core.create_extension(scope, %{number: \"101\", name: \"Desk\"}, a)
{:ok, _, _} = QPBX.Core.add_device(scope, ext, %{label: \"\", kind: \"desk_phone\", mac: \"$mac\"}, a)
{:ok, _, token} = QPBX.Core.create_api_key(scope, %{name: \"ci\", scopes: [\"read\", \"write\"]}, a)
IO.puts(token)" | grep -o 'qpbx_.*' > api-key
key="Authorization: Bearer $(cat api-key)"
ask() { # path, curl's arguments: the status
  curl -s --path-as-is -D headers -o answer -w '%{http_code}' --interface 198.51.100.7 --cacert /etc/qpbx/outbound-ca.pem "$url$1" "${@:2}"
}
seen() { grep -F "$1" /var/log/nginx/access.log | cut -d' ' -f1 | uniq -c | xargs; } # times and address, of the log's lines
through="2 198.51.100.7"
here="1 198.51.100.7"

check "a key's request is answered" "$(ask '/v1/me?n=key' -H "$key")" 200
check "by its cell, which has the client's address" "$(seen n=key)" "$through"
# (Once from each pass here, since the cell is a directory too.)
check "in no page of the directory's" "$(grep -i '^content-security-policy:' headers | tr -d '\r' | sort -fu)" "content-security-policy: sandbox"
check "an unknown key's" "$(ask '/v1/me?n=unknown' -H 'Authorization: Bearer qpbx_x')" 401
check "stays here" "$(seen n=unknown)" "$here"
check "as one without a key" "$(ask '/v1/openapi.json?n=none') $(seen n=none)" "200 $here"
ask '/v1/me?n=forged' -H "$key" -H 'X-Real-IP: 203.0.113.9' > /dev/null
check "a client cannot name its address" "$(seen n=forged)" "$through"
ask '/v1/me?n=cell' "${third[@]}" -H "$key" -H 'X-Real-IP: 203.0.113.9' > /dev/null
check "nor a cell the client's" "$(seen n=cell)" "$through"
front=(--cert /etc/nginx/qpbx-directory-front.pem -H "$key")
check "the directory's nginx can, and is not sent on again" \
  "$(ask '/v1/me?n=front' "${front[@]}" -H 'X-Real-IP: 203.0.113.9') $(seen n=front)" "200 1 203.0.113.9"
check "an IPv6 one too" "$(ask '/v1/me?n=v6' "${front[@]}" -H 'X-Real-IP: 2001:db8::7') $(seen n=v6)" "200 1 2001:db8::7"
n=0
for bad in 'X-Real-IP;' 'X-Real-IP: x' 'X-Real-IP: 127.0.0.1' 'X-Real-IP: ::1' 'X-Real-IP: ::ffff:127.0.0.1' 'X-Real-IP: 1.2.3.4, 5.6.7.8' 'X-Real-IP: 1.2.3.4:5' 'X-Other: x'; do
  n=$((n + 1))
  ask "/v1/me?n=bad$n" "${front[@]}" -H "$bad" > /dev/null
  check "but no such address ($bad)" "$(seen "n=bad$n")" "$here"
done
check "its key is nginx's only" "$(stat -c '%U %a' /etc/nginx/qpbx-directory-front.pem)" "www-data 400"

initialize='{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}}'
check "MCP through the directory" \
  "$(ask '/mcp?n=mcp' -H "$key" -H 'Content-Type: application/json' -d "$initialize") $(seen n=mcp)" "200 $through"
check "SCIM with an unknown token" "$(ask '/scim/v2/Users?n=scim' -H 'Authorization: Bearer x') $(seen n=scim)" "401 $here"
encoded=$(tr -d '\n' < api-key | base64 -w0 | tr -d =)
upgrade=(--http1.1 -m 3 -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==')
ask '/v1/socket/websocket?vsn=2.0.0&n=ws' "${upgrade[@]}" -H "Sec-WebSocket-Protocol: phoenix, base64url.bearer.phx.$encoded" > /dev/null
check "the event stream's WebSocket" "$(head -1 headers | tr -d '\r') $(seen n=ws)" "HTTP/1.1 101 Switching Protocols $through"
ask '/v1/socket/websocket?vsn=2.0.0&n=wx' "${upgrade[@]}" -H 'Sec-WebSocket-Protocol: phoenix, base64url.bearer.phx.eA' > /dev/null
check "and an unknown key's" "$(head -1 headers | cut -d' ' -f2) $(seen n=wx)" "403 $here"
head -c 2000000 /dev/zero > big
upload=(-H "$key" -H 'Content-Type: application/octet-stream' --data-binary @big)
check "2 MB to an upload path reach the cell" "$(ask '/v1/prompts?name=x&n=up' "${upload[@]}" | grep -c 413) $(seen n=up)" "0 $through"
check "and to an import" \
  "$(ask '/v1/tenants/x/freepbx-import?n=import' "${upload[@]}" | grep -c 413) $(seen n=import)" "0 $through"
check "not to another" "$(ask '/v1/me' "${upload[@]}")" 413

check "a phone gets its settings" "$(ask "/prov/cfg$mac.xml?n=prov") $(seen n=prov)" "200 $through"
check "with its address in the app" "$(runuser -u postgres -- psql -tA qpbx -c "select ip from provisioning_logs where mac = '$mac'")" 198.51.100.7
check "an unknown phone" "$(ask '/prov/cfg000b82000000.xml?n=nophone') $(seen n=nophone)" "401 $here"
check "with a self-made certificate too" "$(ask "/prov/cfg$mac.xml" "${own[@]}")" 200
openssl req -x509 -newkey rsa:1024 -sha1 -nodes -keyout old.key -subj /CN=phone -not_before 20200101000000Z -not_after 20210101000000Z -out old.pem 2>/dev/null
old=(--ciphers DEFAULT@SECLEVEL=0 --cert old.pem --key old.key)
check "or an expired weak one" "$(ask "/prov/cfg$mac.xml?n=old" "${old[@]}") $(seen n=old)" "200 $through"
check "which gets nothing else" "$(ask '/v1/me' "${old[@]}" -H "$key") $(ask "/prov/cfg$mac.xml" "${old[@]}" -d x) $(beat "${old[@]}")" "400 400 400"
for path in /internal/directory/cell //internal/directory/cell /v1/../internal/directory/cell /%69nternal/directory/cell; do
  check "nobody else asks which cell ($path)" "$(ask "$path" -H "$key" -H 'X-Original-URI: /v1/me') $(grep -ci '^x-qpbx-cell' headers)" "404 0"
done

# What a cell must not get from a visitor, nor give one. Asked by the directory (itself again), nginx adds
# the headers a cell broken into could.
cat > /etc/nginx/sites-enabled/ci <<'EOF'
log_format ci '$arg_n|$http_cookie|$http_referer|$http_x_cell_certificate';
map $qpbx_front $ci_cell { 1 x; default ""; }
EOF
cat > /etc/nginx/qpbx.d/ci.conf <<'EOF'
access_log /var/log/nginx/access.log qpbx;
access_log /var/log/nginx/ci.log ci;
add_header Set-Cookie $ci_cell always;
add_header Strict-Transport-Security $ci_cell always;
add_header Clear-Site-Data $ci_cell always;
add_header Alt-Svc $ci_cell always;
add_header NEL $ci_cell always;
add_header Report-To $ci_cell always;
add_header Reporting-Endpoints $ci_cell always;
EOF
systemctl reload nginx
sleep 2
bad='^(set-cookie|strict-transport-security|clear-site-data|alt-svc|nel|report-to|reporting-endpoints): x'
hsts() { grep -i '^strict-transport-security:' headers | tr -d '\r'; }
header_names() { tail -n +2 headers | cut -d: -f1 | tr '[:upper:]' '[:lower:]' | sort -u | xargs; }
visitor=("${third[@]}" -b 'session=secret' -e "$url/setup/token")
check "a known phone's contacts without its password" "$(ask "/prov/pb/$mac/phonebook.xml?n=visitor" "${visitor[@]}")" 401
check "its cell gets no cookie, page or certificate of the visitor's" "$(grep ^visitor /var/log/nginx/ci.log | xargs)" \
  "visitor|-|-|- visitor|session=secret|$url/setup/token|-"
known=$(header_names)
known_hsts=$(hsts)
check "and gives none of the headers that act on the whole site" "$(grep -ciE "$bad" headers)" 0
ask '/v1/me' "${front[@]}" -H 'X-Real-IP: 203.0.113.9' > /dev/null
check "which it did send" "$(grep -ciE "$bad" headers)" 7
check "an unknown phone's" "$(ask '/prov/pb/000b82000000/phonebook.xml')" 401
check "has the same headers" "$(header_names)" "$known"
check "sandboxed too" "$(grep -ci '^content-security-policy: sandbox' headers)" 1
check "but not the API explorer" "$(ask /v1/docs) $(grep -ci '^content-security-policy: sandbox' headers)" "200 0"
curl -s -o /dev/null -c jar --cacert /etc/qpbx/outbound-ca.pem "$url/locale/ar"
check "the portal here gets its cookie" "$(ask /login -b jar) $(grep -c 'dir="rtl"' answer)" "200 1"
check "and sends the same one HSTS header" "$(hsts)" "$known_hsts"
rm /etc/nginx/sites-enabled/ci /etc/nginx/qpbx.d/ci.conf
systemctl reload nginx

# Signing in: the email alone, then the page that leads to a cell's own address.
curl -s -c jar --cacert /etc/qpbx/outbound-ca.pem "$url/login" > page
check "the sign-in page asks for the email only" "$(grep -c 'login\[email\]' page) $(grep -c 'login\[password\]' page)" "1 0"
python3 - > form <<'EOF'
import base64, hashlib, html, json, re, urllib.parse
page = html.unescape(open("page").read())
c = json.loads(re.search(r'data-pow-challenge="(\{.*?\})"', page)[1])
c["number"] = next(n for n in range(c.pop("maxnumber") + 1)
                   if hashlib.sha256(f"{c['salt']}{n}".encode()).hexdigest() == c["challenge"])
print(urllib.parse.urlencode({"_csrf_token": re.search(r'name="_csrf_token"[^>]*value="([^"]+)"', page)[1],
                              "pow": base64.b64encode(json.dumps(c).encode()).decode(),
                              "login[email]": "nobody@ci.test"}), end="")
EOF
check "the session cookie is one no other host can set" "$(grep -cP "^#HttpOnly_$host\tFALSE\t/\tTRUE\t\d+\t__Host-_qpbx_key\t" jar)" 1
check "the next one leads to a cell" \
  "$(ask /login -b jar -d @form) $(grep -cE "href=\"https://($host|(cell-3|far).example.com)/login#email=nobody%40ci.test\"" answer)" "200 1"
check "with the email in no log" "$(grep -c nobody /var/log/nginx/access.log) $(journalctl --no-pager -u qpbx | grep -c nobody@ci)" "0 0"

# As on a cell, whose nginx learns the authority from the app after the join; root checks what it is given.
leave() { # a file, as the app's user would leave it; until root's job has ended
  runuser -u qpbx -- cp -P "$1" "$given"
  taken
}
cp "$ca" directory.pem
openssl req -x509 -new -key own.key -subj '/CN=Another directory' -days 9 -out another.pem
cat "$ca" another.pem > two.pem
{ cat "$ca"; echo 'load_module x;'; } > more.pem
ln -s /etc/nginx/qpbx-directory-front.pem link.pem
chmod -R a+rX .
for bad in big two.pem more.pem link.pem third.pem old.pem; do
  leave "$bad"
  check "nginx keeps its authority ($bad)" "$(sha256sum "$ca" "$site")" "$sum"
done
echo 'no_such_directive;' > /etc/nginx/qpbx.d/broken.conf
leave another.pem
check "also when nginx refuses the new one" "$(sha256sum "$ca" "$site")" "$sum"
rm /etc/nginx/qpbx.d/broken.conf
leave another.pem
check "another directory's replaces it" "$(openssl x509 -noout -subject -in "$ca")" "subject=CN=Another directory"
rm "$ca" "$site"
systemctl reload nginx
rpc ':persistent_term.erase({QPBX.Directory.Nginx, :left}); QPBX.Directory.Reservations.joined_here()' > /dev/null
for _ in $(seq 50); do [[ -e $site ]] && break; sleep 0.2; done
sleep 2
check "the app gives nginx the directory's" "$(sha256sum "$ca" "$site")" "$sum"
check "which is used at once" "$(beat "${third[@]}")" 200

reloads() { journalctl --no-pager -u nginx | grep -c 'Reloaded nginx'; }
before=$(reloads)
leave directory.pem
check "the same again costs no reload" "$(reloads)" "$before"
mkdir -p /run/systemd/system/nginx.service.d
printf '[Service]\nExecReload=\nExecReload=/bin/false\n' > /run/systemd/system/nginx.service.d/ci.conf
systemctl daemon-reload
leave another.pem
sleep 2
check "written, but nginx did not reload" \
  "$(openssl x509 -noout -subject -in "$ca") $(beat "${third[@]}")" "subject=CN=Another directory 200"
rm /run/systemd/system/nginx.service.d/ci.conf
systemctl daemon-reload
leave another.pem
sleep 2
check "left again, it does" "$(beat "${third[@]}")" 401
leave directory.pem
sleep 2
check "and has the directory's again" "$(sha256sum "$ca" "$site") $(beat "${third[@]}")" "$sum 200"

for path in /directory/join /directory/join/ /reseller/login; do
  codes=$(for _ in $(seq 25); do post "$path"; echo; done | sort | uniq -c | tr -s ' \n' ' ')
  check "joining and signing in are limited ($path)" "$(grep -c ' 429' <<< "$codes")" 1
done
exit $failed
