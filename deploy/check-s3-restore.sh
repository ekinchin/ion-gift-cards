#!/usr/bin/env bash
# Restore production backups to disposable data directories, without publishing ports.
set -euo pipefail
[[ $(id -u) == 0 ]] || { echo 'Run as root'; exit 2; }
cd /opt/ion-gift-card/current
compose() { docker compose --env-file /etc/ion-gift-card/images.env -f deploy/compose.yaml "$@"; }
image=$(sed -n 's/^POSTGRES_IMAGE=//p' /etc/ion-gift-card/images.env)
[[ "$image" == ghcr.io/*@sha256:* ]] || exit 2
exec 7>/run/lock/ion-gift-card-restore-check.lock
flock -n 7
root=$(mktemp -d /var/lib/ion-gift-card/restore-check.XXXXXX)
chmod 750 "$root"
chgrp 999 "$root"
container="ion-restore-check-${root##*.}"
cleanup() {
  status=$?
  if (( status != 0 )); then docker logs --tail 35 "$container" >&2 2>/dev/null || true; fi
  docker rm -f "$container" >/dev/null 2>&1 || true
  rm -rf -- "$root"
}
trap cleanup EXIT
schema_sql="SELECT md5(string_agg(table_name||':'||column_name||':'||data_type,',' ORDER BY table_name,ordinal_position)) FROM information_schema.columns WHERE table_schema='public'"
expected=$(compose exec -T --user postgres postgres psql -d ion_gift_card -At -v ON_ERROR_STOP=1 -c "$schema_sql")
[[ "$expected" =~ ^[a-f0-9]{32}$ ]] || { echo 'Source schema is empty'; exit 1; }
max_connections=$(compose exec -T --user postgres postgres psql -d ion_gift_card -At -c 'SHOW max_connections')
[[ "$max_connections" =~ ^[0-9]+$ ]] || exit 1
# Close the current WAL segment and verify delivery to both production repositories.
compose exec -T --user postgres postgres pgbackrest --stanza=ion check
for repo in 1 2; do
  backup_bytes=$(compose exec -T --user postgres postgres pgbackrest --stanza=ion --repo="$repo" --output=json info \
    | jq -er '.[0].backup | max_by(.timestamp.stop) | .info.size')
  available_bytes=$(df --output=avail -B1 /var/lib/ion-gift-card | tail -1 | tr -d ' ')
  [[ "$backup_bytes" =~ ^[0-9]+$ && "$available_bytes" =~ ^[0-9]+$ ]] || exit 1
  (( available_bytes > backup_bytes + 2147483648 )) || {
    echo "Not enough disk for a disposable repo$repo restore while keeping 2 GiB free"; exit 1;
  }
  dir="$root/repo$repo"
  install -d -o 999 -g 999 -m 700 "$dir"
  conf="$root/repo$repo.conf"
  awk -v other="$((3 - repo))" '
    /^archive-async=/ { $0="archive-async=n" }
    /^log-level-file=/ { $0="log-level-file=off" }
    /^log-level-console=/ { $0="log-level-console=warn" }
    $0 !~ "^repo" other "-"
  ' /etc/pgbackrest/pgbackrest.conf > "$conf"
  chown root:999 "$conf"
  chmod 640 "$conf"
  echo "Restoring repo$repo with the other repository removed from its configuration"
  docker run --rm --user postgres --memory 256m \
    -v "$dir:/var/lib/postgresql/data" -v "$conf:/etc/pgbackrest/pgbackrest.conf:ro" \
    "$image" pgbackrest --stanza=ion --repo="$repo" restore
  # Restored PostgreSQL must never archive a new timeline to production repositories.
  docker run -d --name "$container" --memory 256m --shm-size 64m \
    -v "$dir:/var/lib/postgresql/data" -v "$conf:/etc/pgbackrest/pgbackrest.conf:ro" \
    "$image" postgres -c archive_mode=off -c shared_buffers=32MB -c "max_connections=$max_connections" \
    -c listen_addresses=127.0.0.1 >/dev/null
  matched=false
  for attempt in $(seq 1 180); do
    [[ $(docker inspect --format '{{.State.Running}}' "$container") == true ]] || break
    recovered=$(docker exec -u postgres "$container" psql -d ion_gift_card -At \
      -c 'SELECT NOT pg_is_in_recovery()' 2>/dev/null || true)
    if [[ "$recovered" == t ]]; then
      actual=$(docker exec -u postgres "$container" psql -d ion_gift_card -At -v ON_ERROR_STOP=1 -c "$schema_sql")
      [[ "$actual" == "$expected" ]] && matched=true
      break
    fi
    sleep 1
  done
  [[ "$matched" == true ]] || { echo "Restore from repo$repo failed to replay the current schema"; exit 1; }
  echo "PASS repo$repo: recovery completed; public schema matches production"
  docker rm -f "$container" >/dev/null
  rm -rf -- "$dir"
done
