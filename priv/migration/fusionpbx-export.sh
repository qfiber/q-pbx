#!/bin/bash
# Exports one FusionPBX domain for Q-PBX's FusionPBX import: its rows of the tables the import
# reads (JSON, one file per table), its recordings, voicemail greetings and music on hold, in one
# .tar.gz. It only reads: run it as root on the FusionPBX server.
#
#   bash fusionpbx-export.sh <domain> [output.tar.gz]
#
# The database is reached as the postgres user (database "fusionpbx", or PGDATABASE). The
# archive holds the extensions' SIP passwords and voicemail PINs: keep it as safe as a backup.
# Users, their passwords, call records, logs and carrier gateways are not exported.
set -euo pipefail
# Every file made here holds secrets: root's only from the start, not after a chmod.
umask 077

domain=${1:?usage: fusionpbx-export.sh <domain> [output.tar.gz]}
[[ $domain =~ ^[A-Za-z0-9.-]+$ ]] || { echo "not a domain: $domain" >&2; exit 1; }
out=$(realpath -m "${2:-fusionpbx-${domain}.tar.gz}")
# Never written through a link or over a file someone left there.
[[ -e $out || -L $out ]] && { echo "$out exists: remove it or name another file" >&2; exit 1; }
db=${PGDATABASE:-fusionpbx}

tables=(
  v_domains v_domain_settings
  v_extensions v_extension_settings v_follow_me v_follow_me_destinations
  v_voicemails v_voicemail_greetings v_voicemail_options v_voicemail_destinations
  v_devices v_device_lines v_device_keys v_device_settings
  v_device_profiles v_device_profile_keys v_device_profile_settings
  v_destinations v_dialplans v_dialplan_details
  v_contacts v_contact_phones v_contact_emails v_contact_groups
  v_ring_groups v_ring_group_destinations v_ivr_menus v_ivr_menu_options
  v_recordings v_music_on_hold v_call_flows v_call_block
  v_call_center_queues v_call_center_agents v_call_center_tiers
  v_conference_centers v_conference_rooms v_conferences
  v_paging_groups v_paging_group_destinations v_pin_numbers
)

q() { sudo -u postgres psql -X -A -t -q -v ON_ERROR_STOP=1 -d "$db" "$@"; }

uuid=$(q -v d="$domain" <<<"select domain_uuid from v_domains where domain_name = :'d'")
if [[ -z "$uuid" ]]; then
  echo "no domain named $domain; these are there:" >&2
  q <<<"select domain_name from v_domains order by 1" >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/db" "$work/files"

# Rows FusionPBX saves inside another record can lack domain_uuid: they belong to the domain
# through that record (table: its parent and the key they share).
declare -A parent=(
  [v_extension_settings]="v_extensions extension_uuid"
  [v_follow_me_destinations]="v_follow_me follow_me_uuid"
  [v_voicemail_greetings]="v_voicemails voicemail_uuid"
  [v_voicemail_options]="v_voicemails voicemail_uuid"
  [v_voicemail_destinations]="v_voicemails voicemail_uuid"
  [v_device_lines]="v_devices device_uuid"
  [v_device_keys]="v_devices device_uuid"
  [v_device_settings]="v_devices device_uuid"
  [v_device_profile_keys]="v_device_profiles device_profile_uuid"
  [v_device_profile_settings]="v_device_profiles device_profile_uuid"
  [v_dialplan_details]="v_dialplans dialplan_uuid"
  [v_contact_phones]="v_contacts contact_uuid"
  [v_contact_emails]="v_contacts contact_uuid"
  [v_contact_groups]="v_contacts contact_uuid"
  [v_ring_group_destinations]="v_ring_groups ring_group_uuid"
  [v_ivr_menu_options]="v_ivr_menus ivr_menu_uuid"
  [v_call_center_tiers]="v_call_center_queues call_center_queue_uuid"
  [v_conference_rooms]="v_conference_centers conference_center_uuid"
  [v_paging_group_destinations]="v_paging_groups paging_group_uuid"
)

for t in "${tables[@]}"; do
  # Tables an older FusionPBX does not have are left out.
  [[ $(q -v t="$t" <<<"select to_regclass(:'t') is not null") == t ]] || continue
  where="r.domain_uuid = :'u'"
  read -r p key <<<"${parent[$t]:-}"
  if [[ -n $key && $(q -v t="${t#v_}" -v k="$key" <<<"select count(*) from information_schema.columns
      where table_name = 'v_' || :'t' and column_name = :'k'") == 1 ]]; then
    where="$where or (r.domain_uuid is null and r.$key in (select $key from $p where domain_uuid = :'u'))"
  fi
  q -v u="$uuid" >"$work/db/$t.json" <<<"select coalesce(json_agg(r), '[]') from $t r where $where"
done

setting() {
  q -v s="$1" <<<"select default_setting_value from v_default_settings
    where default_setting_category = 'switch' and default_setting_subcategory = :'s'
      and default_setting_enabled = true limit 1"
}
recordings=$(setting recordings)
voicemail=$(setting voicemail)
sounds=$(setting sounds)

copy() { [[ -d "$1" ]] && mkdir -p "$2" && cp -a "$1/." "$2/"; return 0; }
copy "${recordings:-/var/lib/freeswitch/recordings}/$domain" "$work/files/recordings"
copy "${sounds:-/usr/share/freeswitch/sounds}/music/$domain" "$work/files/music"
# Greetings only: the messages in the boxes stay behind.
vm="${voicemail:-/var/lib/freeswitch/storage/voicemail}/default/$domain"
if [[ -d "$vm" ]]; then
  find "$vm" -mindepth 2 -maxdepth 2 -type f -name 'greeting_*' -print0 |
    while IFS= read -r -d '' f; do
      box=$(basename "$(dirname "$f")")
      mkdir -p "$work/files/voicemail/$box"
      cp -a "$f" "$work/files/voicemail/$box/"
    done
fi

version=$(q <<<"select software_version from v_software limit 1" 2>/dev/null || true)
printf '{"source": "fusionpbx", "format": 1, "domain": "%s", "version": "%s", "exported_at": "%s"}\n' \
  "$domain" "${version:-}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$work/qpbx-export.json"

tar -C "$work" -czf "$out" qpbx-export.json db files
chmod 600 "$out"
echo "$out"
