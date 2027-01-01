#!/usr/bin/env bash
# Q-PBX installer: run as root on a fresh Debian 13 server.
#
#   curl -fsSL https://github.com/qfiber/q-pbx/releases/latest/download/install.sh | sudo bash
#
# (questions are read from the terminal, so it works through a pipe; with options:
# ... | sudo bash -s -- --answers FILE --yes)
#
# It checks the machine, asks for the domain and your email (or reads them from --answers FILE),
# checks the answers, downloads the signed release, installs everything with the release's own Ansible
# playbook run against this server, creates the first administrator and prints the setup link.
# Run it again after an interruption: the answers are kept in /etc/qpbx-install/answers.env
# (root only) and every step is safe to repeat. Keep a copy of that file off the server: with
# it, --restore rebuilds this server on a fresh machine from its backups.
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
#   --restore        rebuild a server from its backups on this fresh machine (the same answers,
#                    the backup password included); the latest state, or with
#   --time TIME      the state at TIME ("2026-12-01 18:00:00+00")
#   --join TOKEN     make this fresh machine a server of an existing installation: the whole
#                    command comes from `qpbx cluster invite` on its first server
#
# Answers: QPBX_DOMAIN (the base of companies' addresses), QPBX_PORTAL_HOST and QPBX_SIP_HOST
# (default portal.<domain> and sip.<domain>), QPBX_ADMIN_EMAIL, QPBX_ADMIN_NAME, QPBX_MANAGEMENT_IPS (comma separated),
# QPBX_CERT_MODE (per_host, wildcard, external, selfsigned), QPBX_CERT_FILE and QPBX_CERT_KEY_FILE (external:
# paths on this server to your own certificate, with its intermediate ones, and its key), QPBX_ACME_EMAIL, QPBX_ACME_DNS_PROVIDER and
# QPBX_ACME_DNS_ENV (wildcard: e.g. dns_cf and "CF_Token=... CF_Zone_ID=..."), QPBX_SMTP_HOST,
# QPBX_SMTP_PORT, QPBX_SMTP_USERNAME, QPBX_SMTP_PASSWORD, QPBX_MAIL_FROM, QPBX_BACKUP_TYPE (none,
# sftp, s3), QPBX_BACKUP_HOST (sftp), QPBX_BACKUP_S3_ENDPOINT (host[:port]), QPBX_BACKUP_S3_BUCKET,
# QPBX_BACKUP_S3_REGION, QPBX_BACKUP_S3_ACCESS_KEY, QPBX_BACKUP_S3_SECRET_KEY,
# QPBX_BACKUP_S3_PATH_STYLE (yes, no), QPBX_BACKUP_LOCK_DAYS (s3: days the provider's lock rules
# keep backups from deletion; 0 none), QPBX_BACKUP_S3_CA_FILE (a store with its own certificate
# authority; never asked), QPBX_BACKUP_PASSWORD (made up when empty), QPBX_AUTO_UPDATES (off,
# notify, security, all), QPBX_UPDATE_HOUR (0-23, server time), QPBX_COUNTRY (two letters, or a
# calling code) and QPBX_TIMEZONE (all four changed later in the portal). Only the domain and the
# email are asked (and the SSH addresses when this session's is unknown); the rest have defaults
# and the portal's welcome page asks for the mail server, the country and backups. QPBX_SERVICE_IP (never asked: an extra address of this server that SIP and audio
# use instead of its main one, e.g. a provider's reserved IP the carrier knows; empty: the main)
# and QPBX_PUBLIC_IP (behind NAT: the public IPv4 address that leads to this server; asked only when
# this server has private addresses only; none: no NAT)
# and QPBX_RTP_PORT_MIN and QPBX_RTP_PORT_MAX (never asked: the UDP ports of calls' audio; empty: 16384 and 32768)
# and QPBX_ROLES (never asked: comma separated edge, media, app, data, witness; empty: the first four).
# QPBX_KEY_STORE (none, aws, google, azure, vault) and its own: QPBX_KMS_REGION, QPBX_KMS_KEY_ID,
# QPBX_AWS_ACCESS_KEY_ID, QPBX_AWS_SECRET_ACCESS_KEY; QPBX_GCP_KEY, QPBX_GCP_CREDENTIALS_FILE;
# QPBX_AZURE_KEY_URL, QPBX_AZURE_TENANT_ID, QPBX_AZURE_CLIENT_ID, QPBX_AZURE_CLIENT_SECRET;
# QPBX_VAULT_ADDR, QPBX_VAULT_MOUNT, QPBX_VAULT_KEY, QPBX_VAULT_ROLE_ID, QPBX_VAULT_SECRET_ID,
# QPBX_VAULT_CA_FILE.
# Run through a pipe (curl | bash), bash reads the script as it goes: a command reading stdin
# (apt, ansible, ssh) would take the rest of it. Inside braces, bash reads it all first.
{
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
RESTORE=0
RESTORE_TIME=""
JOIN=""

# The release signing key (armored), filled in when a release is built.
# BEGIN RELEASE KEY
RELEASE_KEY=""
# END RELEASE KEY

# A fresh server is often installing Debian's own updates: wait for them (10 minutes at most).
apt_update() {
  local said=0 i
  for ((i = 0; i < 120; i++)); do
    [[ $(systemctl is-active apt-daily.service apt-daily-upgrade.service) == *activating* ]] || break
    ((said++)) || echo "  Waiting for Debian's own updates to finish"
    sleep 5
  done
  apt-get -qq update
}
apt_install() { DEBIAN_FRONTEND=noninteractive apt-get -qq -o DPkg::Lock::Timeout=600 install -y "$@"; }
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
    --restore) RESTORE=1; shift ;;
    --time) RESTORE_TIME=$2; shift 2 ;;
    --join) JOIN=$2; shift 2 ;;
    -h | --help) sed -n '2,40p' "$0"; exit 0 ;;
    *) die "unknown option $1 (see --help)" ;;
  esac
done

[[ $(id -u) == 0 ]] || die "run as root (sudo bash install.sh)"
[[ -z $RESTORE_TIME || $RESTORE == 1 ]] || die "--time goes with --restore"
[[ -z $RESTORE_TIME || $RESTORE_TIME =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}[\ T][0-9:]{8}([+-][0-9:]+|Z)?$ ]] \
  || die "--time is like \"2026-12-01 18:00:00+00\""
[[ $RESTORE == 0 || ! -f /etc/qpbx-install/version ]] \
  || die "this server is installed: to bring it back to its backups in place, run: sudo qpbx restore"
mkdir -p "$STATE" && chmod 700 "$STATE"

## Answers: saved ones, then the file given, then questions.

declare -A A
load() {
  [[ -f $1 ]] || return 0
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ ^(QPBX_[A-Z0-9_]+)=(.*)$ ]] || continue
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

# default KEY value: an answer nobody is asked for.
default() { [[ -n ${A[$1]+x} ]] || A[$1]=$2; }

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
# shellcheck disable=SC1091 # the server's own file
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
# The answers are saved after this check: with them here, the ports are Q-PBX's own (a repair).
if [[ ! -f $ANSWERS && ! -d $STATE/join ]]; then
  for port in 80 443 5060 5061; do
    ss -Hltnu "( sport = :$port )" | grep -q . && die "port $port is already in use: Q-PBX needs a server of its own"
  done
fi

## Joining a cell: its first server installs this one, over WireGuard.

if [[ -n $JOIN ]]; then
  [[ ! -f $STATE/version ]] || die "this server is an installation of its own: a server that joins is a fresh one"
  say "Joining the cell"
  apt_update
  apt_install wireguard-tools openssh-server python3 python3-apt curl >/dev/null
  umask 077
  mkdir -p "$STATE/join" /etc/wireguard /root/.ssh
  first=$(python3 - "$JOIN" "$STATE/join" <<'PY'
import base64, ipaddress, json, os, subprocess, sys
try:
    t = json.loads(base64.urlsafe_b64decode(sys.argv[1]))
    net = ipaddress.ip_network(t["network"])
except ValueError:
    sys.exit("the token is not whole: copy the command again")
for r in json.loads(subprocess.check_output(["ip", "-j", "-4", "route"])):
    if r["dst"] != "default" and r["dev"] != "qpbx0" and net.overlaps(ipaddress.ip_network(r["dst"], strict=False)):
        sys.exit(f"this server's network {r['dst']} overlaps the cell's {net}")
open(sys.argv[2] + "/key", "w").write(t["key"])
open(sys.argv[2] + "/known_hosts", "w").write(f"{t['to']} {t['host']}\n")
print(t["to"])
PY
) || die "this server cannot join"
  if [[ $(sshd -T -C user=root,host="$first",addr=10.213.0.1 | sed -n 's/^permitrootlogin //p') == @(no|forced-commands-only) ]]; then
    die "SSH here refuses root, also with a key. The cell's first server needs it, from its inside network only: put
  Match User root Address 10.213.0.0/16
    PermitRootLogin prohibit-password
at the end of /etc/ssh/sshd_config, then: systemctl reload ssh, and run this again"
  fi
  [[ -s /etc/wireguard/qpbx0.key ]] || wg genkey > /etc/wireguard/qpbx0.key
  cell() {
    ssh -i "$STATE/join/key" -o UserKnownHostsFile="$STATE/join/known_hosts" -o IdentitiesOnly=yes -o BatchMode=yes \
      -o ConnectTimeout=10 -o ServerAliveInterval=15 "root@$first" "$1"
  }
  python3 - "$(hostname -s)" "$(wg pubkey < /etc/wireguard/qpbx0.key)" "$(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)" <<'PY' > "$STATE/join/hello"
import json, sys
print(json.dumps(dict(zip(("name", "key", "host"), sys.argv[1:]))))
PY
  cell join < "$STATE/join/hello" > "$STATE/join/reply" \
    || die "the first server ($first) did not take this one (its TCP 22 must be open from here, and the invitation less than 24 hours old)"
  python3 - "$STATE/join/reply" "$first" <<'PY'
import json, os, sys
r, first = json.load(open(sys.argv[1])), sys.argv[2]
key = open("/etc/wireguard/qpbx0.key").read().strip()
with open("/etc/wireguard/qpbx0.conf", "w") as f:
    f.write(f"[Interface]\nAddress = {r['cell_ip']}/24\nListenPort = 51820\nPrivateKey = {key}\n\n"
            f"[Peer]\nPublicKey = {r['peer']['key']}\nEndpoint = {first}:51820\n"
            f"AllowedIPs = {r['peer']['cell_ip']}/32\nPersistentKeepalive = 25\n")
path = "/root/.ssh/authorized_keys"
lines = [x for x in open(path).read().splitlines() if not x.endswith(" qpbx-cluster")] if os.path.exists(path) else []
lines.append(f'from="{r["peer"]["cell_ip"]}",restrict {r["ssh"]}')
open(path, "w").write("\n".join(lines) + "\n")
PY
  systemctl enable -q wg-quick@qpbx0
  systemctl restart wg-quick@qpbx0
  inside=$(sed -n 's|^AllowedIPs = \(.*\)/32|\1|p' /etc/wireguard/qpbx0.conf)
  ping -c 1 -W 15 "$inside" >/dev/null 2>&1 || ping -c 3 -W 5 "$inside" >/dev/null 2>&1 \
    || die "WireGuard to $first does not work: UDP 51820 must be open between the servers, both ways"
  say "The first server takes over (10 to 20 minutes; it goes on if this connection is lost)"
  cell apply || die "not installed: see above. After fixing the cause, run qpbx cluster apply on the first server"
  exit 0
fi

## 2. Questions

say "Three questions"
ask QPBX_DOMAIN "The domain for companies (each company gets <company>.<domain>, e.g. acme.pbx.example.com)"
[[ ${A[QPBX_DOMAIN]} =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] \
  || die "${A[QPBX_DOMAIN]} is not a domain name (lower case, no scheme)"
ask QPBX_ADMIN_EMAIL "Your email (the first administrator)"
[[ ${A[QPBX_ADMIN_EMAIL]} =~ ^[^@[:space:]\"\\]+@[^@[:space:]\"\\]+\.[a-zA-Z]+$ ]] || die "${A[QPBX_ADMIN_EMAIL]} is not an email address"

ask QPBX_KEY_STORE "Where the master key that encrypts every secret is kept: aws (AWS KMS), google (Google Cloud KMS), azure (Azure Key Vault), vault (your own HashiCorp Vault or OpenBao), none (on this server: insecure)" "none"
case ${A[QPBX_KEY_STORE]} in
  none) ;;
  aws)
    ask QPBX_KMS_REGION "AWS region (e.g. eu-central-1)"
    ask QPBX_KMS_KEY_ID "The KMS key: its ID, ARN or alias (alias/qpbx)"
    ask QPBX_AWS_ACCESS_KEY_ID "Access key of an IAM user allowed kms:Encrypt and kms:Decrypt on it (none: this server's instance role, which keeps no key here)" "none"
    if [[ ${A[QPBX_AWS_ACCESS_KEY_ID]} == none ]]; then
      A[QPBX_AWS_ACCESS_KEY_ID]="" A[QPBX_AWS_SECRET_ACCESS_KEY]=""
    else
      ask QPBX_AWS_SECRET_ACCESS_KEY "Its secret" "" secret
    fi
    [[ ${A[QPBX_KMS_REGION]} =~ ^[a-z]{2}(-[a-z]+)+-[0-9]+$ ]] || die "${A[QPBX_KMS_REGION]} is not an AWS region" ;;
  google)
    ask QPBX_GCP_KEY "The key's resource name (projects/…/locations/…/keyRings/…/cryptoKeys/…)"
    ask QPBX_GCP_CREDENTIALS_FILE "Path on this server to a service account's JSON key allowed to encrypt and decrypt with it"
    [[ ${A[QPBX_GCP_KEY]} =~ ^projects/[^/]+/locations/[^/]+/keyRings/[^/]+/cryptoKeys/[^/]+$ ]] || die "${A[QPBX_GCP_KEY]} is not a key's resource name"
    [[ -f ${A[QPBX_GCP_CREDENTIALS_FILE]} ]] || die "no file ${A[QPBX_GCP_CREDENTIALS_FILE]}" ;;
  azure)
    ask QPBX_AZURE_KEY_URL "The key's URL (https://<vault>.vault.azure.net/keys/<name>)"
    ask QPBX_AZURE_TENANT_ID "Tenant (directory) ID"
    ask QPBX_AZURE_CLIENT_ID "Application (client) ID of an app allowed wrap key and unwrap key on it"
    ask QPBX_AZURE_CLIENT_SECRET "Its client secret" "" secret
    [[ ${A[QPBX_AZURE_KEY_URL]} =~ ^https://[^/]+/keys/[^/]+ ]] || die "${A[QPBX_AZURE_KEY_URL]} is not a Key Vault key's URL" ;;
  vault)
    ask QPBX_VAULT_ADDR "Vault or OpenBao address (https://vault.example.com:8200)"
    ask QPBX_VAULT_MOUNT "Its Transit engine's mount" "transit"
    ask QPBX_VAULT_KEY "The Transit key's name"
    ask QPBX_VAULT_ROLE_ID "AppRole role ID (a role allowed to encrypt and decrypt with that key)"
    ask QPBX_VAULT_SECRET_ID "AppRole secret ID" "" secret
    [[ $YES == 1 ]] && default QPBX_VAULT_CA_FILE ""
    ask QPBX_VAULT_CA_FILE "Path on this server to its CA certificate (empty: a public authority)" ""
    [[ ${A[QPBX_VAULT_ADDR]} =~ ^https://[^/]+/?$ ]] || die "${A[QPBX_VAULT_ADDR]} is not an https:// address"
    [[ -z ${A[QPBX_VAULT_CA_FILE]} || -f ${A[QPBX_VAULT_CA_FILE]} ]] || die "no file ${A[QPBX_VAULT_CA_FILE]}" ;;
  *) die "the master key: aws, google, azure, vault or none" ;;
esac

default QPBX_PORTAL_HOST "portal.${A[QPBX_DOMAIN]}"
default QPBX_SIP_HOST "sip.${A[QPBX_DOMAIN]}"
for h in QPBX_PORTAL_HOST QPBX_SIP_HOST; do
  [[ ${A[$h]} =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ && ${A[$h]} == *.* ]] || die "${A[$h]} is not a host name (lower case, no scheme)"
done
echo "  The portal: ${A[QPBX_PORTAL_HOST]}; phones connect to ${A[QPBX_SIP_HOST]}"
default QPBX_ADMIN_NAME "Administrator"
A[QPBX_ADMIN_NAME]=${A[QPBX_ADMIN_NAME]//[\"\\]/}

# The address of this SSH session: the firewall keeps it open for SSH. sudo removes SSH_CONNECTION:
# it is read from the processes above this one.
me="" pid=$$
while [[ -z $me && ${pid:-0} -gt 1 ]]; do
  me=$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | sed -n 's/^SSH_CONNECTION=\([^ ]*\) .*/\1/p' | head -1) || true
  me=${me#::ffff:}
  pid=$(awk '/^PPid:/ {print $2}' "/proc/$pid/status" 2>/dev/null) || true
done
# allows LIST ADDRESS: 0 the list is valid and has the address (or none is known), 1 it has not, 2 not valid.
allows() {
  python3 - "$1" "$2" <<'PY'
import ipaddress, sys
try: nets = [ipaddress.ip_network(n.strip(), strict=False) for n in sys.argv[1].split(",") if n.strip()]
except ValueError: sys.exit(2)
if not nets: sys.exit(2)
sys.exit(0 if not sys.argv[2] or any(ipaddress.ip_address(sys.argv[2]) in n for n in nets) else 1)
PY
}
command -v python3 >/dev/null || { apt_update && apt_install python3 >/dev/null; }
if [[ $me == *:* ]]; then mine_net=$me/128; else mine_net=${me:+$me/32}; fi
[[ -n $mine_net ]] && default QPBX_MANAGEMENT_IPS "$mine_net"
[[ -n ${A[QPBX_MANAGEMENT_IPS]+x} ]] || cat <<ASK
  The firewall lets only the addresses you give here reach SSH; any other is shut out.
  ${me:+You are connected from $me. }0.0.0.0/0 means everyone (only with SSH keys and no password login).
ASK
while :; do
  ask QPBX_MANAGEMENT_IPS "Addresses allowed to reach SSH (comma separated)" "$mine_net"
  rc=0
  allows "${A[QPBX_MANAGEMENT_IPS]}" "$me" || rc=$?
  [[ $rc == 0 ]] && break
  if [[ $rc == 2 ]]; then
    why="\"${A[QPBX_MANAGEMENT_IPS]}\" is not a list of addresses, such as 203.0.113.4 or 203.0.113.0/24"
  else
    why="\"${A[QPBX_MANAGEMENT_IPS]}\" does not include your own address, $me: you would be locked out of this server"
    # Installed already: the portal's firewall entries count, not this answer.
    [[ -f $STATE/version ]] && { warn "$why, unless the portal's firewall page allows it"; break; }
  fi
  [[ $YES == 1 || ! -r /dev/tty ]] && die "$why (QPBX_MANAGEMENT_IPS)"
  warn "$why"
  unset 'A[QPBX_MANAGEMENT_IPS]'
done

default QPBX_CERT_MODE per_host
case ${A[QPBX_CERT_MODE]} in
  per_host | selfsigned) ;;
  wildcard) [[ -n ${A[QPBX_ACME_DNS_PROVIDER]:-} && -n ${A[QPBX_ACME_DNS_ENV]:-} ]] \
    || die "wildcard certificates need QPBX_ACME_DNS_PROVIDER and QPBX_ACME_DNS_ENV" ;;
  external)
    ask QPBX_CERT_FILE "Path on this server to your certificate, followed by its intermediate ones (PEM)"
    ask QPBX_CERT_KEY_FILE "Path on this server to its key (PEM, without a passphrase)" ;;
  *) die "certificates: per_host, wildcard, external or selfsigned" ;;
esac
[[ ${A[QPBX_CERT_MODE]} == selfsigned ]] || default QPBX_ACME_EMAIL "${A[QPBX_ADMIN_EMAIL]}"

# The welcome page asks for the mail server; until then the setup link is printed here.
[[ -n ${A[QPBX_SMTP_HOST]:-} ]] && smtp_given=1 || smtp_given=0
default QPBX_SMTP_HOST localhost
default QPBX_SMTP_PORT 587
default QPBX_MAIL_FROM "noreply@${A[QPBX_DOMAIN]}"

# Backups. Answers from before S3 was offered have a host and no type: SFTP.
if [[ -z ${A[QPBX_BACKUP_TYPE]:-} && -n ${A[QPBX_BACKUP_HOST]:-} ]]; then A[QPBX_BACKUP_TYPE]=sftp; fi
if [[ $RESTORE == 1 ]]; then
  ask QPBX_BACKUP_TYPE "Where the backups to restore are: sftp (a server reached over SSH) or s3 (S3-compatible storage)" "s3"
  case ${A[QPBX_BACKUP_TYPE]} in
    sftp) ask QPBX_BACKUP_HOST "The SFTP server" ;;
    s3)
      ask QPBX_BACKUP_S3_ENDPOINT "The S3 endpoint (host name, :port when not 443; e.g. s3.eu-central-003.backblazeb2.com)"
      ask QPBX_BACKUP_S3_BUCKET "The bucket"
      ask QPBX_BACKUP_S3_REGION "Its region" "us-east-1"
      ask QPBX_BACKUP_S3_ACCESS_KEY "Access key"
      ask QPBX_BACKUP_S3_SECRET_KEY "Secret key" "" secret
      ask QPBX_BACKUP_S3_PATH_STYLE "Bucket in the path (yes for MinIO, Garage or an address; no for AWS and most providers)" "no"
      ask QPBX_BACKUP_LOCK_DAYS "Days the storage keeps backups from deletion (0: none; at most 21)" "14" ;;
    *) die "a restore needs the backups: sftp or s3" ;;
  esac
  ask QPBX_BACKUP_PASSWORD "The backup password of the server to restore" "" secret
else
  default QPBX_BACKUP_TYPE none
  [[ ${A[QPBX_BACKUP_TYPE]} =~ ^(none|sftp|s3)$ ]] || die "backups: none, sftp or s3"
  if [[ ${A[QPBX_BACKUP_TYPE]} != none && -z ${A[QPBX_BACKUP_PASSWORD]:-} ]]; then
    A[QPBX_BACKUP_PASSWORD]=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
    if [[ $YES == 1 ]]; then
      # Unattended runs are often logged: to a root-only file, as the master key.
      (umask 077; printf '%s\n' "${A[QPBX_BACKUP_PASSWORD]}" > /root/qpbx-backup-password)
      echo "  Backup password written to /root/qpbx-backup-password: keep a copy OFF this server (a restore needs it)."
    else
      echo "  Backup password (keep a copy OFF this server; a restore needs it): ${A[QPBX_BACKUP_PASSWORD]}"
    fi
  fi
fi
default QPBX_AUTO_UPDATES notify
[[ ${A[QPBX_AUTO_UPDATES]} =~ ^(off|notify|security|all)$ ]] || die "automatic updates: off, notify, security or all"
default QPBX_UPDATE_HOUR 3
[[ ${A[QPBX_UPDATE_HOUR]} =~ ^([0-9]|1[0-9]|2[0-3])$ ]] || die "the hour is 0 to 23"
rtp_min=${A[QPBX_RTP_PORT_MIN]:-16384} rtp_max=${A[QPBX_RTP_PORT_MAX]:-32768}
# Above 32768 Linux gives ports to outgoing connections. 2000: two for each of FreeSWITCH's 1000 sessions.
[[ $rtp_min =~ ^[1-9][0-9]{4}$ && $rtp_max =~ ^[1-9][0-9]{4}$ && $rtp_max -le 32768 && $((rtp_max - rtp_min)) -ge 2000 ]] \
  || die "the audio ports (QPBX_RTP_PORT_MIN, QPBX_RTP_PORT_MAX) are between 10000 and 32768, at least 2000 of them"
# A new server only: the portal holds them after that, and a restored one brings its own.
if [[ $RESTORE != 1 && ! -f $STATE/version ]]; then
  default QPBX_COUNTRY ""
  A[QPBX_COUNTRY]=${A[QPBX_COUNTRY]^^}
  [[ ${A[QPBX_COUNTRY]} =~ ^([A-Z]{2}|[1-9][0-9]{0,2}|)$ ]] || die "the country is two letters or a calling code"
  default QPBX_TIMEZONE "$(timedatectl show -p Timezone --value 2>/dev/null || echo Etc/UTC)"
  [[ -f /usr/share/zoneinfo/${A[QPBX_TIMEZONE]} && ${A[QPBX_TIMEZONE]} =~ ^[A-Za-z0-9/_+-]+$ ]] || die "no time zone ${A[QPBX_TIMEZONE]}"
fi
save
echo "  Answers saved in $ANSWERS (root only)."

## 3. Checking the answers

say "Checking the answers"
apt_update
apt_install --no-install-recommends \
  ansible-core python3-netaddr gpgv gpg curl ca-certificates dnsutils openssl >/dev/null

mine=$(ip -o addr show scope global | awk '{sub("/.*","",$4); print $4}')
domain=${A[QPBX_DOMAIN]}
portal=${A[QPBX_PORTAL_HOST]}
sip=${A[QPBX_SIP_HOST]}
# The certificate names them all. Companies' own names cannot be known yet: a warning only.
missing=()
echo "  DNS names this server needs:"
for name in "$portal" "$sip" "provisioning.$domain"; do
  ips=$(dig +short A "$name" | grep -E '^[0-9.]+$' | paste -sd ' ' || true)
  if [[ -z $ips ]]; then
    printf '    \033[31mMISSING\033[0m  %s\n' "$name"
    missing+=("$name")
  elif ! grep -qxF -f <(tr ' ' '\n' <<< "$ips") <(echo "$mine"); then
    printf '    \033[33mCHECK\033[0m    %s points at %s, this server has %s: right only behind NAT (QPBX_PUBLIC_IP)\n' \
      "$name" "$ips" "$(paste -sd ' ' <<< "$mine")"
  else
    printf '    \033[32mOK\033[0m       %s  %s\n' "$name" "$ips"
  fi
done
# Behind NAT, unless it serves a private network only: every address of this server is private.
private='^(10|192\.168|172\.(1[6-9]|2[0-9]|3[01])|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7]))\.'
sip_ip=$(dig +short A "$sip" | grep -E '^[0-9.]+$' | head -1 || true)
public_here=$(grep -E '^[0-9.]+$' <<< "$mine" | grep -vE "$private" || true)
if [[ -z ${A[QPBX_PUBLIC_IP]+x} && -z $public_here ]]; then
  # The local DNS may answer with the private address: then only the operator knows the public one.
  [[ -n $sip_ip && ! $sip_ip =~ $private ]] || sip_ip=none
  if [[ $YES != 1 ]] && { : < /dev/tty; } 2>/dev/null; then
    ask QPBX_PUBLIC_IP "This server has private addresses only. The fixed public address that phones and carriers outside reach it at (none: nobody outside does)" "$sip_ip"
  else
    warn "this server has private addresses only: calls with the outside have no sound unless its public address is in the answers (QPBX_PUBLIC_IP)"
  fi
fi
public_ip=${A[QPBX_PUBLIC_IP]:-}
[[ $public_ip == none ]] && public_ip=""
if [[ -n $public_ip ]]; then
  python3 -c 'import ipaddress, sys; ipaddress.IPv4Address(sys.argv[1])' "$public_ip" 2>/dev/null \
    || die "QPBX_PUBLIC_IP $public_ip is not an IPv4 address"
  grep -qxF "$public_ip" <<< "$mine" && die "QPBX_PUBLIC_IP $public_ip is this server's own address: leave it out, there is no NAT"
  echo "  Behind NAT: phones and carriers outside reach this server at $public_ip"
fi
save
if [[ -z $(dig +short A "check-$RANDOM.$domain") ]]; then
  warn "there is no wildcard DNS record (*.$domain). Best: add one, an A record to this server; it covers every name."
  echo "  If your DNS provider has none, add an A record to this server for each name by hand:"
  echo "    now:                              the names above"
  echo "    before you create each company:   <company>.$domain"
  echo "    if it takes faxes by email:       fax.<company>.$domain"
  echo "  Without its record a company's phones cannot connect (and with per_host certificates it gets none)."
fi
if [[ ${#missing[@]} -gt 0 ]]; then
  if [[ ${A[QPBX_CERT_MODE]} == selfsigned ]]; then
    warn "missing in DNS: ${missing[*]} (fine for a test install)"
  elif [[ ${A[QPBX_CERT_MODE]} == external ]]; then
    warn "missing in DNS: ${missing[*]}. The certificate does not need them, but browsers and phones do"
  else
    die "missing in DNS: ${missing[*]}. Add them, then run the installer again (your answers are kept)"
  fi
fi
# The base domain itself: on this server, or a website elsewhere (then the certificate leaves it out).
bare_here=0
grep -qxF -f <(dig +short A "$domain" | grep -E '^[0-9.]+$' || true) <(echo "$mine"; echo "${A[QPBX_SERVICE_IP]:-}"; echo "$public_ip") && bare_here=1
[[ $bare_here == 1 ]] || echo "  $domain itself points elsewhere (a website?): the certificate covers $portal and $sip"
if [[ ${A[QPBX_CERT_MODE]} == wildcard && ${A[QPBX_ACME_DNS_PROVIDER]} == dns_cf ]]; then
  token=$(sed -n 's/.*CF_Token=\([^ ]*\).*/\1/p' <<< "${A[QPBX_ACME_DNS_ENV]}")
  curl -fsS -H "Authorization: Bearer $token" https://api.cloudflare.com/client/v4/user/tokens/verify \
    | grep -q '"success":true' || die "Cloudflare refused the token in QPBX_ACME_DNS_ENV"
  echo "  Cloudflare accepts the token"
fi
# The answers as arguments, never inside the command text: a host with a ";" would run as root.
# shellcheck disable=SC2016 # $1 and $2 are for the inner shell
if [[ $smtp_given == 0 ]]; then
  :
elif timeout 8 bash -c 'exec 3<>"/dev/tcp/$1/$2"; head -c 3 <&3' _ "${A[QPBX_SMTP_HOST]}" "${A[QPBX_SMTP_PORT]}" 2>/dev/null | grep -q 220; then
  echo "  The mail server answers"
else
  warn "the mail server ${A[QPBX_SMTP_HOST]}:${A[QPBX_SMTP_PORT]} does not answer (it can be changed later in the portal)"
fi

if [[ -n ${A[QPBX_SERVICE_IP]:-} ]]; then
  ip -o -4 addr show | awk '{sub("/.*","",$4); print $4}' | grep -qxF "${A[QPBX_SERVICE_IP]}" \
    || die "QPBX_SERVICE_IP ${A[QPBX_SERVICE_IP]} is not an address of this server: add it to the network settings first"
  echo "  SIP and audio on ${A[QPBX_SERVICE_IP]}"
fi
if [[ ${A[QPBX_BACKUP_TYPE]} == s3 ]]; then
  ca=${A[QPBX_BACKUP_S3_CA_FILE]:-}
  # Any HTTP answer will do: the keys are checked when the repositories are opened.
  if curl -sS -o /dev/null --max-time 10 ${ca:+--cacert "$ca"} "https://${A[QPBX_BACKUP_S3_ENDPOINT]}/"; then
    echo "  The S3 endpoint answers"
  else
    die "the S3 endpoint https://${A[QPBX_BACKUP_S3_ENDPOINT]}/ does not answer over HTTPS"
  fi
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
    # shellcheck disable=SC2031 # the VERSION set in a subshell is /etc/os-release's, not ours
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
# shellcheck disable=SC2012 # one folder we just unpacked
release=$(ls -d "$work"/qpbx-*/ | head -1)
version=$(cat "$release/VERSION")
dir=/opt/qpbx-install/$version
rm -rf "$dir" && mkdir -p /opt/qpbx-install && mv "$release" "$dir"
echo "  Q-PBX $version"
# Once a certificate is in use, a file that expired or went away no longer stops a repair.
if [[ ${A[QPBX_CERT_MODE]} == external && $RESTORE != 1 && ! -e /etc/qpbx/tls/.external ]]; then
  QPBX_CERT_NAMES="$portal $sip provisioning.$domain *.$domain" \
    bash "$dir/ansible/roles/certificates/files/qpbx-certificate" check "${A[QPBX_CERT_FILE]}" "${A[QPBX_CERT_KEY_FILE]}" \
    || die "the certificate cannot be used (QPBX_CERT_FILE, QPBX_CERT_KEY_FILE)"
  echo "  Certificate checked"
fi

## 5. Install

say "Installing (10 to 20 minutes)"
# The addresses this server has SSH sessions from: the firewall check needs one of them inside
# the management addresses (no session cut); none (a console) is fine.
peers=$( { who -m 2>/dev/null | sed -n 's/.*(\([0-9.]*\)).*/\1/p'; ss -Htn state established '( sport = :22 )' | awk '{sub(":[0-9]+$","",$4); print $4}'; } | sort -u | tr '\n' ' ')
QPBX_BARE_HERE=$bare_here QPBX_SSH_PEERS=$peers python3 - "$STATE/vars.json" "$ANSWERS" <<'PY'
import ipaddress, json, os, sys, re
a = {}
for line in open(sys.argv[2]):
    m = re.match(r'^(QPBX_[A-Z0-9_]+)="(.*)"$', line.strip())
    if m: a[m.group(1)] = m.group(2)
v = {
  "qpbx_domain": a["QPBX_DOMAIN"],
  "qpbx_portal_host": a.get("QPBX_PORTAL_HOST") or "portal." + a["QPBX_DOMAIN"],
  "qpbx_sip_host": a.get("QPBX_SIP_HOST") or "sip." + a["QPBX_DOMAIN"],
  "qpbx_management_ips": [x.strip() if "/" in x else x.strip() + "/32" for x in a["QPBX_MANAGEMENT_IPS"].split(",") if x.strip()],
  "qpbx_cert_mode": a["QPBX_CERT_MODE"],
  "qpbx_acme_email": a.get("QPBX_ACME_EMAIL", ""),
  "qpbx_smtp_host": a["QPBX_SMTP_HOST"], "qpbx_smtp_port": int(a["QPBX_SMTP_PORT"]),
  "qpbx_smtp_username": a.get("QPBX_SMTP_USERNAME", ""), "qpbx_smtp_password": a.get("QPBX_SMTP_PASSWORD", ""),
  "qpbx_mail_from": a["QPBX_MAIL_FROM"],
}
v["qpbx_country"], v["qpbx_timezone"] = a.get("QPBX_COUNTRY", ""), a.get("QPBX_TIMEZONE", "")
store = a.get("QPBX_KEY_STORE", "none")
key_vars = {
    "aws": {"qpbx_key_provider": "aws_kms", "qpbx_kms_region": "QPBX_KMS_REGION", "qpbx_kms_key_id": "QPBX_KMS_KEY_ID",
            "qpbx_aws_access_key_id": "QPBX_AWS_ACCESS_KEY_ID", "qpbx_aws_secret_access_key": "QPBX_AWS_SECRET_ACCESS_KEY"},
    "google": {"qpbx_key_provider": "gcp_kms", "qpbx_gcp_key": "QPBX_GCP_KEY"},
    "azure": {"qpbx_key_provider": "azure_key_vault", "qpbx_azure_key_url": "QPBX_AZURE_KEY_URL",
              "qpbx_azure_tenant_id": "QPBX_AZURE_TENANT_ID", "qpbx_azure_client_id": "QPBX_AZURE_CLIENT_ID",
              "qpbx_azure_client_secret": "QPBX_AZURE_CLIENT_SECRET"},
    "vault": {"qpbx_key_provider": "vault", "qpbx_vault_addr": "QPBX_VAULT_ADDR", "qpbx_vault_mount": "QPBX_VAULT_MOUNT",
              "qpbx_vault_key": "QPBX_VAULT_KEY", "qpbx_vault_role_id": "QPBX_VAULT_ROLE_ID",
              "qpbx_vault_secret_id": "QPBX_VAULT_SECRET_ID"},
}.get(store, {})
for var, answer in key_vars.items():
    v[var] = answer if var == "qpbx_key_provider" else a.get(answer, "")
if key_vars:
    v["qpbx_key_backed_up"] = True
if store == "google":
    v["qpbx_gcp_credentials_json"] = open(a["QPBX_GCP_CREDENTIALS_FILE"]).read()
if store == "vault" and a.get("QPBX_VAULT_CA_FILE"):
    v["qpbx_vault_ca_pem"] = open(a["QPBX_VAULT_CA_FILE"]).read()
if a.get("QPBX_SERVICE_IP"):
    v["qpbx_service_ipv4"] = a["QPBX_SERVICE_IP"]
if a.get("QPBX_PUBLIC_IP", "none") not in ("", "none"):
    v["qpbx_public_ipv4"] = a["QPBX_PUBLIC_IP"]
for end in ("MIN", "MAX"):
    if a.get("QPBX_RTP_PORT_" + end):
        v["qpbx_rtp_port_" + end.lower()] = int(a["QPBX_RTP_PORT_" + end])
if a.get("QPBX_FAX_MAIL_PER_MINUTE"):
    v["qpbx_fax_mail_connections_per_minute"] = int(a["QPBX_FAX_MAIL_PER_MINUTE"])
if a.get("QPBX_ROLES"):
    v["qpbx_roles"] = [r.strip() for r in a["QPBX_ROLES"].split(",") if r.strip()]
v["qpbx_cert_bare_domain"] = os.environ.get("QPBX_BARE_HERE") == "1"
if a["QPBX_CERT_MODE"] == "external":
    v["qpbx_cert_file"], v["qpbx_cert_key_file"] = a["QPBX_CERT_FILE"], a["QPBX_CERT_KEY_FILE"]
if a["QPBX_CERT_MODE"] == "wildcard":
    v["qpbx_acme_dns_provider"] = a["QPBX_ACME_DNS_PROVIDER"]
    v["qpbx_acme_dns_env"] = dict(p.split("=", 1) for p in a.get("QPBX_ACME_DNS_ENV", "").split() if "=" in p)
nets = [ipaddress.ip_network(n, strict=False) for n in v["qpbx_management_ips"]]
inside = [p for p in os.environ.get("QPBX_SSH_PEERS", "").split() if any(ipaddress.ip_address(p) in n for n in nets)]
first = nets[0]
v["qpbx_controller_ip"] = inside[0] if inside else str(next(iter(first.hosts()), first.network_address))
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
# A cell's first server: its other servers too; else only where its files are.
cluster=("python3" "$dir/ansible/roles/qpbx_app/files/qpbx-cluster")
if [[ -f $STATE/cluster.json ]]; then "${cluster[@]}" inventory; else "${cluster[@]}" storage; fi
# What the playbook is doing, from its output: a line for each part as it starts, on a terminal a
# moving line below it (the step, its number and the time), and a failure with its reason.
# (In a variable: Python's input is the playbook's output.)
IFS= read -r -d '' PROGRESS <<'PY' || true
import queue, re, shutil, sys, threading, time
total = int(sys.argv[1] or 0)
PARTS = [
    ("Security: firewall and system settings", ("hardening", "nftables")),
    ("Database: PostgreSQL", ("etcd", "postgres")),
    ("Cache and file storage", ("valkey", "storage")),
    ("Certificates", ("certificates",)),
    ("Calls and audio: FreeSWITCH", ("freeswitch",)),
    ("The Q-PBX app", ("qpbx_app",)),
    ("Phone connections: Kamailio", ("kamailio",)),
    ("Web server: nginx", ("nginx",)),
    ("Fax by email and monitoring", ("fax_mail", "monitoring")),
    ("Update checks and backups", ("os_updates", "backup")),
]
tty, lines, start = sys.stdout.isatty(), queue.Queue(), time.time()

def read():
    for line in sys.stdin:
        lines.put(line.rstrip())
    lines.put(None)

def out(text):
    print(("\r\033[K" if tty else "") + text, flush=True)

threading.Thread(target=read, daemon=True).start()
part, done, step, error, tick = -1, 0, "starting", [], 0
while True:
    try:
        line = lines.get(timeout=0.2)
    except queue.Empty:
        line = ""
        tick += 1
        if tty:
            t = int(time.time() - start)
            count = f"step {done} of about {max(total, done)}" if total else f"step {done}"
            spin = ("|", "/", "-", chr(92))[tick % 4]
            text = f"    {spin} {t // 60}:{t % 60:02d}  {count}: {step}"
            sys.stdout.write("\r\033[K" + text[: shutil.get_terminal_size().columns - 1])
            sys.stdout.flush()
        continue
    # A failure's lines, shown once it is clear it is not one the playbook expects.
    if error and (line is None or not line.startswith(" ")):
        if line != "...ignoring":
            for e in error[:15]:
                out("  " + e)
        error = []
    if line is None:
        break
    if line.startswith(("fatal:", "failed:")):
        error = [line]
    elif error:
        error.append(line)
    m = re.match(r"(?:TASK|RUNNING HANDLER) \[(?:([a-z_]+) : )?(.*?)\]", line)
    if m:
        done += 1
        step = m[2]
        # Roles look into each other (the app's passwords before the database): only the next part counts.
        if part + 1 < len(PARTS) and m[1] in PARTS[part + 1][1]:
            part += 1
            out(f"  [{part + 1}/{len(PARTS)}] {PARTS[part][0]}")
t = int(time.time() - start)
out(f"  {t // 60} min {t % 60} s")
PY

# run_playbook [extra -e arguments]  (BOOK=restore.yml for a restore)
run_playbook() {
  local rc steps
  # Several runs in a row restart the services more often than systemd allows by itself.
  systemctl reset-failed qpbx kamailio freeswitch nginx qpbx-fwd 2>/dev/null || true
  local run=(env ANSIBLE_CONFIG="$dir/ansible/ansible.cfg" ANSIBLE_COLLECTIONS_PATH="$dir/collections"
    ANSIBLE_DEPRECATION_WARNINGS=False ansible-playbook -i "$STATE/inventory.yml" "${BOOK:-site.yml}" -e "@$STATE/vars.json" "$@")
  echo "  Every detail: sudo tail -f $STATE/install.log"
  steps=$( (cd "$dir/ansible" && "${run[@]}" --list-tasks 2>/dev/null) | grep -c 'TAGS: \[' || true)
  set +e
  (cd "$dir/ansible" && "${run[@]}") 2>&1 | tee "$STATE/install.log" | python3 -c "$PROGRESS" "$steps"
  rc=${PIPESTATUS[0]}
  set -e
  [[ $rc == 0 ]] || die "the installation stopped (the log: $STATE/install.log); run this again after fixing the cause"
}

# An SFTP target needs this server's key authorized there first: backups are switched on only
# once it is (the next run of the installer, or right away when it already is). S3 needs no key.
backup_key() {
  [[ -f /etc/qpbx-backup/id_ed25519 ]] && return 0
  # Root's for now (a fresh machine has no postgres account yet); the playbook hands the key
  # to postgres (pgBackRest) and the folder to its group.
  install -d -m 0700 /etc/qpbx-backup
  ssh-keygen -q -t ed25519 -N "" -C "qpbx-backup@$domain" -f /etc/qpbx-backup/id_ed25519
}
backup_ready() {
  case ${A[QPBX_BACKUP_TYPE]} in
    s3) return 0 ;;
    sftp) ;;
    *) return 1 ;;
  esac
  local host=${A[QPBX_BACKUP_HOST]}
  [[ -f /etc/qpbx-backup/id_ed25519 ]] || return 1
  echo ls | timeout 15 sftp -q -b - -i /etc/qpbx-backup/id_ed25519 -o BatchMode=yes \
    -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$STATE/backup_known_hosts" "qpbx-backup@$host" >/dev/null 2>&1
}
not_authorized() { # how to authorize the key; the installer stops here
  echo "  On ${A[QPBX_BACKUP_HOST]}, let the SFTP account qpbx-backup log in with:"
  echo "    $(cat /etc/qpbx-backup/id_ed25519.pub)"
  echo "  then run this installer again${1:+ $1}."
}
# Backups on in the saved variables (qpbx upgrade and qpbx restore run the playbooks with them).
backups_into_vars() {
  python3 - "$STATE/vars.json" "$ANSWERS" <<'PY'
import json, re, sys
path, answers = sys.argv[1:]
a = {}
for line in open(answers):
    m = re.match(r'^(QPBX_[A-Z0-9_]+)="(.*)"$', line.strip())
    if m: a[m.group(1)] = m.group(2)
v = json.load(open(path))
v.update(qpbx_backup_enabled=True, qpbx_backup_type=a["QPBX_BACKUP_TYPE"], qpbx_backup_password=a["QPBX_BACKUP_PASSWORD"])
if a["QPBX_BACKUP_TYPE"] == "s3":
    host, _, port = a["QPBX_BACKUP_S3_ENDPOINT"].partition(":")
    ca = a.get("QPBX_BACKUP_S3_CA_FILE", "")
    v.update(qpbx_backup_s3_endpoint=host, qpbx_backup_s3_port=int(port or 443),
             qpbx_backup_s3_bucket=a["QPBX_BACKUP_S3_BUCKET"], qpbx_backup_s3_region=a.get("QPBX_BACKUP_S3_REGION") or "us-east-1",
             qpbx_backup_s3_access_key=a["QPBX_BACKUP_S3_ACCESS_KEY"], qpbx_backup_s3_secret_key=a["QPBX_BACKUP_S3_SECRET_KEY"],
             qpbx_backup_s3_uri_style="path" if a.get("QPBX_BACKUP_S3_PATH_STYLE", "no").lower() in ("yes", "y", "true") else "host",
             qpbx_backup_s3_ca_pem=open(ca).read() if ca else "",
             qpbx_backup_lock_days=int(a.get("QPBX_BACKUP_LOCK_DAYS") or 0))
else:
    v.update(qpbx_backup_host=a["QPBX_BACKUP_HOST"], qpbx_backup_port=int(a.get("QPBX_BACKUP_PORT") or 22),
             qpbx_backup_user=a.get("QPBX_BACKUP_USER") or "qpbx-backup")
json.dump(v, open(path, "w"))
PY
}

if [[ $RESTORE == 1 ]]; then
  say "Restoring from the backups${RESTORE_TIME:+ (the state at $RESTORE_TIME)}"
  if [[ ${A[QPBX_BACKUP_TYPE]} == sftp ]]; then
    backup_key
    backup_ready || { not_authorized "with --restore"; exit 1; }
  fi
  backups_into_vars
  # This machine has no server of its own yet (checked at the start): files from the backup
  # may replace what an interrupted earlier attempt left.
  BOOK=restore.yml run_playbook -e qpbx_restore_confirm=yes -e qpbx_restore_overwrite=yes \
    ${RESTORE_TIME:+-e "{\"qpbx_restore_target_time\": \"$RESTORE_TIME\"}"}
  echo "$version" > "$STATE/version"
  "${cluster[@]}" storage # the backups may know a store these answers do not
  say "Q-PBX $version is restored"
  cat <<DONE
  Portal:      https://$portal (the accounts, tenants and phones are those of the backup)
  Phones:      $sip: if this server has a new address, point the DNS records at it
  Backups:     nightly again, to the same place
  A cell comes back as this one server: add the others again with qpbx cluster invite (fresh machines)
DONE
  exit 0
fi

# A key service: the master key is made here, shown once to keep off the server (the way back
# if the key service is lost), and wrapped by the playbook, which then removes this copy.
if [[ ${A[QPBX_KEY_STORE]} != none && ! -f /etc/qpbx/master-key.kms ]]; then
  install -d -m 0755 /etc/qpbx
  key=$(python3 - "$(head -c 32 /dev/urandom | base64)" <<'PY'
import json, os, sys
path = "/etc/qpbx/secrets.json"
s = json.load(open(path)) if os.path.exists(path) else {}
if s and "cloak_key" not in s:
    sys.exit("the master key is missing: /etc/qpbx/master-key.kms is gone. Put it back, or the backed-up key "
             "as cloak_key in /etc/qpbx/secrets.json, then run the installer again")
if not s:
    s["cloak_key"] = sys.argv[1]
    os.umask(0o077)
    json.dump(s, open(path + ".tmp", "w"))
    os.replace(path + ".tmp", path)
print(s["cloak_key"])
PY
)
  say "The master key"
  if [[ $YES == 1 ]]; then
    # Unattended runs are often logged (cloud-init, CI): the key goes to a root-only file, not
    # the screen.
    (umask 077; printf '%s\n' "$key" > /root/qpbx-master-key)
    cat <<KEY
  Written to /root/qpbx-master-key (root only). Copy it somewhere safe OFF this server, then
  delete that file: with it, the data can be read even if the key service is lost.
KEY
  else
    cat <<KEY
  Keep this somewhere safe OFF this server: with it, the data can be read even if the key
  service is lost. The server keeps only a copy wrapped by the key service.
    $key
KEY
    read -r -p "  Type yes once it is stored: " ok < /dev/tty
    [[ $ok == yes ]] || die "stopped: run the installer again once the key is stored (it shows the same key)"
  fi
fi

first_install=1
[[ -f $STATE/version ]] && first_install=0
previous=$(cat "$STATE/version" 2>/dev/null || true)
backup_ready && backups_into_vars
run_playbook
echo "$version" > "$STATE/version"
# The playbook wrote the servers as they were when it started: one invited since is let in again.
[[ ! -f $STATE/cluster.json ]] || "${cluster[@]}" daily || true
# Kept, as qpbx upgrade does: this release and the one before it (a rollback needs its packages).
for d in /opt/qpbx-install/*/; do
  [[ $d == "/opt/qpbx-install/$version/" || $d == "/opt/qpbx-install/$previous/" ]] || rm -rf "$d"
done
backups_on=0
if [[ ${A[QPBX_BACKUP_TYPE]} != none ]]; then
  [[ ${A[QPBX_BACKUP_TYPE]} == sftp ]] && backup_key
  if backup_ready; then
    grep -q 'qpbx-backup-db' <(systemctl list-timers --all 2>/dev/null) || { say "Switching backups on"; backups_into_vars; run_playbook; }
    backups_on=1
  fi
fi

## 6. The first administrator

say "The first administrator"
# Answers reach the code as environment variables, never as part of it.
export QPBX_ARG_EMAIL=${A[QPBX_ADMIN_EMAIL]} QPBX_ARG_NAME=${A[QPBX_ADMIN_NAME]}
# A link only for an account created now: one already set up keeps its password and two-factor.
link=$(qpbx eval 'QPBX.Release.first_platform_admin(System.fetch_env!("QPBX_ARG_EMAIL"), System.fetch_env!("QPBX_ARG_NAME"))' | tail -1)
if [[ $link == exists ]]; then
  setup="Your account ${A[QPBX_ADMIN_EMAIL]} is already set up. A new setup link, if needed:
    qpbx eval 'QPBX.Release.setup_link(\"${A[QPBX_ADMIN_EMAIL]}\")'"
else
  setup="Set up your account (password and two-factor authentication), within 48 hours:
    $link"
fi

# Automatic updates: the answer on the first install; later the portal's setting wins.
[[ $first_install == 1 ]] && QPBX_ARG_MODE=${A[QPBX_AUTO_UPDATES]} QPBX_ARG_HOUR=${A[QPBX_UPDATE_HOUR]} \
  qpbx eval 'QPBX.Release.set_auto_update(System.fetch_env!("QPBX_ARG_MODE"), String.to_integer(System.fetch_env!("QPBX_ARG_HOUR")))' >/dev/null

# The version for the portal (Settings > Updates); the hourly timer keeps it current.
/usr/local/sbin/qpbx-upgrade publish >/dev/null 2>&1 || true

say "Q-PBX $version is installed"
cat <<DONE
  Portal:      https://$portal/platform
  $setup
  Phones:      $sip (UDP and TCP 5060, TLS 5061); companies: <company>.$domain
  Answers:     $ANSWERS (keep it private; run this installer again with the same answers to repair)
  Updates:     qpbx upgrade (qpbx status shows the version and the newest release)
DONE
# SSH is left as it is; advice where it is weaker than it could be.
ssh_conf=$(sshd -T 2>/dev/null || true)
if grep -qi '^passwordauthentication yes' <<< "$ssh_conf"; then
  echo "  Advice:      SSH accepts passwords. Once your key works, turn them off: put"
  echo "               \"PasswordAuthentication no\" in /etc/ssh/sshd_config.d/10-owner.conf, systemctl reload ssh"
fi
if grep -qi '^permitrootlogin yes' <<< "$ssh_conf"; then
  echo "  Advice:      SSH lets root log in. Safer: an admin account with sudo and your key"
  echo "               (adduser NAME; usermod -aG sudo NAME; copy /root/.ssh/authorized_keys to it),"
  echo "               then \"PermitRootLogin no\" in the same file. Keep a way in before you switch it off."
fi
where=${A[QPBX_BACKUP_HOST]:-}
[[ ${A[QPBX_BACKUP_TYPE]} == s3 ]] && where="s3://${A[QPBX_BACKUP_S3_BUCKET]}/$domain at ${A[QPBX_BACKUP_S3_ENDPOINT]}"
if [[ $backups_on == 1 ]]; then
  echo "  Backups:     nightly to $where; keep a copy of $ANSWERS off this server (it holds the"
  echo "               backup password): with it, install.sh --restore rebuilds this server"
  lock=${A[QPBX_BACKUP_LOCK_DAYS]:-0}
  if [[ ${A[QPBX_BACKUP_TYPE]} == s3 && $lock != 0 ]]; then
    echo "  Lock rules:  at the provider, keep these from deletion for $lock days (in bucket ${A[QPBX_BACKUP_S3_BUCKET]}):"
    for prefix in pgbackrest/backup/qpbx/2 pgbackrest/archive/qpbx/1 restic/data/ restic/snapshots/ restic/keys/; do
      echo "                 $domain/$prefix"
    done
  fi
elif [[ ${A[QPBX_BACKUP_TYPE]} == sftp ]]; then
  echo "  Backups:     NOT on yet."
  not_authorized ": it switches them on"
fi
exit 0
}
