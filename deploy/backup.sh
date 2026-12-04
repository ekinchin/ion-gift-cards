#!/usr/bin/env bash
set -euo pipefail
cd /opt/ion-gift-card/current
exec 9>/run/lock/ion-gift-card-backup.lock
flock -w 300 9
kind=${1:-incr}
case "$kind" in full|incr) ;; *) exit 2 ;; esac
failed=0
repositories='[]'
for repo in 1 2; do
  # A failed repository must not prevent a backup in the other one.
  if docker compose --env-file /etc/ion-gift-card/images.env -f deploy/compose.yaml exec -T --user postgres postgres \
    pgbackrest --stanza=ion --repo="$repo" --type="$kind" backup; then
    printf '{"event":"ion_backup","repo":%s,"ok":true}\n' "$repo"
    ok=true
  else
    printf '{"event":"ion_backup","repo":%s,"ok":false}\n' "$repo" >&2
    failed=1
    ok=false
  fi
  repositories=$(jq -c --argjson repo "$repo" --argjson ok "$ok" '. + [{repo:$repo,ok:$ok}]' <<< "$repositories")
done
umask 077
status=$(mktemp /var/lib/ion-gift-card/backup-status.XXXXXX)
trap 'rm -f "$status"' EXIT
jq -cn --argjson at "$(date +%s)" --argjson repositories "$repositories" \
  '{at:$at,ok:($repositories | all(.ok)),repositories:$repositories}' > "$status"
mv "$status" /var/lib/ion-gift-card/backup-status.json
(( failed == 0 )) || exit 1
# Expired conversational state is not business history.
docker compose --env-file /etc/ion-gift-card/images.env -f deploy/compose.yaml exec -T --user postgres postgres \
  psql -U postgres -d ion_gift_card -v ON_ERROR_STOP=1 -c 'DO $$ BEGIN IF to_regclass('\''public.bot_sessions'\'') IS NOT NULL THEN DELETE FROM public.bot_sessions WHERE expires_at < now(); END IF; END $$'
