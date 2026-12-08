"""Start the installed desktop only from an authenticated foreground text VT."""
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import termios
import time


COMPOSITORS = ("Hyprland", "tam-pane")
DEFAULT_SESSION = "tam-pane"
SESSION_ENDPOINTS = {
    "tam-pane": "tam-pane-session",
    "pane": "tam-pane-session",
}
USAGE = "\n".join((
    "Usage: tam-desktop [tam-pane]",
    "Start the installed Tamlinux desktop from your local text login.",
    "  tam-desktop           Start the default desktop (tam-pane)",
    "  tam-desktop tam-pane  Start the tam-pane session (alias: pane)",
))


def query(*args):
    result = subprocess.run(args, capture_output=True, text=True, check=True, timeout=3)
    if len(result.stdout) > 65536:
        raise ValueError("unexpectedly large session status")
    return result.stdout


def compositor_running(uid=None):
    user = str(os.getuid() if uid is None else uid)
    for name in COMPOSITORS:
        result = subprocess.run(["/usr/bin/pgrep", "-u", user, "-x", name],
                                capture_output=True, timeout=3)
        if result.returncode == 0:
            return True
        if result.returncode != 1:
            raise ValueError(f"cannot inspect compositor {name}")
    return False


def path_endpoint(name, search_path):
    """First executable `name` in an absolute PATH directory, or None."""
    for entry in (search_path or "").split(os.pathsep):
        if not os.path.isabs(entry):
            continue
        candidate = Path(entry) / name
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return candidate
    return None


def resolve_endpoint(base, args, search_path=None):
    if not args:
        target = DEFAULT_SESSION
    elif len(args) == 1 and args[0] in SESSION_ENDPOINTS:
        target = args[0]
    else:
        raise ValueError("expected no arguments or 'tam-pane'; use --help")
    name = SESSION_ENDPOINTS[target]
    # PATH first, as tam-pane-session finds tam-pane: a tam-twig build in
    # ~/.local/bin runs the whole session; otherwise the installed one runs.
    # Relative PATH entries are ignored so the working directory never wins.
    found = path_endpoint(name, os.environ.get("PATH", "") if search_path is None else search_path)
    return found or Path(base) / name


def session_environment(tty, uid, foreground, command=query, compositor_probe=compositor_running):
    if uid == 0 or not re.fullmatch(r"/dev/tty[1-9][0-9]*", tty) or not foreground:
        raise ValueError("run tam-desktop as your user from a foreground text console")
    fields = ("Active", "Remote", "Type", "Class", "User", "VTNr", "Seat", "Id")
    output = command("/usr/bin/loginctl", "show-session", "self", "--no-pager",
                     *[f"--property={field}" for field in fields])
    session = dict(line.split("=", 1) for line in output.splitlines() if "=" in line)
    if (session.get("Active") != "yes" or session.get("Remote") != "no"
            or session.get("Type") != "tty" or session.get("Class") not in ("user", "user-early")
            or session.get("User") != str(uid) or session.get("VTNr") != tty[8:]
            or not session.get("Seat") or not session.get("Id")):
        raise ValueError("a local, active text login on this console is required")
    units = json.loads(command(
        "/usr/bin/systemctl", "--user", "list-units", "--all", "--no-pager", "--output=json",
        "graphical-session*.target", "wayland-session*.target", "wayland-wm@*.service", "tam-pane-session.*"))
    if (not isinstance(units, list)
            or any(unit["active"] not in ("inactive", "failed") for unit in units)
            or compositor_probe(uid)):
        raise ValueError("a graphical session is active or still stopping; use its console or wait for it to exit")
    # Refresh login identity rather than forwarding stale desktop/SSH values.
    return {"XDG_SESSION_ID": session["Id"], "XDG_SEAT": session["Seat"],
            "XDG_VTNR": session["VTNr"], "XDG_SESSION_TYPE": "tty"}


def desktop_busy():
    units = json.loads(query(
        "/usr/bin/systemctl", "--user", "list-units", "--all", "--no-pager", "--output=json",
        "graphical-session*.target", "wayland-session*.target", "wayland-wm@*.service", "tam-pane-session.*"))
    if not isinstance(units, list):
        raise ValueError("invalid graphical session status")
    return (any(unit["active"] not in ("inactive", "failed") for unit in units)
            or compositor_running())


def guarded_session(endpoint, env, probe=desktop_busy):
    """Hold the foreground job until graphics ends, including failed cleanup.

    Keep the login shell, but do not let VT input suspend its foreground job
    or queue commands for the shell. No authentication is bypassed or added.
    The desktop retains its ordinary graphical locking and logout controls.
    """
    original = termios.tcgetattr(0)
    guarded = original[:]
    guarded[0] &= ~termios.IXON
    guarded[3] &= ~(termios.ISIG | termios.ECHO | termios.ECHONL)
    handlers = {}
    interrupted = None
    waiting = False

    class StopRequested(Exception):
        pass

    def interrupt(signum, frame):
        nonlocal interrupted
        interrupted = signum
        if waiting:
            raise StopRequested

    try:
        for signum in (signal.SIGTSTP, signal.SIGTTIN, signal.SIGTTOU,
                       signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            handlers[signum] = signal.getsignal(signum)
            signal.signal(signum, signal.SIG_IGN if signum in (
                signal.SIGTSTP, signal.SIGTTIN, signal.SIGTTOU) else interrupt)
        termios.tcsetattr(0, termios.TCSAFLUSH, guarded)
        print("Tamlinux: this console is held until the desktop exits; use another console for text work.",
              flush=True)
        child = subprocess.Popen([str(endpoint)], env=env, stdin=subprocess.DEVNULL)
        try:
            waiting = True
            if interrupted:
                raise StopRequested
            child.wait()
        except StopRequested:
            waiting = False
            try:
                child.terminate()
            except ProcessLookupError:
                pass
            try:
                subprocess.run(["/usr/bin/systemctl", "--user", "stop",
                                "tam-pane-session.target", "tam-pane-session.scope"], stdin=subprocess.DEVNULL,
                               timeout=10, check=True)
            except (OSError, subprocess.SubprocessError) as error:
                print(f"tam-desktop: shutdown request failed: {error}", file=sys.stderr)
            child.wait()
        finally:
            waiting = False
        announced = False
        while True:
            try:
                if not probe():
                    break
            except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
                # Unknown is not permission to expose an authenticated shell.
                pass
            if not announced:
                print("tam-desktop: waiting for graphics to stop before releasing this console; "
                      "use another text console for recovery.", file=sys.stderr, flush=True)
                announced = True
            time.sleep(1)
        return 128 + interrupted if interrupted else (
            child.returncode if child.returncode >= 0 else 128 - child.returncode)
    finally:
        # TCSAFLUSH discards input typed while this console was held, including
        # an incomplete canonical line, before the parent shell can read it.
        try:
            termios.tcsetattr(0, termios.TCSAFLUSH, original)
        finally:
            for signum, handler in handlers.items():
                signal.signal(signum, handler)


def main():
    if len(sys.argv) < 2:
        raise ValueError("installed desktop endpoint is missing")
    if sys.argv[2:] in (["--help"], ["-h"]):
        print(USAGE)
        return 0
    endpoint = resolve_endpoint(sys.argv[1], sys.argv[2:])
    tty = os.ttyname(0)
    if not all(os.isatty(fd) and os.ttyname(fd) == tty for fd in (1, 2)):
        raise ValueError("run tam-desktop directly in the text console, without redirection")
    identity = session_environment(tty, os.getuid(), os.tcgetpgrp(0) == os.getpgrp())
    if not endpoint.is_file() or not os.access(endpoint, os.X_OK):
        raise ValueError("install the Tamlinux desktop generation before starting graphics")
    env = dict(os.environ)
    for key in ("DISPLAY", "WAYLAND_DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE", "SWAYSOCK", "TAM_PANE_SOCKET"):
        env.pop(key, None)
    env.update(identity)
    return guarded_session(endpoint, env)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, TypeError, termios.error, subprocess.SubprocessError) as error:
        print(f"tam-desktop: {error}", file=sys.stderr)
        sys.exit(1)
