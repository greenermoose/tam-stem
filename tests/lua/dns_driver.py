# Data-driven bridge for the DNS recovery tests.
# stdin: {"op": ..., ...}. Daemon state travels as JSON; the module under
# test runs in-process. Prints one __EMIT__ JSON line.
import copy
import importlib.util
import json
import os
import sys
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "dns_recovery", os.environ["DNS_RECOVERY_SOURCE"])
r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)


class Daemon:
    def __init__(self, state):
        self.state = copy.deepcopy(state)

    def profiles(self):
        return copy.deepcopy(self.state["connections"])

    def profile(self, uuid):
        return copy.deepcopy(self.state["connections"].get(uuid))

    def units(self):
        return dict(self.state["services"])

    def modify(self, uuid, fields):
        if self.state.get("fail_modify"):
            import subprocess
            raise subprocess.CalledProcessError(1, ["nmcli", "connection", "modify"])
        self.state["connections"][uuid]["fields"] = dict(fields)

    def reload(self, units):
        self.state["services"] = dict(units)


def emit(value):
    sys.stdout.write("__EMIT__" + json.dumps(value, default=str) + "\n")
    sys.stdout.flush()


def main():
    prog = json.load(sys.stdin)
    op = prog["op"]
    daemon = Daemon(prog.get("daemon", {"connections": {}, "services": {}}))
    uid = prog.get("uid", 1000)
    try:
        if op == "consts":
            emit({"units": r.UNITS})
        elif op == "preserve":
            journal = r.preserve(Path(prog["base"]),
                                 [Path(p) for p in prog["files"]],
                                 daemon, uid)
            emit({"ok": True, "journal": str(journal), "daemon": daemon.state})
        elif op == "restore":
            result = r.restore(Path(prog["journal"]), Path(prog["base"]),
                               [Path(p) for p in prog["files"]], daemon, uid)
            emit({"ok": True, "result": result, "daemon": daemon.state})
        elif op == "observe":
            emit({"ok": True, "state": r.observe([Path(p) for p in prog["files"]],
                                                 daemon, uid)})
        elif op == "digest_state":
            emit({"digest": r.digest(r.encoded(prog["state"]))})
        elif op == "save":
            r.save(Path(prog["path"]), prog["doc"])
            emit({"ok": True})
        elif op == "restore_race":
            import base64 as _b64
            journal = Path(prog["journal"])
            real_save = r.save

            def hooked(path, value):
                real_save(path, value)
                if Path(path) == journal / "restore.json":
                    racy = prog["racy"]
                    Path(racy["path"]).write_bytes(_b64.b64decode(racy["bytes_b64"]))

            r.save = hooked
            try:
                result = r.restore(journal, Path(prog["base"]),
                                   [Path(p) for p in prog["files"]],
                                   daemon, uid)
                emit({"ok": True, "result": result, "daemon": daemon.state})
            except Exception as error:
                emit({"ok": False, "error": type(error).__name__,
                      "message": str(error), "daemon": daemon.state})
            finally:
                r.save = real_save
        else:
            emit({"ok": False, "error": "ValueError",
                  "message": "unknown op " + op})
    except Exception as error:
        emit({"ok": False, "error": type(error).__name__,
              "message": str(error), "daemon": daemon.state})


main()
