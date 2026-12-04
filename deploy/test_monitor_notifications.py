import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('monitor_notify', Path(__file__).with_name('monitor-and-notify.py'))
monitor = importlib.util.module_from_spec(spec)
spec.loader.exec_module(monitor)


class OperatorNotificationsTest(unittest.TestCase):
    def test_database_outage_keeps_cached_operators_and_can_send(self):
        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory) / 'recipients.json'
            monitor.refresh_recipients(cache, lambda: ['123'])
            self.assertEqual(cache.stat().st_mode & 0o777, 0o600)

            def unavailable():
                raise subprocess.TimeoutExpired('database', 10)

            recipients, source = monitor.refresh_recipients(cache, unavailable)
            sent = []
            stats = monitor.deliver({'ok': False}, recipients, {}, lambda recipient, text: sent.append(recipient), now=100)
            self.assertEqual((recipients, source, sent, stats['sent']), (['123'], 'cache', ['123'], 1))

    def test_successful_empty_database_result_revokes_old_recipients(self):
        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory) / 'recipients.json'
            monitor.refresh_recipients(cache, lambda: ['123'])
            recipients, source = monitor.refresh_recipients(cache, lambda: [])
            self.assertEqual((recipients, source, json.loads(cache.read_text())), ([], 'database', []))

    def test_outage_is_deduplicated_and_recovery_sent_once(self):
        state, sent = {}, []
        send = lambda recipient, text: sent.append(text)
        monitor.deliver({'ok': True}, ['123'], state, send, now=90)
        monitor.deliver({'ok': False}, ['123'], state, send, now=100)
        monitor.deliver({'ok': False}, ['123'], state, send, now=400)
        self.assertEqual(len(sent), 1)
        monitor.deliver({'ok': True}, ['123'], state, send, now=500)
        monitor.deliver({'ok': True}, ['123'], state, send, now=800)
        self.assertEqual(len(sent), 2)

    def test_failed_recipient_retries_without_spamming_successful_recipient(self):
        state, sent = {}, []

        def first_send(recipient, text):
            if recipient == '456':
                raise RuntimeError('disposable test failure')
            sent.append(recipient)

        self.assertEqual(monitor.deliver({'ok': False}, ['123', '456'], state, first_send, now=100),
                         {'sent': 1, 'failed': 1})
        monitor.deliver({'ok': False}, ['123', '456'], state, lambda recipient, text: sent.append(recipient), now=400)
        self.assertEqual(sent, ['123', '456'])


if __name__ == '__main__':
    unittest.main()
