#!/usr/bin/env bash
# Destructive only to uniquely named disposable Docker containers/volumes created here.
set -euo pipefail
cd "$(dirname "$0")/.."
image=${POSTGRES_TEST_IMAGE:-ion-backrest-test:local}
temp_dir=$(mktemp -d /tmp/ion-backrest-test.XXXXXX)
chmod 755 "$temp_dir"
prefix="ion-backrest-${temp_dir##*.}"
containers=("$prefix-source" "$prefix-restore1" "$prefix-restore2")
volumes=("$prefix-data" "$prefix-repo1" "$prefix-repo2" "$prefix-restored1" "$prefix-restored2")
cleanup() {
  result=$?
  if (( result != 0 )); then
    docker logs --tail 40 "${containers[0]}" >&2 || true
  fi
  docker rm -f "${containers[@]}" >/dev/null 2>&1 || true
  docker volume rm "${volumes[@]}" >/dev/null 2>&1 || true
  rm -rf "$temp_dir"
}
trap cleanup EXIT
cat > "$temp_dir/pgbackrest.conf" <<'EOF'
[global]
repo1-type=posix
repo1-path=/repo1
repo1-cipher-type=aes-256-cbc
repo1-cipher-pass=disposable-test-repository-one
repo1-retention-full=2
repo2-type=posix
repo2-path=/repo2
repo2-cipher-type=aes-256-cbc
repo2-cipher-pass=disposable-test-repository-two
repo2-retention-full=2
archive-async=y
start-fast=y
spool-path=/tmp/pgbackrest-spool
log-path=/tmp/pgbackrest-log
log-level-file=warn
log-level-console=warn
[ion]
pg1-path=/var/lib/postgresql/data
pg1-user=postgres
pg1-database=ion_gift_card
EOF
for volume in "${volumes[@]}"; do docker volume create "$volume" >/dev/null; done
for volume in "${volumes[@]:1}"; do
  docker run --rm --entrypoint chown -v "$volume:/data" "$image" 999:999 /data
done
source_container=${containers[0]}
docker run -d --name "$source_container" -e POSTGRES_PASSWORD=disposable-local-test \
  -e POSTGRES_DB=ion_gift_card -v "${volumes[0]}:/var/lib/postgresql/data" \
  -v "${volumes[1]}:/repo1" -v "${volumes[2]}:/repo2" \
  -v "$temp_dir/pgbackrest.conf:/etc/pgbackrest/pgbackrest.conf:ro" "$image" \
  postgres -c archive_mode=on -c 'archive_command=pgbackrest --stanza=ion archive-push %p' >/dev/null
for attempt in $(seq 1 40); do
  if docker exec "$source_container" pg_isready -h 127.0.0.1 -U postgres >/dev/null; then break; fi
  sleep 1
done
docker exec -u postgres "$source_container" mkdir -p /tmp/pgbackrest-log /tmp/pgbackrest-spool
psql_source() { docker exec -u postgres "$source_container" psql -d ion_gift_card -v ON_ERROR_STOP=1 "$@"; }
backrest() { docker exec -u postgres "$source_container" pgbackrest --stanza=ion "$@"; }
backrest stanza-create
psql_source -c 'CREATE TABLE restore_probe(id integer primary key); INSERT INTO restore_probe VALUES (1)' >/dev/null
for repo in 1 2; do
  echo "Checking full backup in repo$repo"
  backrest --repo="$repo" --type=full backup
  backrest --repo="$repo" --output=json info > "$temp_dir/info$repo.json"
  if ! jq -ce --argjson repo "$repo" --argjson now "$(date +%s)" -f deploy/backup-health.jq \
    "$temp_dir/info$repo.json" | jq -e '.ok' >/dev/null; then
    cat "$temp_dir/info$repo.json" >&2
    echo "Backup health check failed for repo$repo" >&2
    exit 1
  fi
done
# A fresh backup in repo1 must not hide a missing/stale backup in repo2.
jq 'map(.backup |= map(.timestamp.stop -= 100000))' "$temp_dir/info2.json" > "$temp_dir/stale.json"
jq -ce --argjson repo 2 --argjson now "$(date +%s)" -f deploy/backup-health.jq \
  "$temp_dir/stale.json" | jq -e '.ok == false' >/dev/null
psql_source -c 'INSERT INTO restore_probe VALUES (2); SELECT pg_switch_wal()' >/dev/null
backrest check
# Keep repo1 offline for two segments. Async archiving must keep feeding repo2.
docker exec -u root "$source_container" chmod 000 /repo1
for id in 3 4; do
  psql_source -c "INSERT INTO restore_probe VALUES ($id)" >/dev/null
  wal=$(psql_source -At -c 'SELECT pg_walfile_name(pg_current_wal_insert_lsn())')
  psql_source -c 'SELECT pg_switch_wal()' >/dev/null
  delivered=false
  for attempt in $(seq 1 40); do
    if backrest --repo=2 --no-archive-async archive-get "$wal" /tmp/delivered-wal >/dev/null 2>&1; then
      delivered=true
      break
    fi
    sleep 1
  done
  [[ "$delivered" == true ]] || { echo 'Repo2 stopped receiving WAL while repo1 was offline' >&2; exit 1; }
done
docker exec -u root "$source_container" chmod 755 /repo1
backrest check
docker stop "$source_container" >/dev/null
for repo in 1 2; do
  restored=${containers[$repo]}
  data_volume=${volumes[$((repo + 2))]}
  repo_volume=${volumes[$repo]}
  # Mount only the selected repository; the other one is absent.
  awk -v other="$((3 - repo))" '/^archive-async=/{ $0="archive-async=n" } $0 !~ "^repo" other "-"' \
    "$temp_dir/pgbackrest.conf" > "$temp_dir/restore$repo.conf"
  docker run --rm -u postgres -v "$data_volume:/var/lib/postgresql/data" -v "$repo_volume:/repo$repo" \
    -v "$temp_dir/restore$repo.conf:/etc/pgbackrest/pgbackrest.conf:ro" "$image" \
    pgbackrest --stanza=ion --repo="$repo" restore
  docker run -d --name "$restored" -v "$data_volume:/var/lib/postgresql/data" -v "$repo_volume:/repo$repo" \
    -v "$temp_dir/restore$repo.conf:/etc/pgbackrest/pgbackrest.conf:ro" "$image" >/dev/null
  count=0
  for attempt in $(seq 1 40); do
    count=$(docker exec -u postgres "$restored" psql -d ion_gift_card -At \
      -c 'SELECT count(*) FROM restore_probe WHERE NOT pg_is_in_recovery()' 2>/dev/null || true)
    if [[ "$count" == 4 ]]; then break; fi
    sleep 1
  done
  if [[ "$count" != 4 ]]; then
    docker logs --tail 40 "$restored" >&2
    echo "Restore from repo$repo did not finish replaying all four transactions" >&2
    exit 1
  fi
  echo "PASS: independent encrypted restore from repo$repo includes transactions after both backups"
done
echo 'PASS: repo2 received multiple WAL segments during a repo1 outage'
