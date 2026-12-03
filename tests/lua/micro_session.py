# Staged pty driver for interactive micro sessions.
# Usage: python3 micro_session.py spec.json
# spec: {"argv": [...], "env": {...}, "timeout": seconds,
#        "steps": [{"expect_b64": ..., "send_b64": ...}]}
# Waits for each expect string, sends the reply, then waits for exit.
# Prints one JSON line: {"code": ..., "output_b64": ...}.
import base64
import fcntl
import json
import os
import pty
import select
import struct
import subprocess
import sys
import termios
import time


def main():
    with open(sys.argv[1], encoding="utf-8") as handle:
        spec = json.load(handle)
    env = dict(os.environ)
    env.update(spec.get("env", {}))
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 12, 60, 0, 0))

    def session():
        os.setsid()
        fcntl.ioctl(0, termios.TIOCSCTTY, 0)

    process = subprocess.Popen(spec["argv"], stdin=slave, stdout=slave,
                               stderr=slave, env=env, close_fds=True,
                               preexec_fn=session)
    os.close(slave)
    out = b""
    deadline = time.monotonic() + float(spec.get("timeout", 10))
    steps = [(base64.b64decode(s["expect_b64"]),
              base64.b64decode(s.get("send_b64", "")),
              bool(s.get("clear", True)))
             for s in spec.get("steps", [])]
    try:
        while time.monotonic() < deadline and process.poll() is None:
            if steps and steps[0][0] in out:
                _, send, clear = steps.pop(0)
                if clear:
                    out = b""
                if send:
                    os.write(master, send)
                continue
            if select.select([master], [], [], 0.1)[0]:
                try:
                    chunk = os.read(master, 65536)
                except OSError:
                    break
                if not chunk:
                    break
                out += chunk
        if process.poll() is None:
            process.terminate()
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=2)
    finally:
        os.close(master)
    sys.stdout.write(json.dumps({"code": process.returncode,
                                 "output_b64": base64.b64encode(out).decode()}))
    sys.stdout.write("\n")


main()
