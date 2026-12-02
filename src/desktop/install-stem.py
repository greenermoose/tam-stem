#!/usr/bin/env python3
"""Install Tamlinux's workstation stem files under one relocatable prefix.

Command Makefiles install commands; this installs the shell, plugins, native
integration inputs, and shared data. Cultivar identity (version and name) is
supplied by tam-bud from the tamlinux cultivar repository, or falls back to
local development metadata for standalone installs into ~/.local.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

SOURCE = Path(__file__).resolve().parents[2]

CULTIVARS = {
    "0.4": "Incipiens",
    "0.5": "Blue Sparkler",
    "0.6": "KBN WB",
    "0.7": "Northern Torch",
    "0.8": "Stubby",
    "0.9": "Deborah Waxman",
    "0.10": "Nash Pendula",
    "1.0": "Craftsbury Flats",
    "1.1": "Postus",
    "1.2": "Newport Beauty",
    "1.3": "Bear Swamp",
}


def validate_cultivar(version: str, cultivar: str) -> None:
    parts = version.split(".")
    if len(parts) < 2 or not all(p.isdigit() for p in parts[:2]):
        raise ValueError(f"invalid cultivar version format: {version!r}")
    if not cultivar:
        raise ValueError("cultivar name must not be empty")
    if cultivar == "Development":
        return
    minor = f"{parts[0]}.{parts[1]}"
    expected = CULTIVARS.get(minor)
    if expected is not None:
        if cultivar != expected:
            raise ValueError(
                f"cultivar {cultivar!r} does not match version {version!r} "
                f"(expected {expected!r} for {minor})"
            )
    else:
        for other_minor, other_name in CULTIVARS.items():
            if cultivar == other_name:
                raise ValueError(
                    f"cultivar {cultivar!r} belongs to {other_minor}, not {minor} ({version!r})"
                )


def install(
    prefix: str,
    destdir: str,
    source: Path = SOURCE,
    cultivar_version: str = "",
    cultivar_name: str = "",
) -> None:
    prefix_path = Path(prefix)
    if not prefix_path.is_absolute() or any(p in (".", "..") for p in prefix.split("/")):
        raise ValueError("PREFIX must be absolute without . or .. components")
    root = Path(destdir) / prefix.lstrip("/") if destdir else prefix_path
    data = root / "share/tamlinux"
    data.mkdir(parents=True, exist_ok=True)

    def tree(src: str, dst: str) -> None:
        shutil.copytree(
            source / src,
            root / dst,
            dirs_exist_ok=True,
            symlinks=True,
            ignore=shutil.ignore_patterns("__pycache__", "*.pyc"),
        )

    def file(src: str, dst: str, mode: int = 0o644) -> None:
        target = root / dst
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source / src, target)
        target.chmod(mode)

    for name in ("shell", "session", "skills", "browser", "assets", "plugins", "native"):
        tree(f"src/desktop/{name}", f"share/tamlinux/{name}")
    # Historical provider sources stay available in the checkout.
    for relative in (
        "session/hypr", "session/Hyprland", "session/entry.lua",
        "session/start", "session/uwsm-env", "session/providers.json", "session/origins.json",
        "shell/host/session_start.py", "shell/host/surface_owner.py",
        "native/providers/display",
        "native/integration/50-tamlinux-hyprland-pause.hook",
        "native/integration/50-tamlinux-hyprland-resume.hook",
    ):
        path = data / relative
        if path.is_dir() and not path.is_symlink():
            shutil.rmtree(path)
        else:
            path.unlink(missing_ok=True)
    tree("src/share/nftables", "share/tamlinux/nftables")
    tree("src/share/console", "share/tamlinux/console")
    tree("src/desktop/user-defaults/bash", "share/tamlinux/user-defaults/bash")
    tree("src/desktop/user-defaults/gnupg", "share/tamlinux/user-defaults/gnupg")
    file("src/desktop/user-defaults/apply", "share/tamlinux/user-defaults/apply")
    file("src/desktop/user-defaults/LICENSE-bash", "share/tamlinux/user-defaults/LICENSE-bash")
    file("src/desktop/README", "share/tamlinux/README")
    file("src/desktop/menu/default.jsonc", "share/tamlinux/menu/default.jsonc")
    for src, name in (
        ("src/desktop/session/tam-pane-session", "tam-pane-session"),
        ("src/desktop/session/desktop", "tam-desktop"),
        ("src/desktop/session/tam-app", "tam-app"),
        ("src/desktop/menu/tam-menu", "tam-menu"),
        ("src/desktop/protocol-shadow", "tam-protocol-shadow"),
    ):
        file(src, f"bin/{name}", 0o755)

    version = cultivar_version.strip() or (source / "VERSION").read_text().strip()
    cultivar = cultivar_name.strip() or "Development"
    validate_cultivar(version, cultivar)
    (data / "version").write_text(f"{version}\n")
    (data / "cultivar").write_text(f"{cultivar}\n")
    (data / "assets/version").write_text(f"{version}\n")

    # Only the product icon font is bundled. Distribution fonts are native dependencies.
    file("src/desktop/assets/fonts/TamlinuxIcons.ttf", "share/fonts/truetype/TamlinuxIcons.ttf")
    (data / "assets/fonts/source.ttf").unlink()
    (data / "assets/fonts/TamlinuxIcons.ttf").unlink()
    file("src/desktop/assets/LICENSE-omarchy", "share/tamlinux/assets/fonts/LICENSE")
    for path in (data / "assets/themes").rglob("vscode.json"):
        path.unlink()
    file(
        "src/desktop/assets/icons/tamlinux-discord.png",
        "share/icons/hicolor/256x256/apps/tamlinux-discord.png",
    )

    tools = {
        name: f"/usr/bin/{name}"
        for name in (
            "grim", "slurp", "hyprpicker", "gpu-screen-recorder", "wl-copy",
            "tesseract", "zbarimg", "v4l2-ctl", "mpv", "ffmpeg", "ffprobe",
        )
    }
    tools["englishData"] = "/usr/share/tessdata/eng.traineddata"
    for name, value in (
        ("capture-tools", tools),
        ("provider-tools", {"tensaku": "/usr/bin/tensaku", "asdcontrol": "/usr/lib/tamlinux/asdcontrol"}),
    ):
        (data / f"{name}.json").write_text(json.dumps(value, sort_keys=True) + "\n")

    console = data / "console"
    console.mkdir(exist_ok=True)
    for name, args in (
        ("welcome-generic.issue", []),
        ("welcome.issue", ["--version", version, "--cultivar", cultivar]),
    ):
        result = subprocess.run(
            [sys.executable, str(source / "src/desktop/session/console-welcome.py"), *args],
            check=True,
            stdout=subprocess.PIPE,
        )
        (console / name).write_bytes(result.stdout)

    for scope in ("user", "system"):
        src_units = source / "src/desktop/systemd" / scope
        if not src_units.is_dir():
            continue
        units = root / "share/systemd" / scope
        units.mkdir(parents=True, exist_ok=True)
        for template in sorted(src_units.glob("*")):
            if template.is_file() and template.name != "tamlinux-monitor-watch.service":
                (units / template.name).write_text(template.read_text().replace("@PREFIX@", prefix))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", required=True)
    parser.add_argument("--destdir", default="")
    parser.add_argument("--cultivar-version", default=os.environ.get("CULTIVAR_VERSION", ""))
    parser.add_argument("--cultivar-name", default=os.environ.get("CULTIVAR_NAME", ""))
    args = parser.parse_args()
    try:
        install(
            args.prefix,
            args.destdir,
            cultivar_version=args.cultivar_version,
            cultivar_name=args.cultivar_name,
        )
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        print(f"install-stem: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
