# Capture a pty transcript for commands that need a terminal.
# Usage: python3 pty_capture.py spec.json
# spec: {"argv": [...], "env": {...}, "timeout": seconds}
# Prints one JSON line: {"code": ..., "output_b64": ...}.
import base64
import json
import os
import pty
import select
import subprocess
import sys
import time


def main():
    with open(sys.argv[1], encoding="utf-8") as handle:
        spec = json.load(handle)
    env = dict(os.environ)
    env.update(spec.get("env", {}))
    master, slave = pty.openpty()
    process = subprocess.Popen(spec["argv"], stdin=slave, stdout=slave,
                               stderr=slave, env=env, close_fds=True)
    os.close(slave)
    out = b""
    deadline = time.monotonic() + float(spec.get("timeout", 10))
    while time.monotonic() < deadline:
        if process.poll() is not None:
            try:
                while True:
                    chunk = os.read(master, 65536)
                    if not chunk:
                        break
                    out += chunk
            except OSError:
                break
            break
        ready, _, _ = select.select([master], [], [], 0.1)
        if ready:
            try:
                chunk = os.read(master, 65536)
            except OSError:
                break
            if not chunk:
                break
            out += chunk
            if len(out) > 4_000_000:
                break
    if process.poll() is None:
        process.kill()
    code = process.wait(timeout=5)
    os.close(master)
    sys.stdout.write(json.dumps({"code": code,
                                 "output_b64": base64.b64encode(out).decode()}))
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
