#!/usr/bin/env bash
# Ubuntu 24.04, run once as root. No app or cloud credentials in this script.
set -euo pipefail
test "$(id -u)" = 0
. /etc/os-release
test "$ID" = ubuntu && test "$VERSION_ID" = 24.04
apt-get update
apt-get install -y docker.io docker-compose-v2 curl ca-certificates cron jq logrotate
systemctl enable --now docker cron
install -d -m 700 /etc/ion-gift-card
install -d -m 750 -g 999 /etc/pgbackrest
install -d -m 700 -o 999 -g 999 /var/lib/ion-gift-card/postgres
install -d -m 750 -o 999 -g 999 /var/lib/ion-gift-card/pgbackrest-spool /var/log/ion-gift-card/pgbackrest
install -d -m 755 /opt/ion-gift-card/releases
install -m 644 /opt/ion-gift-card/current/deploy/backup.cron /etc/cron.d/ion-gift-card
install -m 644 /opt/ion-gift-card/current/deploy/monitor.service /etc/systemd/system/ion-monitor.service
install -m 644 /opt/ion-gift-card/current/deploy/monitor.timer /etc/systemd/system/ion-monitor.timer
install -m 644 /opt/ion-gift-card/current/deploy/pgbackrest.logrotate /etc/logrotate.d/ion-pgbackrest
systemctl daemon-reload
# Enable the timer after the first successful deployment and full backup.
echo 'Install secret files before running deploy.sh bootstrap. PostgreSQL and API have no public listeners.'
