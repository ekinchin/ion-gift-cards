#!/usr/bin/env python3
"""Host-side monitoring; cached active operators remain reachable during DB failure."""
import http.client
import ipaddress
import json
import os
from pathlib import Path
import re
import socket
import ssl
import subprocess
import tempfile
import time

RELEASE = Path('/opt/ion-gift-card/current')
CACHE = Path('/var/lib/ion-gift-card/alerts')
REMINDER_SECONDS = 6 * 60 * 60


def load_json(path, default):
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return default


def save_json(path, value):
    fd, temporary = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as stream:
            json.dump(value, stream)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def validate_recipients(value):
    if not isinstance(value, list) or not all(
        isinstance(item, str) and re.fullmatch(r'[1-9][0-9]{0,18}', item) for item in value
    ):
        raise ValueError('Invalid operator recipients')
    return sorted(set(value))


def fetch_operators():
    query = ("SELECT coalesce(json_agg(telegram_id::text ORDER BY telegram_id), '[]'::json) "
             "FROM operators WHERE is_active IS TRUE")
    result = subprocess.run(
        ['docker', 'compose', '--env-file', '/etc/ion-gift-card/images.env',
         '-f', 'deploy/compose.yaml', 'exec', '-T', '--user', 'postgres', 'postgres',
         'psql', '-d', 'ion_gift_card', '-At', '-v', 'ON_ERROR_STOP=1', '-c', query],
        cwd=RELEASE, capture_output=True, text=True, timeout=10, check=True,
    )
    return json.loads(result.stdout)


def refresh_recipients(path, fetch=fetch_operators):
    try:
        recipients = validate_recipients(fetch())
    except (subprocess.SubprocessError, OSError, ValueError):
        return validate_recipients(load_json(path, [])), 'cache'
    # A successful empty result revokes all old recipients, rather than retaining them.
    save_json(path, recipients)
    return recipients, 'database'


def send_telegram(chat_id, text):
    token = None
    for line in Path('/etc/ion-gift-card/bot.env').read_text().splitlines():
        if line.startswith('TELEGRAM_BOT_TOKEN='):
            token = line.partition('=')[2].strip().strip('"\'')
    if not token:
        raise ValueError('Missing Telegram token')
    route_path = Path('/etc/ion-gift-card/telegram-route.yaml')
    route = None
    if route_path.exists():
        match = re.search(r'api\.telegram\.org:([0-9.]+)', route_path.read_text())
        if match:
            route = str(ipaddress.IPv4Address(match.group(1)))

    class TelegramConnection(http.client.HTTPSConnection):
        def connect(self):
            raw = socket.create_connection((route or self.host, self.port), self.timeout)
            self.sock = self._context.wrap_socket(raw, server_hostname=self.host)

    connection = TelegramConnection('api.telegram.org', timeout=8, context=ssl.create_default_context())
    try:
        body = json.dumps({'chat_id': chat_id, 'text': text})
        connection.request('POST', '/bot' + token + '/sendMessage', body,
                           {'Content-Type': 'application/json'})
        response = connection.getresponse()
        payload = json.loads(response.read(65536))
        if response.status != 200 or payload.get('ok') is not True:
            raise RuntimeError('Telegram delivery failed')
    finally:
        connection.close()


def deliver(snapshot, recipients, state, send=send_telegram, now=None):
    now = int(time.time()) if now is None else now
    healthy = snapshot.get('ok') is True
    deliveries = state.setdefault('deliveries', {})
    if not healthy and state.get('healthy', True):
        state['incident'] = now
    incident = state.setdefault('incident', now)
    state['healthy'] = healthy
    stats = {'sent': 0, 'failed': 0}
    deadline = time.monotonic() + 60
    for index, recipient in enumerate(recipients):
        if time.monotonic() >= deadline:
            stats['failed'] += len(recipients) - index
            break
        previous = deliveries.get(recipient, {})
        if healthy:
            due = previous.get('kind') == 'failure'
            text = 'Ion Gift Card: работа сервисов и резервное копирование восстановлены.'
            kind = 'recovery'
        else:
            kind = 'failure'
            due = (previous.get('incident') != incident or previous.get('kind') != kind
                   or now - previous.get('at', 0) >= REMINDER_SECONDS)
            text = ('Ion Gift Card: проверка инфраструктуры обнаружила сбой. '
                    'Проверьте доступность API, бота, PostgreSQL, диск и оба S3. '
                    'Подробности: journalctl -u ion-monitor.service. '
                    'Уведомление повторяется раз в 6 часов до восстановления.')
        if not due:
            continue
        try:
            send(recipient, text)
        except Exception:
            # Never log exception text: HTTP errors can contain the bot token or chat ID.
            stats['failed'] += 1
        else:
            deliveries[recipient] = {'kind': kind, 'incident': incident, 'at': now}
            stats['sent'] += 1
    # Remove deactivated operators from delivery state after a successful refresh.
    state['deliveries'] = {key: value for key, value in deliveries.items() if key in recipients}
    return stats


def main():
    os.umask(0o077)
    CACHE.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        result = subprocess.run([str(RELEASE / 'deploy/monitor.sh')], cwd=RELEASE,
                                capture_output=True, text=True, timeout=80)
        snapshot = json.loads(result.stdout.splitlines()[-1])
        if result.returncode != 0:
            snapshot['ok'] = False
    except (subprocess.SubprocessError, OSError, ValueError, IndexError):
        snapshot = {'event': 'ion_monitor', 'ok': False, 'error': 'monitor_check_failed'}
    print(json.dumps(snapshot), flush=True)
    recipients, source = refresh_recipients(CACHE / 'recipients.json')
    state = load_json(CACHE / 'delivery-state.json', {})
    stats = deliver(snapshot, recipients, state)
    save_json(CACHE / 'delivery-state.json', state)
    print(json.dumps({'event': 'ion_monitor_notifications', 'recipient_count': len(recipients),
                      'recipient_source': source, **stats}), flush=True)
    return 0 if snapshot.get('ok') is True and stats['failed'] == 0 else 1


if __name__ == '__main__':
    raise SystemExit(main())
