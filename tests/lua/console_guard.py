# Pty interaction for the guarded-session console test.
# Usage: python3 console_guard.py spec.json
# spec: {"runner": path, "root": dir, "timeout": seconds}
# The runner launches the subject endpoint under guarded_session.
# Emits one JSON line with the observation transcript; exits 0 only if every
# check passed.
import fcntl
import json
import os
import pty
import select
import signal
import subprocess
import sys
import termios
import time


def fail(observations, message):
    observations.append("FAIL: " + message)
    sys.stdout.write(json.dumps({"ok": False, "observations": observations}) + "\n")
    sys.exit(1)


def main():
    with open(sys.argv[1], encoding="utf-8") as handle:
        spec = json.load(handle)
    root = spec["root"]
    deadline = float(spec.get("timeout", 15))
    observations = []

    def wait_file(name):
        end = time.monotonic() + 5
        while not os.path.exists(os.path.join(root, name)):
            if child.poll() is not None or time.monotonic() > end:
                fail(observations, "guard did not reach %s; exit=%s"
                     % (name, child.poll()))
            time.sleep(0.02)
        observations.append("reached " + name)

    master, slave = pty.openpty()
    original = termios.tcgetattr(slave)

    def controlling_terminal():
        os.setsid()
        fcntl.ioctl(0, termios.TIOCSCTTY, 0)

    child = subprocess.Popen([sys.executable, spec["runner"]],
                             stdin=slave, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE,
                             preexec_fn=controlling_terminal)
    try:
        wait_file("ready")
        mode = termios.tcgetattr(slave)
        observations.append("isig=%s echo=%s" % (
            bool(mode[3] & (termios.ISIG | termios.ECHO)), mode[3]))
        if mode[3] & (termios.ISIG | termios.ECHO):
            fail(observations, "console left ISIG or ECHO set")
        os.write(master, b"\x1a\x03echo SHOULD_NOT_REACH_SHELL\npartial")
        os.kill(child.pid, signal.SIGTSTP)
        time.sleep(0.1)
        if child.poll() is not None:
            fail(observations, "child exited on SIGTSTP")
        observations.append("survived SIGTSTP")
        with open("/proc/%d/status" % child.pid, encoding="utf-8") as handle:
            status = handle.read()
        if "State:\tT" in status:
            fail(observations, "child stopped by SIGTSTP")
        observations.append("not stopped")
        open(os.path.join(root, "exit"), "w").close()
        wait_file("cleanup")
        if child.poll() is not None:
            fail(observations, "child exited before graphics stopped")
        observations.append("waited for graphics")
        if termios.tcgetattr(slave)[3] & termios.ISIG:
            fail(observations, "ISIG returned early")
        observations.append("isig still clear")
        open(os.path.join(root, "stopped"), "w").close()
        try:
            stdout, stderr = child.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            fail(observations, "child did not exit")
        if child.returncode != 23:
            fail(observations, "exit=%r out=%r err=%r"
                 % (child.returncode, stdout[-200:], stderr[-200:]))
        observations.append("exit 23")
        if termios.tcgetattr(slave) != original:
            fail(observations, "termios not restored")
        observations.append("termios restored")
        os.set_blocking(slave, False)
        try:
            os.read(slave, 4096)
            fail(observations, "queued input reached the shell")
        except BlockingIOError:
            observations.append("no queued input")
    finally:
        open(os.path.join(root, "exit"), "w").close()
        open(os.path.join(root, "stopped"), "w").close()
        if child.poll() is None:
            child.kill()
        child.communicate(timeout=5)
        os.close(master)
        os.close(slave)
    sys.stdout.write(json.dumps({"ok": True, "observations": observations}) + "\n")


main()
