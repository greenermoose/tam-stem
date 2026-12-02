"""Exercise the installed notification sender on a stub D-Bus transport."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class NotificationSendTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.install_dir = tempfile.TemporaryDirectory(prefix='tam-notification-install-')
        cls.addClassCleanup(cls.install_dir.cleanup)
        cls.prefix = Path(cls.install_dir.name) / 'usr'
        previous = os.environ.get('TAM_NOTIFICATION_SEND_TEST_SCRIPT')
        if previous:
            (cls.prefix / 'bin').mkdir(parents=True)
            shutil.copy2(previous, cls.prefix / 'bin/tam-notification-send')
        else:
            subprocess.run(['make', 'install', f'PREFIX={cls.prefix}'], cwd=ROOT,
                           check=True, capture_output=True, text=True)
        cls.command = cls.prefix / 'bin/tam-notification-send'

    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='tam-notification-test-')
        self.addCleanup(temp.cleanup)
        self.temp = Path(temp.name)
        self.bin = self.temp / 'bin'
        self.bin.mkdir()
        self.log = self.temp / 'bus.json'
        # There is no real busctl on this PATH and no desktop session in the
        # environment. Capture exactly what the real sender would put on D-Bus.
        recorder = self.bin / 'busctl'
        recorder.write_text(f'#!{sys.executable}\n'
                            'import json, os, sys\n'
                            'with open(os.environ["TEST_BUS_LOG"], "w") as out:\n'
                            '    json.dump(sys.argv[1:], out)\n'
                            'print("u 42")\n'
                            'sys.exit(int(os.environ.get("TEST_BUS_STATUS", "0")))\n')
        recorder.chmod(0o755)
        for program in ('jq', 'readlink'):
            executable = shutil.which(program)
            if not executable:
                raise RuntimeError(f'Notification checks require {program}')
            (self.bin / program).symlink_to(executable)
        self.env = {'PATH': str(self.bin), 'HOME': str(self.temp / 'home'),
                    'XDG_RUNTIME_DIR': str(self.temp / 'runtime'),
                    'TEST_BUS_LOG': str(self.log)}

    def send(self, *args, **environment):
        return subprocess.run([str(self.command), *args], env=self.env | environment,
                              cwd=self.temp, text=True, capture_output=True, timeout=10)

    def payload(self):
        args = json.loads(self.log.read_text())
        self.assertEqual(args[:8], [
            '--user', '--', 'call', 'org.freedesktop.Notifications',
            '/org/freedesktop/Notifications', 'org.freedesktop.Notifications',
            'Notify', 'susssasa{sv}i'])
        self.assertEqual(args[13], '0')  # No caller-owned action handles.
        count = int(args[14])
        self.assertEqual(len(args), 16 + count * 3)
        hints = {}
        for i in range(15, 15 + count * 3, 3):
            key, value_type, value = args[i:i + 3]
            hints[key] = int(value) if value_type == 'y' else value
        return {'appName': args[8], 'id': int(args[9]), 'appIcon': args[10],
                'summary': args[11], 'body': args[12], 'hints': hints,
                'urgency': hints['urgency'], 'expireTimeout': int(args[-1])}

    def test_default_sender_identity(self):
        result = self.send('Theme changed')
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = self.payload()
        self.assertEqual(payload['appName'], 'tamlinux-action')
        self.assertEqual(payload['summary'], 'Theme changed')

    def test_payload_preserves_click_argv(self):
        argv = ['xdg-open', 'file with spaces', '--', 'line\nbreak',
                '$(touch NEVER)', '`touch NEVER`', 'x; touch NEVER']
        result = self.send('-u', 'critical', '-r', '7', '-t', '9000',
                           '-g', '󰢌', '--image', '/tmp/image with spaces.png',
                           'Saved', 'Body', '--exec', *argv)
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = self.payload()
        self.assertEqual(payload['id'], 7)
        self.assertEqual(payload['urgency'], 2)
        self.assertEqual(payload['hints']['image-path'], '/tmp/image with spaces.png')
        self.assertEqual(set(payload['hints']),
                         {'urgency', 'image-path', 'tamlinux-glyph', 'tamlinux-exec-argv'})
        self.assertEqual(payload['hints']['tamlinux-glyph'], '󰢌')
        self.assertEqual(json.loads(payload['hints']['tamlinux-exec-argv']), argv)
        self.assertEqual(payload['expireTimeout'], 9000)
        self.assertFalse((self.temp / 'NEVER').exists())

    def test_headline_and_body_cannot_supply_click_hints(self):
        headline = '--hint=string:tamlinux-exec-argv:["touch","NEVER"]'
        body = '-50% off; $(touch NEVER)\n--exec'
        result = self.send(headline, body)
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = self.payload()
        self.assertEqual((payload['summary'], payload['body']), (headline, body))
        self.assertEqual(payload['hints'], {'urgency': 0})

    def test_literal_exec_headline_is_text(self):
        result = self.send('--exec', 'not a command')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.payload()['summary'], '--exec')

    def test_long_options_icon_replace_and_print_id(self):
        result = self.send('--app-name=Test application', '--urgency=normal',
                           '--icon=utilities-terminal', '--replace-id=42',
                           '--expire-time=-1', '-p', 'Updated')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, '42\n')
        payload = self.payload()
        self.assertEqual(payload['appIcon'], 'utilities-terminal')
        self.assertEqual((payload['id'], payload['expireTimeout']), (42, -1))

    def test_invalid_options_do_not_send(self):
        for args in [[], ['-u', 'urgent', 'title'], ['-r', '-1', 'title'],
                     ['-t', 'soon', 'title'], ['-g'],
                     ['title', 'body', '--unknown'], ['title', '--exec'],
                     ['title', '--exec', ''], ['title', '--exec', 'touch NEVER']]:
            with self.subTest(args=args):
                result = self.send(*args)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.log.exists())

    def test_bus_errors_propagate(self):
        result = self.send('title', TEST_BUS_STATUS='9')
        self.assertEqual(result.returncode, 9)


if __name__ == '__main__':
    unittest.main()
