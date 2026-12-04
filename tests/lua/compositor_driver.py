# Data-driven bridge for the compositor facade tests.
# stdin: {"op": ..., ...}. Prints {"ok": ...} or {"error": ..., "message": ...}.
import json
import os
import subprocess
import sys

sys.path.insert(0, os.environ.get("COMPOSITOR_HOST_DIR", ""))
import compositor_commands as commands
import compositor_backend as backend


def to_arg(v):
    if isinstance(v, dict) and set(v) == {"__tuple__"}:
        return tuple(to_arg(x) for x in v["__tuple__"])
    if isinstance(v, list):
        return [to_arg(x) for x in v]
    return v


def from_value(v):
    if isinstance(v, tuple):
        return [from_value(x) for x in v]
    if isinstance(v, list):
        return [from_value(x) for x in v]
    if isinstance(v, dict):
        return {k: from_value(x) for k, x in v.items()}
    return v


def emit(value):
    sys.stdout.write("__EMIT__" + json.dumps(value) + "\n")
    sys.stdout.flush()


def do_call(spec):
    module = commands if spec.get("module", "commands") == "commands" else backend
    fn = getattr(module, spec["fn"])
    args = [to_arg(a) for a in spec.get("args", [])]
    kwargs = {k: to_arg(v) for k, v in spec.get("kwargs", {}).items()}
    try:
        emit({"ok": from_value(fn(*args, **kwargs))})
    except Exception as error:
        emit({"error": type(error).__name__, "message": str(error)})


def do_const(spec):
    emit({name: getattr(commands, name) for name in spec["names"]})


def do_backend_run(spec):
    responses = spec.get("responses", [])
    calls = []

    def fake_run(argv, **kwargs):
        calls.append({"args": [list(argv) if isinstance(argv, list) else argv],
                      "env": dict(kwargs.get("env", {})),
                      "timeout": kwargs.get("timeout"),
                      "kwargs": sorted(kwargs)})
        if len(responses) == 1:
            item = responses[0]
        elif calls and len(calls) <= len(responses):
            item = responses[len(calls) - 1]
        else:
            item = {"returncode": 0, "stdout": "", "stderr": ""}
        if "raise" in item:
            if item["raise"] == "TimeoutExpired":
                raise subprocess.TimeoutExpired(*item.get("args", ["cmd", 1]))
            raise RuntimeError("unknown raise " + item["raise"])
        out = item.get("stdout", "")
        err = item.get("stderr", "")
        return subprocess.CompletedProcess(argv, item.get("returncode", 0), out, err)

    action = spec["action"]
    payload = to_arg(spec.get("payload"))
    kwargs = {}
    if "timeout" in spec and spec["timeout"] is not None:
        kwargs["timeout"] = spec["timeout"]
    saved = dict(os.environ)
    try:
        os.environ.clear()
        os.environ.update(spec.get("env", {}))
        real_run = backend.subprocess.run
        backend.subprocess.run = fake_run
        try:
            result = backend.run(action, payload, **kwargs)
        finally:
            backend.subprocess.run = real_run
        emit({"ok": True,
              "result": {"args": list(result.args),
                         "returncode": result.returncode,
                         "stdout": result.stdout if isinstance(result.stdout, str)
                         else result.stdout.decode(),
                         "stderr": result.stderr if isinstance(result.stderr, str)
                         else (result.stderr or b"").decode()},
              "calls": calls})
    except Exception as error:
        emit({"error": type(error).__name__, "message": str(error), "calls": calls})
    finally:
        os.environ.clear()
        os.environ.update(saved)


def main():
    spec = json.load(sys.stdin)
    os.environ.pop("COMPOSITOR_HOST_DIR", None)
    op = spec["op"]
    if op == "call":
        do_call(spec)
    elif op == "const":
        do_const(spec)
    elif op == "argv_for":
        try:
            emit({"ok": from_value(backend.argv_for(spec["action"], to_arg(spec.get("payload"))))})
        except Exception as error:
            emit({"error": type(error).__name__, "message": str(error)})
    elif op == "backend_run":
        do_backend_run(spec)
    else:
        emit({"error": "ValueError", "message": "unknown op " + op})


main()
