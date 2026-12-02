#!/usr/bin/env python3
"""Start the native tam-dock bar/menu/panel owner under UWSM (tam-dock 0.4.0).

Run by tamlinux-dock.service as `python3 -I <shell>/host/dock_start.py`.
When the resolved surface owner is not `tam-dock` (default `quickshell`),
this launcher logs standby and exits 0 so `Restart=on-failure` keeps the
service idle with zero background processes. When `tam-dock` is selected,
it seeds the shared mutable defaults (`layout.json`, `settings.json`) and
replaces itself with `tam-dock --menu-control`.
"""

from __future__ import annotations

import os
import shutil
import sys
from pathlib import Path

HOST = Path(__file__).resolve().parent
SHELL = HOST.parent
sys.path.insert(0, str(HOST))

from session_start import (  # noqa: E402
    initialize_defaults,
    shell_version,
    shell_version_notes,
)
from surface_owner import config_home, resolve_surface_owner  # noqa: E402


def resolve_dock(env: dict[str, str] | None = None) -> str:
    """Use TAMLINUX_DOCK when set, otherwise locate tam-dock on PATH."""
    environ = env if env is not None else os.environ
    selected = environ.get("TAMLINUX_DOCK")
    if selected:
        return selected
    found = shutil.which("tam-dock", path=environ.get("PATH"))
    if found:
        return found
    raise FileNotFoundError(
        "tam-dock not found; set TAMLINUX_DOCK or install tam-dock on PATH"
    )


def dock_environment(environ: dict[str, str]) -> tuple[dict[str, str], str, str, list[str]]:
    """Build the dock environment and return (env, owner, source, notes)."""
    env = {key: value for key, value in environ.items() if not key.startswith("OMARCHY_")}
    owner, source, notes = resolve_surface_owner(env)
    if owner != "tam-dock":
        return env, owner, source, notes

    env["TAMLINUX_VERSION"] = shell_version()
    notes_file = shell_version_notes()
    if notes_file:
        env["TAMLINUX_VERSION_NOTES"] = notes_file

    config = config_home(env)
    env.setdefault("TAMLINUX_BAR_LAYOUT", str(config / "tamlinux" / "shell" / "layout.json"))
    env.setdefault("TAMLINUX_BAR_EXCLUSIVE", "1")
    env.setdefault("TAMLINUX_OUTPUT", "all")
    menu_default = SHELL.parent / "menu" / "default.jsonc"
    if menu_default.is_file():
        env.setdefault("TAMLINUX_MENU_DEFAULT", str(menu_default))
    return env, owner, source, notes


def main() -> int:
    env, owner, source, notes = dock_environment(dict(os.environ))
    for note in notes:
        print(f"tamlinux-dock: {note}", file=sys.stderr, flush=True)
    if owner != "tam-dock":
        print(
            f"tamlinux-dock: surface owner is {owner} ({source}); standing by",
            file=sys.stderr,
            flush=True,
        )
        return 0
    try:
        dock_bin = resolve_dock(env)
    except FileNotFoundError as missing:
        print(f"tamlinux-dock: {missing}", file=sys.stderr)
        return 3
    if not Path(dock_bin).is_absolute():
        print("tamlinux-dock: selected tam-dock executable must be absolute", file=sys.stderr)
        return 2
    initialize_defaults(env)
    os.execve(dock_bin, [dock_bin, "--menu-control"], env)
    return 1


if __name__ == "__main__":
    sys.exit(main())
