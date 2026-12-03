#!/usr/bin/env bash
# Q-PBX installer: run as root on a fresh Debian 13 server.
#
#   curl -fsSLO https://github.com/qfiber/q-pbx/releases/latest/download/install.sh
#   sudo bash install.sh
#
# It checks the machine, asks for what it needs (or reads it from --answers FILE), checks the
# answers, downloads the signed release, installs everything with the release's own Ansible
# playbook run against this server, creates the first administrator and prints the setup link.
# Run it again after an interruption: the answers are kept in /etc/qpbx-install/answers.env
# (root only) and every step is safe to repeat.
#
# Options:
#   --answers FILE   read answers from FILE (KEY=value lines; see "Answers" below), ask for none
#                    that are given there
#   --yes            ask nothing: every answer must come from --answers or the saved answers
#   --version TAG    install that release (default: the latest)
#   --bundle FILE    install from a downloaded bundle instead of GitHub (with FILE.sig next to it)
#   --key FILE       trust this public key (armored) instead of the release key (tests, forks)
#   --source URL     releases from URL instead of GitHub (tests): URL/latest holds the newest
#                    tag, URL/<tag>/ the bundle and its .sig; qpbx upgrade uses it too
#
# Answers: QPBX_DOMAIN, QPBX_ADMIN_EMAIL, QPBX_ADMIN_NAME, QPBX_MANAGEMENT_IPS (comma separated),
# QPBX_CERT_MODE (per_host, wildcard, selfsigned), QPBX_ACME_EMAIL, QPBX_ACME_DNS_PROVIDER and
# QPBX_ACME_DNS_ENV (wildcard: e.g. dns_cf and "CF_Token=... CF_Zone_ID=..."), QPBX_SMTP_HOST,
# QPBX_SMTP_PORT, QPBX_SMTP_USERNAME, QPBX_SMTP_PASSWORD, QPBX_MAIL_FROM, QPBX_BACKUP_HOST and
# QPBX_BACKUP_PASSWORD (optional), QPBX_AUTO_UPDATES (off, notify, security, all) and
# QPBX_UPDATE_HOUR (0-23, server time; both changed later in the portal).
set -euo pipefail

REPO=qfiber/q-pbx
STATE=/etc/qpbx-install
ANSWERS=$STATE/answers.env
VERSION=latest
BUNDLE=""
KEY_FILE=""
SOURCE=""
YES=0
GIVEN=""

# The release signing key (armored), filled in when a release is built.
# BEGIN RELEASE KEY
RELEASE_KEY=""
# END RELEASE KEY

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
warn() { printf '\033[33m! %s\033[0m\n' "$*" >&2; }
die() { printf '\033[31mX %s\033[0m\n' "$*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case $1 in
    --answers) GIVEN=$2; shift 2 ;;
    --yes) YES=1; shift ;;
    --version) VERSION=$2; shift 2 ;;
    --bundle) BUNDLE=$2; shift 2 ;;
    --key) KEY_FILE=$2; shift 2 ;;
    --source) SOURCE=${2%/}; shift 2 ;;
    -h | --help) sed -n '2,27p' "$0"; exit 0 ;;
    *) die "unknown option $1 (see --help)" ;;
  esac
done

[[ $(id -u) == 0 ]] || die "run as root (sudo bash install.sh)"
mkdir -p "$STATE" && chmod 700 "$STATE"

## Answers: saved ones, then the file given, then questions.

declare -A A
load() {
  [[ -f $1 ]] || return 0
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ ^(QPBX_[A-Z_]+)=(.*)$ ]] || continue
    local v=${BASH_REMATCH[2]}
    v=${v#\"}; v=${v%\"}
    A[${BASH_REMATCH[1]}]=$v
  done < "$1"
}
load "$ANSWERS"
[[ -n $GIVEN ]] && { [[ -f $GIVEN ]] || die "no file $GIVEN"; load "$GIVEN"; }

save() {
  umask 077
  : > "$ANSWERS.new"
  for k in "${!A[@]}"; do printf '%s="%s"\n' "$k" "${A[$k]//\"/}" >> "$ANSWERS.new"; done
  mv "$ANSWERS.new" "$ANSWERS"
}

# ask KEY "question" default [secret]
ask() {
  local key=$1 q=$2 def=${3:-} secret=${4:-} v
  [[ -n ${A[$key]+x} ]] && return 0
  [[ $YES == 1 ]] && { [[ -n $def ]] && { A[$key]=$def; return 0; }; die "$key is missing (--yes)"; }
  [[ -r /dev/tty ]] || die "no terminal to ask $key: use --answers FILE"
  if [[ -n $secret ]]; then
    read -r -s -p "$q: " v < /dev/tty; echo > /dev/tty
  else
    read -r -p "$q${def:+ [$def]}: " v < /dev/tty
  fi
  A[$key]=${v:-$def}
}

## 1. The machine

say "Checking this server"
# In a subshell: os-release sets VERSION, which would replace the release to install.
os=$(. /etc/os-release && echo "${ID:-}-${VERSION_ID:-} ${PRETTY_NAME:-unknown}")
[[ ${os%% *} == debian-13 ]] || die "Q-PBX needs Debian 13 (this is ${os#* })"
[[ $(dpkg --print-architecture) == amd64 ]] || die "Q-PBX needs an amd64 machine"
cpus=$(nproc)
mem=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
disk=$(df -Pm / | awk 'NR==2 {print $4}')
echo "  $cpus CPUs, $mem MB of memory, $((disk / 1024)) GB free on /"
[[ $mem -ge 900 ]] || die "at least 1 GB of memory is needed"
[[ $disk -ge 15000 ]] || die "at least 15 GB of free disk are needed"
[[ $mem -ge 1800 && $cpus -ge 2 ]] || warn "2 CPUs and 2 GB of memory or more are recommended for real use"
if ! systemctl is-active -q qpbx 2>/dev/null; then
  for port in 80 443 5060 5061; do
    ss -Hltnu "( sport = :$port )" | grep -q . && die "port $port is already in use: Q-PBX needs a server of its own"
  done
fi

## 2. Questions

say "A few questions (Enter keeps the suggestion in brackets)"
ask QPBX_DOMAIN "The domain for this PBX (the portal will be portal.<domain>, phones use sip.<domain>)"
[[ ${A[QPBX_DOMAIN]} =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] \
  || die "${A[QPBX_DOMAIN]} is not a domain name (lower case, no scheme)"
ask QPBX_ADMIN_EMAIL "Your email (the first administrator)"
[[ ${A[QPBX_ADMIN_EMAIL]} =~ ^[^@[:space:]\"\\]+@[^@[:space:]\"\\]+\.[a-zA-Z]+$ ]] || die "${A[QPBX_ADMIN_EMAIL]} is not an email address"
ask QPBX_ADMIN_NAME "Your name" "Administrator"
A[QPBX_ADMIN_NAME]=${A[QPBX_ADMIN_NAME]//[\"\\]/}

# The address of this SSH session: the firewall keeps it open for SSH and the admin ports.
me=$(who -m 2>/dev/null | sed -n 's/.*(\([0-9.]*\)).*/\1/p')
ask QPBX_MANAGEMENT_IPS "Addresses allowed to reach SSH (comma separated; yours is first)" "${me:+$me/32}"
[[ -n ${A[QPBX_MANAGEMENT_IPS]} ]] || die "at least one management address is needed, or the firewall would lock you out"

ask QPBX_CERT_MODE "Certificates: per_host (Let's Encrypt over HTTP), wildcard (over DNS, every tenant domain), selfsigned (tests)" "per_host"
case ${A[QPBX_CERT_MODE]} in
  per_host | selfsigned) ;;
  wildcard)
    ask QPBX_ACME_DNS_PROVIDER "Your DNS provider's acme.sh plugin (dns_cf for Cloudflare)" "dns_cf"
    ask QPBX_ACME_DNS_ENV "Its settings, as KEY=value separated by spaces (Cloudflare: CF_Token=... CF_Zone_ID=...)" "" secret ;;
  *) die "certificates: per_host, wildcard or selfsigned" ;;
esac
[[ ${A[QPBX_CERT_MODE]} == selfsigned ]] || ask QPBX_ACME_EMAIL "Email for Let's Encrypt" "${A[QPBX_ADMIN_EMAIL]}"

ask QPBX_SMTP_HOST "Mail server for outgoing email (setup links, alerts, voicemail)"
ask QPBX_SMTP_PORT "Its port" "587"
ask QPBX_SMTP_USERNAME "Its login (empty: none)" ""
[[ -n ${A[QPBX_SMTP_USERNAME]} ]] && ask QPBX_SMTP_PASSWORD "Its password" "" secret
ask QPBX_MAIL_FROM "Sender address" "noreply@${A[QPBX_DOMAIN]}"

ask QPBX_BACKUP_HOST "SFTP server for nightly encrypted backups (empty: no backups)" ""
if [[ -n ${A[QPBX_BACKUP_HOST]} && -z ${A[QPBX_BACKUP_PASSWORD]:-} ]]; then
  A[QPBX_BACKUP_PASSWORD]=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
  echo "  Backup password (keep a copy OFF this server; a restore needs it): ${A[QPBX_BACKUP_PASSWORD]}"
fi
ask QPBX_AUTO_UPDATES "Automatic updates: off, notify (an alert when a release is out), security (install security releases), all" "notify"
[[ ${A[QPBX_AUTO_UPDATES]} =~ ^(off|notify|security|all)$ ]] || die "automatic updates: off, notify, security or all"
ask QPBX_UPDATE_HOUR "Hour for automatic updates (0-23, server time)" "3"
[[ ${A[QPBX_UPDATE_HOUR]} =~ ^([0-9]|1[0-9]|2[0-3])$ ]] || die "the hour is 0 to 23"
save
echo "  Answers saved in $ANSWERS (root only)."

## 3. Checking the answers

say "Checking the answers"
apt-get -qq update
DEBIAN_FRONTEND=noninteractive apt-get -qq install -y --no-install-recommends \
  ansible-core python3-netaddr gpgv gpg curl ca-certificates dnsutils openssl >/dev/null

mine=$(ip -o addr show scope global | awk '{sub("/.*","",$4); print $4}')
domain=${A[QPBX_DOMAIN]}
for name in "portal.$domain" "sip.$domain" "check-$RANDOM.$domain"; do
  ips=$(dig +short A "$name" | grep -E '^[0-9.]+$' || true)
  if [[ -z $ips ]]; then
    [[ ${A[QPBX_CERT_MODE]} == selfsigned ]] && { warn "$name does not resolve (fine for a test install)"; continue; }
    die "$name does not resolve: point $domain and *.$domain at this server first"
  fi
  if ! grep -qxF -f <(echo "$ips") <(echo "$mine"); then
    warn "$name points at $(echo $ips) and this server has $(echo $mine): fine behind NAT, wrong otherwise"
  fi
done
if [[ ${A[QPBX_CERT_MODE]} == wildcard && ${A[QPBX_ACME_DNS_PROVIDER]} == dns_cf ]]; then
  token=$(sed -n 's/.*CF_Token=\([^ ]*\).*/\1/p' <<< "${A[QPBX_ACME_DNS_ENV]}")
  curl -fsS -H "Authorization: Bearer $token" https://api.cloudflare.com/client/v4/user/tokens/verify \
    | grep -q '"success":true' || die "Cloudflare refused the token in QPBX_ACME_DNS_ENV"
  echo "  Cloudflare accepts the token"
fi
if timeout 8 bash -c "exec 3<>/dev/tcp/${A[QPBX_SMTP_HOST]}/${A[QPBX_SMTP_PORT]}; head -c 3 <&3" 2>/dev/null | grep -q 220; then
  echo "  The mail server answers"
else
  warn "the mail server ${A[QPBX_SMTP_HOST]}:${A[QPBX_SMTP_PORT]} does not answer (it can be changed later in the portal)"
fi

## 4. The release

say "Getting Q-PBX"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if [[ -n $BUNDLE ]]; then
  cp "$BUNDLE" "$work/qpbx-bundle.tar.gz"
  cp "$BUNDLE.sig" "$work/qpbx-bundle.tar.gz.sig" || die "no signature $BUNDLE.sig"
else
  [[ -n $SOURCE ]] || SOURCE=$(cat "$STATE/source" 2>/dev/null || true)
  if [[ -n $SOURCE ]]; then
    echo "$SOURCE" > "$STATE/source"
    [[ $VERSION != latest ]] || VERSION=$(curl -fsS "$SOURCE/latest") || die "could not reach $SOURCE"
    base="$SOURCE/$VERSION"
  elif [[ $VERSION == latest ]]; then
    base="https://github.com/$REPO/releases/latest/download"
  else
    base="https://github.com/$REPO/releases/download/$VERSION"
  fi
  curl -fsSL -o "$work/qpbx-bundle.tar.gz" "$base/qpbx-bundle.tar.gz" || die "could not download the release"
  curl -fsSL -o "$work/qpbx-bundle.tar.gz.sig" "$base/qpbx-bundle.tar.gz.sig" || die "the release has no signature"
fi
if [[ -n $KEY_FILE ]]; then
  key=$(cat "$KEY_FILE")
else
  key=$RELEASE_KEY
fi
[[ -n $key ]] || die "no release key in this installer: use one from a release, or --key FILE"
gpg --batch --dearmor < <(echo "$key") > "$work/key.gpg" 2>/dev/null || die "the release key cannot be read"
gpgv --keyring "$work/key.gpg" "$work/qpbx-bundle.tar.gz.sig" "$work/qpbx-bundle.tar.gz" 2>/dev/null \
  || die "the release's signature does not match: not installing"
echo "  Signature checked"
# qpbx upgrade checks every later release against this key.
cp "$work/key.gpg" "$STATE/release-key.gpg"
tar xzf "$work/qpbx-bundle.tar.gz" -C "$work"
release=$(ls -d "$work"/qpbx-*/ | head -1)
version=$(cat "$release/VERSION")
dir=/opt/qpbx-install/$version
rm -rf "$dir" && mkdir -p /opt/qpbx-install && mv "$release" "$dir"
echo "  Q-PBX $version"

## 5. Install

say "Installing (10 to 20 minutes)"
# The addresses this server has SSH sessions from: the firewall check needs one of them inside
# the management addresses (no session cut); none (a console) is fine.
peers=$( { who -m 2>/dev/null | sed -n 's/.*(\([0-9.]*\)).*/\1/p'; ss -Htn state established '( sport = :22 )' | awk '{sub(":[0-9]+$","",$4); print $4}'; } | sort -u | tr '\n' ' ')
QPBX_SSH_PEERS=$peers python3 - "$STATE/vars.json" "$ANSWERS" <<'PY'
import ipaddress, json, os, sys, re
a = {}
for line in open(sys.argv[2]):
    m = re.match(r'^(QPBX_[A-Z_]+)="(.*)"$', line.strip())
    if m: a[m.group(1)] = m.group(2)
v = {
  "qpbx_domain": a["QPBX_DOMAIN"],
  "qpbx_management_ips": [x.strip() if "/" in x else x.strip() + "/32" for x in a["QPBX_MANAGEMENT_IPS"].split(",") if x.strip()],
  "qpbx_cert_mode": a["QPBX_CERT_MODE"],
  "qpbx_acme_email": a.get("QPBX_ACME_EMAIL", ""),
  "qpbx_smtp_host": a["QPBX_SMTP_HOST"], "qpbx_smtp_port": int(a["QPBX_SMTP_PORT"]),
  "qpbx_smtp_username": a.get("QPBX_SMTP_USERNAME", ""), "qpbx_smtp_password": a.get("QPBX_SMTP_PASSWORD", ""),
  "qpbx_mail_from": a["QPBX_MAIL_FROM"],
}
if a["QPBX_CERT_MODE"] == "wildcard":
    v["qpbx_acme_dns_provider"] = a["QPBX_ACME_DNS_PROVIDER"]
    v["qpbx_acme_dns_env"] = dict(p.split("=", 1) for p in a.get("QPBX_ACME_DNS_ENV", "").split() if "=" in p)
nets = [ipaddress.ip_network(n, strict=False) for n in v["qpbx_management_ips"]]
inside = [p for p in os.environ.get("QPBX_SSH_PEERS", "").split() if any(ipaddress.ip_address(p) in n for n in nets)]
first = nets[0]
v["qpbx_controller_ip"] = inside[0] if inside else str(next(first.hosts(), first.network_address))
open(sys.argv[1], "w").write(json.dumps(v))
PY
chmod 600 "$STATE/vars.json"
cat > "$STATE/inventory.yml" <<INV
all:
  children:
    qpbx:
      hosts:
        $(hostname -s):
          ansible_connection: local
          ansible_python_interpreter: /usr/bin/python3
INV
# run_playbook [extra -e arguments]
run_playbook() {
  local rc
  set +e
  (cd "$dir/ansible" && ANSIBLE_CONFIG=$dir/ansible/ansible.cfg ANSIBLE_COLLECTIONS_PATH=$dir/collections \
    ANSIBLE_DEPRECATION_WARNINGS=False ansible-playbook -i "$STATE/inventory.yml" site.yml -e "@$STATE/vars.json" "$@") \
    2>&1 | tee "$STATE/install.log" | grep --line-buffered -E '^(PLAY RECAP)|fatal:|FAILED!' | sed 's/^/  /'
  rc=${PIPESTATUS[0]}
  set -e
  [[ $rc == 0 ]] || die "the installation stopped (the log: $STATE/install.log); run this again after fixing the cause"
}

# Backups need this server's key authorized on the backup server first: switched on only once
# it is (the next run of the installer, or right away when it already is).
backup_ready() {
  local host=${A[QPBX_BACKUP_HOST]}
  [[ -n $host && -f /etc/qpbx-backup/id_ed25519 ]] || return 1
  echo ls | timeout 15 sftp -q -b - -i /etc/qpbx-backup/id_ed25519 -o BatchMode=yes \
    -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$STATE/backup_known_hosts" "qpbx-backup@$host" >/dev/null 2>&1
}
# Backups on in the saved variables (qpbx upgrade runs the playbook with them too).
backups_into_vars() {
  python3 - "$STATE/vars.json" "${A[QPBX_BACKUP_HOST]}" "${A[QPBX_BACKUP_PASSWORD]}" <<'PY'
import json, sys
path, host, password = sys.argv[1:]
v = json.load(open(path))
v.update(qpbx_backup_enabled=True, qpbx_backup_host=host, qpbx_backup_password=password)
json.dump(v, open(path, "w"))
PY
}

first_install=1
[[ -f $STATE/version ]] && first_install=0
backup_ready && backups_into_vars
run_playbook
echo "$version" > "$STATE/version"
backups_on=0
if [[ -n ${A[QPBX_BACKUP_HOST]} ]]; then
  if [[ ! -f /etc/qpbx-backup/id_ed25519 ]]; then
    install -d -o root -g postgres -m 0750 /etc/qpbx-backup
    ssh-keygen -q -t ed25519 -N "" -C "qpbx-backup@$domain" -f /etc/qpbx-backup/id_ed25519
    chown postgres:postgres /etc/qpbx-backup/id_ed25519 && chmod 600 /etc/qpbx-backup/id_ed25519
  fi
  if backup_ready; then
    grep -q 'qpbx-backup-db' <(systemctl list-timers --all 2>/dev/null) || { say "Switching backups on"; backups_into_vars; run_playbook; }
    backups_on=1
  fi
fi

## 6. The first administrator

say "The first administrator"
email=${A[QPBX_ADMIN_EMAIL]}
link=$(qpbx eval "QPBX.Release.setup_link(\"$email\")" 2>/dev/null | tail -1) \
  || link=$(qpbx eval "QPBX.Release.create_platform_admin(\"$email\", \"${A[QPBX_ADMIN_NAME]}\")" | tail -1)

# Automatic updates: the answer on the first install; later the portal's setting wins.
[[ $first_install == 1 ]] && qpbx eval "QPBX.Release.set_auto_update(\"${A[QPBX_AUTO_UPDATES]}\", ${A[QPBX_UPDATE_HOUR]})" >/dev/null

say "Q-PBX $version is installed"
cat <<DONE
  Portal:      https://portal.$domain/platform
  Set up your account (password and two-factor authentication), within 24 hours:
    $link
  Phones:      sip.$domain (UDP and TCP 5060, TLS 5061)
  Answers:     $ANSWERS (keep it private; run this installer again with the same answers to repair)
  Updates:     qpbx upgrade (qpbx status shows the version and the newest release)
DONE
if [[ $backups_on == 1 ]]; then
  echo "  Backups:     nightly to ${A[QPBX_BACKUP_HOST]}; keep the backup password off this server"
elif [[ -n ${A[QPBX_BACKUP_HOST]} ]]; then
  echo "  Backups:     NOT on yet. On ${A[QPBX_BACKUP_HOST]}, let the SFTP account qpbx-backup log in with:"
  echo "               $(cat /etc/qpbx-backup/id_ed25519.pub)"
  echo "               then run this installer again: it switches them on."
fi
