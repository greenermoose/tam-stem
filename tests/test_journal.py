"""Detached journal launcher behavior without session access."""
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
BIN = Path(os.environ.get('TAM_JOURNAL_LAUNCHER_TEST_BIN', ROOT/'src/commands/tam-launch-journal/build/tam-launch-journal'))


class JournalIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # check-all runs desktop tests before per-command make checks. Build
        # this one launcher when testing a fresh checkout, using the normal
        # LIBTAM_PREFIX/pkg-config dependency contract.
        if 'TAM_JOURNAL_LAUNCHER_TEST_BIN' not in os.environ and not BIN.is_file():
            args=['make','-C',str(ROOT/'src/commands/tam-launch-journal'),'all']
            for key in ('LIBTAM_PREFIX','LIBTAM_LIBS'):
                if key in os.environ: args.append(key+'='+os.environ[key])
            result=subprocess.run(args,capture_output=True,text=True,timeout=60)
            if result.returncode:
                raise RuntimeError('Cannot build journal launcher (libtam 0.6 required):\n'+result.stdout+result.stderr)

    def test_launcher_preserves_argv_and_editor_lifetime(self):
        with tempfile.TemporaryDirectory(prefix='journal-launch-') as temp:
            root=Path(temp); bindir=root/'commands with spaces'; bindir.mkdir()
            journal=bindir/'tam-journal'; journal.write_text('#!/bin/sh\nexit 0\n');journal.chmod(0o755)
            launcher=bindir/'tam-launch-tui'
            launcher.write_text('''#!/usr/bin/python3
import json,os,sys,time
from pathlib import Path
Path(os.environ['CAPTURE']).write_text(json.dumps({'args':sys.argv[1:],'pid':os.getpid(),'session':os.getsid(0)}))
time.sleep(20)
''');launcher.chmod(0o755)
            record=root/'record'
            env={'PATH':'/usr/bin','HOME':str(root),'TAMLINUX_BIN':str(bindir),'CAPTURE':str(record)}
            start=time.monotonic()
            result=subprocess.run([str(BIN),'add','--date','2026-11-03'],env=env,capture_output=True,text=True,timeout=4)
            self.assertEqual(result.returncode,0,result.stderr)
            self.assertLess(time.monotonic()-start,4)
            end=time.monotonic()+4
            while not record.exists() and time.monotonic()<end:time.sleep(.01)
            self.assertTrue(record.exists())
            data=json.loads(record.read_text())
            try:
                self.assertEqual(data['args'],['--app-id=org.tamlinux.journal',str(journal),'add','--date','2026-11-03'])
                self.assertEqual(data['pid'],data['session'])
                os.kill(data['pid'],0)
            finally:os.kill(data['pid'],signal.SIGTERM)

    def test_missing_dependency_and_malicious_arguments_fail(self):
        with tempfile.TemporaryDirectory() as home:
            env={'HOME':home,'PATH':'/usr/bin','TAMLINUX_BIN':home}
            result=subprocess.run([str(BIN),'add'],env=env,capture_output=True,text=True,timeout=3)
            self.assertEqual(result.returncode,1)
            for args in [('add','--date','2026-11-11;echo x'),('unknown',),('add','add')]:
                result=subprocess.run([str(BIN),*args],env=env,capture_output=True,text=True,timeout=3)
                self.assertEqual(result.returncode,2)

if __name__ == '__main__':unittest.main()
