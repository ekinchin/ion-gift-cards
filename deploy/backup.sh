#!/usr/bin/env bash
set -euo pipefail
cd /opt/ion-gift-card/current
exec 9>/run/lock/ion-gift-card-backup.lock
flock -w 300 9
kind=${1:-incr}
case "$kind" in full|incr) ;; *) exit 2 ;; esac
docker compose --env-file /etc/ion-gift-card/images.env -f deploy/compose.yaml exec -T --user postgres postgres \
  pgbackrest --stanza=ion --type="$kind" backup
# Expired conversational state is not business history.
docker compose --env-file /etc/ion-gift-card/images.env -f deploy/compose.yaml exec -T --user postgres postgres \
  psql -U postgres -d ion_gift_card -v ON_ERROR_STOP=1 -c 'DELETE FROM bot_sessions WHERE expires_at < now()'
