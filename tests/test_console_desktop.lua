--- Console identity, duplicate-session refusal and PATH-first dispatch.
local H = require("harness")
local P = require("pydriver")

local ROOT = H.ROOT
local SOURCE = ROOT .. "/src/desktop/session"

local T = H.suite("test_console_desktop")

local PRE = [==[
import importlib.util, json, os, sys
from pathlib import Path
from unittest.mock import Mock, patch
spec = importlib.util.spec_from_file_location("console_desktop", "SOURCEDIR/console.py")
console = importlib.util.module_from_spec(spec)
spec.loader.exec_module(console)
prog = json.loads(sys.stdin.read() or "{}")
if isinstance(prog, list):
    prog = {}
]==]
PRE = (function() local s = PRE:gsub("SOURCEDIR", SOURCE) return s end)()

local function ev(body, args)
  return P.eval(PRE .. body, { cwd = ROOT, input = H.json_encode(args or {}) })
end

local function session(changes)
  local values = { Active = "yes", Remote = "no", Type = "tty", Class = "user",
    User = "1000", VTNr = "1", Seat = "seat0", Id = "7" }
  if changes then for k, v in pairs(changes) do values[k] = v end end
  local lines = {}
  for _, k in ipairs({ "Active", "Remote", "Type", "Class", "User", "VTNr", "Seat", "Id" }) do
    lines[#lines + 1] = k .. "=" .. values[k]
  end
  return table.concat(lines, "\n")
end

local function check(args)
  args = args or {}
  return ev([==[
s = prog.get("session")
u = prog.get("units", "[]")
tty = prog.get("tty", "/dev/tty1")
uid = prog.get("uid", 1000)
foreground = prog.get("foreground", True)
compositor_running = prog.get("compositor_running", False)
with patch.object(console, "query", side_effect=[s, u]) as command:
    try:
        env = console.session_environment(
            tty, uid, foreground, command,
            compositor_probe=(lambda _uid: compositor_running))
        emit({"ok": True, "env": env})
    except ValueError as error:
        emit({"ok": False, "error": "ValueError", "message": str(error)})
    except KeyError as error:
        emit({"ok": False, "error": "KeyError", "message": str(error)})
]==], { session = args.session or session(), units = args.units or "[]",
    tty = args.tty, uid = args.uid,
    foreground = args.foreground == nil and true or args.foreground,
    compositor_running = args.compositor_running or false })
end

T("foreground text login supplies actual identity", function()
  local r = check()
  H.eq(r.ok, true, r.message)
  H.eq(r.env, { XDG_SESSION_ID = "7", XDG_SEAT = "seat0",
    XDG_VTNR = "1", XDG_SESSION_TYPE = "tty" })
  r = check({ session = session({ VTNr = "3" }), tty = "/dev/tty3" })
  H.eq(r.ok, true, r.message)
  H.eq(r.env.XDG_VTNR, "3")
end)

T("remote graphical foreign inactive and wrong vt sessions are refused", function()
  for _, changes in ipairs({ { Remote = "yes" }, { Type = "wayland" },
    { User = "1001" }, { Active = "no" }, { VTNr = "2" }, { Seat = "" },
    { Id = "" }, { Class = "greeter" } }) do
    local r = check({ session = session(changes) })
    H.eq(r.ok, false, H.fmt(changes))
    H.eq(r.error, "ValueError", H.fmt(changes))
  end
end)

T("ssh root and background invocations are refused before bus queries", function()
  local cases = {
    { tty = "/dev/pts/0" }, { uid = 0 }, { foreground = false },
  }
  for i, c in ipairs(cases) do
    local r = check(c)
    H.eq(r.ok, false, "case " .. i)
    H.eq(r.error, "ValueError", "case " .. i)
  end
end)

T("active and stopping sessions are refused without waiting", function()
  for _, state in ipairs({ "active", "activating", "deactivating", "reloading" }) do
    local r = check({ units = H.json_encode({ { active = state } }) })
    H.eq(r.ok, false, state)
    H.eq(r.error, "ValueError", state)
  end
  local r = check({ compositor_running = true })
  H.eq(r.ok, false)
  H.eq(r.error, "ValueError")
  r = check({ units = '[{"active":"inactive"},{"active":"failed"}]' })
  H.eq(r.ok, true, r.message)
end)

T("compositor running and desktop busy inspect both compositors", function()
  local r = ev([==[
import subprocess as _sp
from unittest.mock import patch
out = []
seqs = [[(0, b"")], [(1, b""), (0, b"")], [(1, b""), (1, b"")]]
for seq in seqs:
    results = [_sp.CompletedProcess([], code, out) for code, out in seq]
    with patch.object(console.subprocess, "run", side_effect=results) as run:
        out.append({"result": console.compositor_running(1000),
                    "calls": [[str(x) for x in c.args[0]] for c in run.call_args_list]})
with patch.object(console.subprocess, "run",
                   return_value=_sp.CompletedProcess([], 2, b"")):
    try:
        console.compositor_running(1000)
        out.append({"raised": None})
    except ValueError:
        out.append({"raised": "ValueError"})
with patch.object(console, "query", return_value='[{"active":"inactive"}]'), \
     patch.object(console, "compositor_running", side_effect=[True, False]):
    busy = [console.desktop_busy(), console.desktop_busy()]
emit({"out": out, "busy": busy})
]==])
  H.eq(r.out[1].result, true)
  H.eq(r.out[2].result, true)
  H.eq(r.out[3].result, false)
  H.eq(r.out[1].calls[1], { "/usr/bin/pgrep", "-u", "1000", "-x", "Hyprland" })
  H.eq(r.out[2].calls[2], { "/usr/bin/pgrep", "-u", "1000", "-x", "tam-pane" })
  H.eq(r.out[4].raised, "ValueError")
  H.eq(r.busy, { true, false })
end)

T("unknown bus state is not permission to start", function()
  for _, units in ipairs({ "invalid", "{}", "[{}]" }) do
    local r = check({ units = units })
    H.eq(r.ok, false, units)
    H.ok(r.error == "ValueError" or r.error == "KeyError", units)
  end
  local r = ev([==[
import subprocess as _sp
with patch.object(console, "query", side_effect=_sp.TimeoutExpired("loginctl", 3)):
    try:
        console.session_environment("/dev/tty1", 1000, True, console.query)
        emit({"raised": None})
    except _sp.TimeoutExpired:
        emit({"raised": "TimeoutExpired"})
]==])
  H.eq(r.raised, "TimeoutExpired")
end)

T("dispatch clears stale graphics and selects target session", function()
  local tmp = H.tmpdir("console home ")
  local pane = tmp .. "/tam-pane-session"
  H.write(pane, "")
  H.chmod("755", pane)
  local identity = check().env
  local out = ev([==[
import os as _os, sys
bindir = prog["bindir"]
identity = prog["identity"]
saved_argv = list(sys.argv)
saved_environ = dict(_os.environ)
try:
    results = []
    for args in ([], ["tam-pane"], ["pane"]):
        sys.argv = ["console.py", bindir] + args
        with patch.object(console.os, "ttyname", return_value="/dev/tty1"), \
             patch.object(console.os, "isatty", return_value=True), \
             patch.object(console.os, "tcgetpgrp", return_value=os.getpgrp()), \
             patch.object(console, "session_environment", return_value=identity), \
             patch.dict(os.environ, {"PATH": prog["empty"],
                                     "WAYLAND_DISPLAY": "stale",
                                     "TAM_PANE_SOCKET": "/tmp/stale.sock",
                                     "TAM_PANE_BIN": "/home/user/.local/bin/tam-pane",
                                     "XDG_SESSION_ID": "stale"}), \
             patch.object(console, "guarded_session", return_value=23) as execute:
            code = console.main()
            path, env = execute.call_args.args
            results.append({"code": code, "path": str(path), "env": env,
                            "keep_bin": env.get("TAM_PANE_BIN"),
                            "sid": env.get("XDG_SESSION_ID"),
                            "fresh_wl": "WAYLAND_DISPLAY" in env,
                            "fresh_sock": "TAM_PANE_SOCKET" in env})
    bad = []
    for args in (["hyprland"], ["sway"], ["pane", "extra"]):
        sys.argv = ["console.py", bindir] + args
        try:
            console.main()
            bad.append(False)
        except ValueError:
            bad.append(True)
    emit({"results": results, "bad": bad})
finally:
    sys.argv = saved_argv
    _os.environ.clear()
    _os.environ.update(saved_environ)
]==], { bindir = tmp, identity = identity, empty = H.tmpdir("console path ") })
  for _, r in ipairs(out.results) do
    H.eq(r.code, 23)
    H.eq(r.path, pane)
    H.eq(r.keep_bin, "/home/user/.local/bin/tam-pane")
    H.eq(r.sid, "7")
    H.eq(r.fresh_wl, false)
    H.eq(r.fresh_sock, false)
  end
  H.eq(out.bad, { true, true, true })
end)

T("a session launcher on PATH wins over the installed one", function()
  local installed = H.tmpdir("console installed ")
  H.write(installed .. "/tam-pane-session", "")
  H.chmod("755", installed .. "/tam-pane-session")
  local plain = H.tmpdir("console plain ")
  H.write(plain .. "/tam-pane-session", "")
  H.chmod("644", plain .. "/tam-pane-session")
  local dev = H.tmpdir("console dev ")
  H.write(dev .. "/tam-pane-session", "")
  H.chmod("755", dev .. "/tam-pane-session")
  local cwd = H.tmpdir("console cwd ")
  H.write(cwd .. "/tam-pane-session", "")
  H.chmod("755", cwd .. "/tam-pane-session")
  local out = ev([==[
import os as _os
here = _os.getcwd()
_os.chdir(prog["cwd"])
try:
    sep = _os.pathsep
    emit({
        # Relative entries and non-executable files are skipped.
        "dev": str(console.resolve_endpoint(prog["installed"], [],
            sep.join(["", ".", "bin", prog["plain"], prog["dev"]]))),
        "pane": str(console.resolve_endpoint(prog["installed"], ["pane"], prog["dev"])),
        "installed": str(console.resolve_endpoint(prog["installed"], [], sep.join([".", prog["plain"]]))),
        "unset": str(console.resolve_endpoint(prog["installed"], [], "")),
    })
finally:
    _os.chdir(here)
]==], { installed = installed, plain = plain, dev = dev, cwd = cwd })
  H.eq(out.dev, dev .. "/tam-pane-session")
  H.eq(out.pane, dev .. "/tam-pane-session")
  H.eq(out.installed, installed .. "/tam-pane-session")
  H.eq(out.unset, installed .. "/tam-pane-session")
end)

T("help does not require a tty or start anything", function()
  local r = H.run({ "python3", "-I", SOURCE .. "/console.py", "/missing", "--help" },
    { timeout = 10 })
  H.eq(r.code, 0)
  H.contains(r.out, "Usage: tam-desktop [tam-pane]")
  H.contains(r.out, "Start the default desktop (tam-pane)")
  H.contains(r.out, "tam-desktop tam-pane")
  H.not_contains(r.out, "tam-desktop hyprland")
end)

T("console is held through desktop exit and unknown cleanup", function()
  local tmp = H.tmpdir("console guard ")
  local root = tmp
  local endpoint = root .. "/desktop"
  H.write(endpoint, "#!/usr/bin/env python3\n"
    .. "import pathlib,time\n"
    .. "root=pathlib.Path(" .. H.json_encode(root) .. ")\n"
    .. '(root / "ready").touch()\n'
    .. "deadline=time.monotonic()+10\n"
    .. 'while not (root / "exit").exists() and time.monotonic()<deadline: time.sleep(.02)\n'
    .. "raise SystemExit(23)\n")
  H.chmod("755", endpoint)
  local runner = root .. "/runner.py"
  H.write(runner, "import importlib.util,os,pathlib\n"
    .. "spec=importlib.util.spec_from_file_location('console', "
    .. H.json_encode(SOURCE .. "/console.py") .. ")\n"
    .. "console=importlib.util.module_from_spec(spec)\nspec.loader.exec_module(console)\n"
    .. "root=pathlib.Path(" .. H.json_encode(root) .. ")\n"
    .. "def probe():\n"
    .. '    (root / "cleanup").touch()\n'
    .. '    if not (root / "stopped").exists(): raise OSError("bus unavailable")\n'
    .. "    return False\n"
    .. "raise SystemExit(console.guarded_session(pathlib.Path("
    .. H.json_encode(root .. "/desktop") .. "), dict(os.environ), probe))\n")
  H.write(root .. "/guard-spec.json",
    H.json_encode({ runner = runner, root = root, timeout = 15 }))
  local r = H.run({ "python3", "-I", ROOT .. "/tests/lua/console_guard.py",
    root .. "/guard-spec.json" }, { timeout = 30 })
  H.eq(r.code, 0, r.err .. r.out)
end)

T("failed exec restores console and signal handlers", function()
  local out = ev([==[
import os as _os, signal
master, slave = __import__("pty").openpty()
original = console.termios.tcgetattr(slave)
handlers = {s: signal.getsignal(s) for s in (signal.SIGTSTP, signal.SIGTERM)}
ok_attrs = False
ok_handlers = False
try:
    with patch.object(console.termios, "tcgetattr", return_value=original), \
         patch.object(console.termios, "tcsetattr") as setattrs, \
         patch.object(console.subprocess, "Popen", side_effect=FileNotFoundError):
        try:
            console.guarded_session(Path("/missing"), {})
            emit({"raised": None})
        except FileNotFoundError:
            args = setattrs.call_args.args
            ok_attrs = (tuple(args[:2]) == (0, console.termios.TCSAFLUSH)
                        and args[2] == original)
            ok_handlers = (handlers == {s: signal.getsignal(s)
                                        for s in (signal.SIGTSTP, signal.SIGTERM)})
            emit({"raised": "FileNotFoundError",
                  "setattrs_ok": bool(ok_attrs), "handlers_ok": bool(ok_handlers)})
finally:
    try: _os.close(master)
    except OSError: pass
    try: _os.close(slave)
    except OSError: pass
]==])
  H.eq(out.raised, "FileNotFoundError")
  H.eq(out.setattrs_ok, true)
  H.eq(out.handlers_ok, true)
end)

T("external termination stops graphics before releasing console", function()
  local out = ev([==[
import os as _os, signal
from unittest.mock import Mock
master, slave = __import__("pty").openpty()
original = console.termios.tcgetattr(slave)
child = Mock(returncode=-signal.SIGTERM)
def terminate_while_waiting():
    child.wait.side_effect = None
    _os.kill(_os.getpid(), signal.SIGTERM)
child.wait.side_effect = terminate_while_waiting
probe = Mock(side_effect=[True, False])
try:
    with patch.object(console.termios, "tcgetattr", return_value=original), \
         patch.object(console.termios, "tcsetattr"), \
         patch.object(console.subprocess, "Popen", return_value=child), \
         patch.object(console.subprocess, "run") as stop, \
         patch.object(console.time, "sleep"):
        code = console.guarded_session(Path("/desktop"), {}, probe)
    terminate_called = child.terminate.called
    stop_argv = [str(x) for x in stop.call_args.args[0]] if stop.called else None
    stop_kwargs = {k: str(v) for k, v in stop.call_args.kwargs.items()} if stop.called else None
    emit({"code": code, "terminate_called": bool(terminate_called),
          "stop_argv": stop_argv, "stop_kwargs": stop_kwargs,
          "probe_count": probe.call_count})
finally:
    _os.close(master)
    _os.close(slave)
]==])
  H.eq(out.code, 143)
  H.eq(out.terminate_called, true)
  H.eq(out.stop_argv, { "/usr/bin/systemctl", "--user", "stop",
    "tam-pane-session.target", "tam-pane-session.scope" })
  H.eq(out.stop_kwargs, { stdin = "-3", timeout = "10", check = "True" })
  H.eq(out.probe_count, 2)
end)

T("normal exit startup failure and crash wait for graphics to stop", function()
  local out = ev([==[
import os as _os, signal
from unittest.mock import Mock
results = []
for returncode, expected in ((0, 0), (1, 1), (-signal.SIGSEGV, 128 + signal.SIGSEGV)):
    master, slave = __import__("pty").openpty()
    original = console.termios.tcgetattr(slave)
    try:
        child = Mock(returncode=returncode)
        probe = Mock(side_effect=[True, False])
        with patch.object(console.termios, "tcgetattr", return_value=original), \
             patch.object(console.termios, "tcsetattr"), \
             patch.object(console.subprocess, "Popen", return_value=child), \
             patch.object(console.time, "sleep"):
            code = console.guarded_session(Path("/desktop"), {}, probe)
        results.append({"code": code, "expected": expected,
                        "probes": probe.call_count})
    finally:
        _os.close(master)
        _os.close(slave)
emit({"results": results})
]==])
  for _, r in ipairs(out.results) do
    H.eq(r.code, r.expected, H.fmt(r))
    H.eq(r.probes, 2, H.fmt(r))
  end
end)

T("public help needs no native providers or installed session tree", function()
  local r = H.run({ "/bin/sh", SOURCE .. "/desktop", "--help" },
    { env = { PATH = "/nonexistent" }, timeout = 10 })
  H.eq(r.code, 0, r.err)
  H.contains(r.out, "Usage: tam-desktop [tam-pane]")
  H.contains(r.out, "Start the default desktop (tam-pane)")
  H.contains(r.out, "tam-desktop tam-pane")
  H.not_contains(r.out, "tam-desktop hyprland")
end)
