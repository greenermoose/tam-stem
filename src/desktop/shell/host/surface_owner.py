#!/usr/bin/env python3
"""Resolve the active Tamlinux desktop surface owner (tam-dock 0.4.0).

Precedence:
  1. TAMLINUX_SURFACE_OWNER environment variable (quickshell | tam-dock)
  2. ~/.config/tamlinux/shell/owner (first non-empty, non-comment line)
  3. Default: quickshell

Unknown or unreadable values fail closed to quickshell with a diagnostic note.
"""

from __future__ import annotations

from pathlib import Path

VALID_OWNERS = ("quickshell", "tam-dock")
DEFAULT_OWNER = "quickshell"
MAX_OWNER_BYTES = 256


def config_home(environ: dict[str, str]) -> Path:
    if environ.get("XDG_CONFIG_HOME"):
        return Path(environ["XDG_CONFIG_HOME"])
    return Path(environ.get("HOME", "")) / ".config"


def owner_config_path(environ: dict[str, str]) -> Path:
    return config_home(environ) / "tamlinux" / "shell" / "owner"


def _parse_owner_text(raw: str) -> str:
    for line in raw.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        return stripped.lower()
    return ""


def resolve_surface_owner(environ: dict[str, str]) -> tuple[str, str, list[str]]:
    """Return (owner, source, notes) where source is env|config|default|fallback."""
    notes: list[str] = []

    env_raw = environ.get("TAMLINUX_SURFACE_OWNER")
    if env_raw is not None and env_raw.strip():
        candidate = env_raw.strip().lower()
        if candidate in VALID_OWNERS:
            return candidate, "env", notes
        notes.append(
            f"ignoring unknown TAMLINUX_SURFACE_OWNER={env_raw.strip()!r}; "
            f"falling back to {DEFAULT_OWNER}"
        )
        return DEFAULT_OWNER, "fallback", notes

    path = owner_config_path(environ)
    try:
        if path.is_file():
            with path.open("r", encoding="utf-8", errors="replace") as stream:
                raw = stream.read(MAX_OWNER_BYTES)
            candidate = _parse_owner_text(raw)
            if not candidate:
                return DEFAULT_OWNER, "default", notes
            if candidate in VALID_OWNERS:
                return candidate, "config", notes
            notes.append(
                f"ignoring unknown owner {candidate!r} in {path}; "
                f"falling back to {DEFAULT_OWNER}"
            )
            return DEFAULT_OWNER, "fallback", notes
    except OSError as exc:
        notes.append(f"could not read {path} ({exc}); falling back to {DEFAULT_OWNER}")
        return DEFAULT_OWNER, "fallback", notes

    return DEFAULT_OWNER, "default", notes
