#!/usr/bin/env bash
# Emits one small JSON record to journald/syslog. Failures also produce a nonzero exit.
set -euo pipefail
cd /opt/ion-gift-card/current
compose() { docker compose --env-file /etc/ion-gift-card/images.env -f deploy/compose.yaml "$@"; }
disk=$(df --output=pcent /var/lib/ion-gift-card/postgres | tail -1 | tr -dc '0-9')
containers=$(compose ps --all --format json | jq -sc '[.[] | if type == "array" then .[] else . end | select(.Service == "api" or .Service == "bot" or .Service == "postgres") | {service:.Service,state:.State,health:.Health}]')
wal=$(compose exec -T --user postgres postgres psql -U postgres -d ion_gift_card -At -c "SELECT COALESCE(sum(size),0) FROM pg_ls_waldir()")
repositories='[]'
now=$(date +%s)
for repo in 1 2; do
  if info=$(timeout 25 docker compose --env-file /etc/ion-gift-card/images.env -f deploy/compose.yaml \
      exec -T --user postgres postgres pgbackrest --stanza=ion --repo="$repo" --output=json info) \
    && health=$(jq -ce --argjson repo "$repo" --argjson now "$now" -f deploy/backup-health.jq <<< "$info"); then
    :
  else
    health=$(jq -cn --argjson repo "$repo" '{repo:$repo,ok:false,backup_age_seconds:null,error:"repository_check_failed"}')
  fi
  repositories=$(jq -c --argjson health "$health" '. + [$health]' <<< "$repositories")
done
archive_age=$(compose exec -T --user postgres postgres psql -U postgres -d ion_gift_card -At -c "SELECT coalesce(max(extract(epoch from now()-modification))::bigint,0) FROM pg_ls_archive_statusdir() WHERE name LIKE '%.ready'")
ok=true
backup_attempt='null'
if [[ -f /var/lib/ion-gift-card/backup-status.json ]]; then
  backup_attempt=$(cat /var/lib/ion-gift-card/backup-status.json)
  if ! jq -e '.ok == true' <<< "$backup_attempt" >/dev/null; then ok=false; fi
fi
if (( disk >= 80 || archive_age > 900 || wal > 2147483648 )); then ok=false; fi
if ! jq -e 'length == 2 and all(.ok)' <<< "$repositories" >/dev/null; then ok=false; fi
if ! jq -e 'length == 3 and all(.state == "running" and .health == "healthy")' <<< "$containers" >/dev/null; then ok=false; fi
jq -cn --argjson ok "$ok" --argjson disk "$disk" --argjson wal "$wal" --argjson repositories "$repositories" --argjson archive_age "$archive_age" --argjson containers "$containers" --argjson backup_attempt "$backup_attempt" \
  '{event:"ion_monitor",ok:$ok,disk_used_percent:$disk,wal_bytes:$wal,repositories:$repositories,last_backup_attempt:$backup_attempt,oldest_pending_archive_seconds:$archive_age,containers:$containers}'
[[ "$ok" == true ]]
