#!/usr/bin/env python3
"""Start the native tam-dock bar, menu, and panels in the graphical session."""

from __future__ import annotations

import os
import re
import shutil
import sys
import tempfile
from pathlib import Path

HOST = Path(__file__).resolve().parent
SHELL = HOST.parent


def config_home(environ: dict[str, str]) -> Path:
    if environ.get("XDG_CONFIG_HOME"):
        return Path(environ["XDG_CONFIG_HOME"])
    return Path(environ.get("HOME", "")) / ".config"


def shell_version(shell: Path = SHELL) -> str:
    """Read this shell's package metadata (or VERSION in a source checkout)."""
    if shell.parent.name == "tamlinux" and shell.parent.parent.name == "share":
        try:
            lines = (shell.parents[2] / "BUNDLE").read_text().splitlines()
            fields = [line.split(" ", 1) for line in lines if line and not line.startswith("#")]
            values = {key: value for key, value in fields if key in ("format", "name", "version")}
            if (values.get("format") == "1" and values.get("name") == "tamlinux"
                    and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._+-]{0,99}", values.get("version", ""))):
                return values["version"]
        except (OSError, ValueError):
            pass
    packaged = shell.parent / "version"
    source = shell.parent.parent / "VERSION"
    if not source.is_file():
        source = shell.parent.parent.parent / "VERSION"
    try:
        return (packaged if packaged.exists() else source).read_text().strip()
    except OSError:
        return "unknown"


def shell_version_notes(shell: Path = SHELL) -> str:
    """Resolve this shell's packaged version-notes path when present."""
    packaged = shell.parent / "version-notes.txt"
    return str(packaged) if packaged.is_file() else ""


def default_layout() -> Path:
    installed = HOST / "dock-layout.json"
    if (HOST.parent.parent / "install-stem.lua").is_file():
        return HOST.parents[4] / "tam-twig/data/dock-layout.json"
    return installed


def initialize_defaults(environ: dict[str, str]) -> None:
    """Publish absent mutable defaults atomically, preserving existing files/links."""
    if not environ.get("HOME") and not environ.get("XDG_CONFIG_HOME"):
        raise ValueError("HOME or XDG_CONFIG_HOME is required for mutable defaults")
    config = config_home(environ) / "tamlinux" / "shell"
    layout = Path(environ.get("TAMLINUX_BAR_LAYOUT") or config / "layout.json")
    defaults = [(config / "settings.json", '{"version": 1, "entries": {}}\n'),
                (layout, None)]
    if any(not target.is_absolute() for target, _ in defaults):
        raise ValueError("Mutable default destinations must be absolute")
    for target, contents in defaults:
        if target.exists() or target.is_symlink():
            continue
        if contents is None:
            contents = default_layout().read_text()
        target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        descriptor, temporary = tempfile.mkstemp(prefix=".tamlinux-default-", dir=target.parent)
        try:
            with os.fdopen(descriptor, "w") as stream:
                stream.write(contents)
                stream.flush()
                os.fsync(stream.fileno())
            try:
                os.link(temporary, target)
            except FileExistsError:
                pass  # A concurrent writer owns the destination now.
        finally:
            Path(temporary).unlink(missing_ok=True)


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


def dock_environment(environ: dict[str, str]) -> dict[str, str]:
    """Build the native dock environment for the session."""
    env = {key: value for key, value in environ.items() if not key.startswith("OMARCHY_")}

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
    return env


def main() -> int:
    env = dock_environment(dict(os.environ))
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
