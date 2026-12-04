#!/usr/bin/env bash
# Run as root on the VM. Do not enable shell tracing: env files contain credentials.
set -euo pipefail
cd /opt/ion-gift-card/current
exec 8>/run/lock/ion-gift-card-deploy.lock
flock -w 600 8
app_image=${1:?App image digest required}
pg_image=${2:?Postgres image digest required}
mode=${3:-update}
[[ "$app_image" == ghcr.io/*@sha256:* && "$pg_image" == ghcr.io/*@sha256:* ]] || exit 2
case "$mode" in bootstrap|update) ;; *) exit 2 ;; esac
config=/etc/ion-gift-card
test -r "$config/api.env" && test -r "$config/bot.env" && test -r "$config/postgres.env"
test -r /etc/pgbackrest/pgbackrest.conf
umask 077
next=$(mktemp "$config/images.next.XXXXXX")
trap 'rm -f "$next"' EXIT
printf 'APP_IMAGE=%s\nPOSTGRES_IMAGE=%s\n' "$app_image" "$pg_image" > "$next"
compose_files=(-f deploy/compose.yaml)
if [[ -f "$config/telegram-route.yaml" ]]; then
  compose_files+=(-f "$config/telegram-route.yaml")
fi
compose() { docker compose --env-file "$next" "${compose_files[@]}" "$@"; }
compose config --quiet
compose pull postgres api bot migrate
if [[ "$mode" == update ]]; then
  # Never upgrade PostgreSQL as part of an ordinary app release.
  old_pg=$(sed -n 's/^POSTGRES_IMAGE=//p' "$config/images.env")
  [[ "$old_pg" == "$pg_image" ]] || { echo 'Postgres image change requires a separate maintenance operation'; exit 1; }
  /opt/ion-gift-card/current/deploy/backup.sh incr
else
  test ! -s /var/lib/ion-gift-card/postgres/PG_VERSION || { echo 'Bootstrap requires an empty database directory'; exit 1; }
fi
# Drain writers before applying PostgreSQL configuration or schema changes.
compose stop -t 60 bot api
compose up -d --wait postgres
if [[ "$mode" == bootstrap ]]; then
  compose exec -T --user postgres postgres pgbackrest --stanza=ion stanza-create
  # check validates archiving to every configured repository; it has no --repo option.
  compose exec -T --user postgres postgres pgbackrest --stanza=ion check
  for repo in 1 2; do
    compose exec -T --user postgres postgres pgbackrest --stanza=ion --repo="$repo" --type=full backup
  done
fi
# A failure deliberately leaves writers stopped; migrations are not automatically reverted.
compose run --rm migrate
compose up -d --wait --wait-timeout 240 api bot
curl --fail --silent --show-error http://127.0.0.1:3000/ready
if [[ -f "$config/images.env" ]]; then cp "$config/images.env" "$config/images.previous.env"; fi
mv "$next" "$config/images.env"
echo 'Deployment ready; database migrations are not automatically reverted.'
