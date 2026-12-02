#!/usr/bin/env bash
# Emits one small JSON record to journald/syslog. Failures also produce a nonzero exit.
set -euo pipefail
cd /opt/ion-gift-card/current
compose() { docker compose --env-file /etc/ion-gift-card/images.env -f deploy/compose.yaml "$@"; }
disk=$(df --output=pcent /var/lib/ion-gift-card/postgres | tail -1 | tr -dc '0-9')
containers=$(compose ps --all --format json | jq -sc '[.[] | if type == "array" then .[] else . end | select(.Service == "api" or .Service == "bot" or .Service == "postgres") | {service:.Service,state:.State,health:.Health}]')
wal=$(compose exec -T --user postgres postgres psql -U postgres -d ion_gift_card -At -c "SELECT COALESCE(sum(size),0) FROM pg_ls_waldir()")
info=$(compose exec -T --user postgres postgres pgbackrest --stanza=ion --output=json info)
backup_age=$(jq -r '([.[].backup[]?.timestamp.stop] | max) as $last | if $last then (now - $last | floor) else 999999999 end' <<< "$info")
archive_age=$(compose exec -T --user postgres postgres psql -U postgres -d ion_gift_card -At -c "SELECT coalesce(max(extract(epoch from now()-modification))::bigint,0) FROM pg_ls_archive_statusdir() WHERE name LIKE '%.ready'")
ok=true
if (( disk >= 80 || backup_age > 93600 || archive_age > 900 || wal > 2147483648 )); then ok=false; fi
if ! jq -e 'length == 3 and all(.state == "running" and .health == "healthy")' <<< "$containers" >/dev/null; then ok=false; fi
jq -cn --argjson ok "$ok" --argjson disk "$disk" --argjson wal "$wal" --argjson backup_age "$backup_age" --argjson archive_age "$archive_age" --argjson containers "$containers" \
  '{event:"ion_monitor",ok:$ok,disk_used_percent:$disk,wal_bytes:$wal,backup_age_seconds:$backup_age,oldest_pending_archive_seconds:$archive_age,containers:$containers}'
[[ "$ok" == true ]]
