#!/usr/bin/env bash
set -euo pipefail
cd /opt/ion-gift-card/current
exec 9>/run/lock/ion-gift-card-backup.lock
flock -w 300 9
kind=${1:-incr}
case "$kind" in full|incr) ;; *) exit 2 ;; esac
failed=0
for repo in 1 2; do
  # A failed repository must not prevent a backup in the other one.
  if docker compose --env-file /etc/ion-gift-card/images.env -f deploy/compose.yaml exec -T --user postgres postgres \
    pgbackrest --stanza=ion --repo="$repo" --type="$kind" backup; then
    printf '{"event":"ion_backup","repo":%s,"ok":true}\n' "$repo"
  else
    printf '{"event":"ion_backup","repo":%s,"ok":false}\n' "$repo" >&2
    failed=1
  fi
done
(( failed == 0 )) || exit 1
# Expired conversational state is not business history.
docker compose --env-file /etc/ion-gift-card/images.env -f deploy/compose.yaml exec -T --user postgres postgres \
  psql -U postgres -d ion_gift_card -v ON_ERROR_STOP=1 -c 'DELETE FROM bot_sessions WHERE expires_at < now()'
