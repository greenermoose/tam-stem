#!/usr/bin/env python3
"""End-to-end headless proof for fred-monitor-layout on tam-pane.

Stages tam-pane, tam-stem helpers, and tam-shell into a temporary prefix and
runs from a separate working directory without checkout fallback. Requires
Wayland socket binding (run outside restricted sandboxes).
"""

import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest


STEM_ROOT = Path(__file__).resolve().parents[5]
PANE_ROOT = Path(os.environ.get("TAM_PANE_REPO", str(STEM_ROOT.parent / "tam-pane")))
TWIG_ROOT = Path(os.environ.get("TAM_TWIG_REPO", str(STEM_ROOT.parent / "tam-twig")))


def wait_for_path(path, timeout=5.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.exists():
            return True
        time.sleep(0.05)
    return False


def parse_tam_pane_monitors(text):
    monitors = {}
    for line in text.splitlines():
        if not line.startswith("monitor\t"):
            continue
        fields = {}
        for part in line.split("\t")[1:]:
            if "=" in part:
                k, _, v = part.partition("=")
                fields[k] = v
        name = fields.get("name")
        if name:
            monitors[name] = {
                "name": name,
                "x": int(fields["x"]),
                "y": int(fields["y"]),
                "width": int(fields["phys_w"]),
                "height": int(fields["phys_h"]),
                "refresh": int(fields["refresh"]),
                "transform": int(fields["transform"]),
                "scale": float(fields["scale"]),
                "enabled": fields.get("enabled", "1") == "1",
            }
    return monitors


class TamPanePreviewHeadlessTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="tam-monitor-preview-proof.")
        cls.root = Path(cls.temp.name)
        cls.stage = cls.root / "stage"
        cls.cwd = cls.root / "cwd"
        cls.run_dir = cls.root / "run"
        cls.home = cls.root / "home"
        cls.config_home = cls.home / ".config"
        cls.state_home = cls.home / ".local" / "state"
        for d in (cls.stage, cls.cwd, cls.run_dir, cls.config_home, cls.state_home):
            d.mkdir(parents=True, exist_ok=True)
        cls.run_dir.chmod(0o700)

        # Build and stage tam-pane + tam-pane-output into cls.stage.
        subprocess.run(
            ["make", "-C", str(PANE_ROOT), "install", f"PREFIX={cls.stage}"],
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        # Stage tam-stem data (plugins + shell/host) and tam-shell into cls.stage.
        subprocess.run(
            ["make", "-C", str(STEM_ROOT), "install-data", f"PREFIX={cls.stage}"],
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        subprocess.run(
            ["make", "-C", str(STEM_ROOT / "src" / "commands" / "tam-shell"), "install", f"PREFIX={cls.stage}"],
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

        cls.tam_pane = cls.stage / "bin" / "tam-pane"
        cls.tam_pane_output = cls.stage / "bin" / "tam-pane-output"
        cls.tam_shell = cls.stage / "bin" / "tam-shell"
        cls.layout_helper = cls.stage / "share" / "tamlinux" / "plugins" / "fred.monitor" / "fred-monitor-layout"
        cls.host_dir = cls.stage / "share" / "tamlinux" / "shell" / "host"
        cls.plugins_dir = cls.stage / "share" / "tamlinux" / "plugins"

        # Start headless tam-pane with 2 outputs.
        cls.pane_log = open(cls.root / "tam-pane.log", "w", encoding="utf-8")
        pane_env = {
            "HOME": str(cls.home),
            "PATH": "/usr/bin",
            "XDG_RUNTIME_DIR": str(cls.run_dir),
            "XDG_CONFIG_HOME": str(cls.config_home),
            "XDG_STATE_HOME": str(cls.state_home),
            "WLR_BACKENDS": "headless",
            "WLR_RENDERER": "pixman",
            "WLR_HEADLESS_OUTPUTS": "2",
        }
        cls.pane_proc = subprocess.Popen(
            [str(cls.tam_pane)],
            cwd=str(cls.cwd),
            env=pane_env,
            stdout=cls.pane_log,
            stderr=subprocess.STDOUT,
        )
        cls.wayland_sock = cls.run_dir / "wayland-0"
        cls.ipc_sock = cls.run_dir / "tam-pane" / "wayland-0.sock"
        if not wait_for_path(cls.wayland_sock) or not wait_for_path(cls.ipc_sock):
            cls.tearDownClass()
            raise RuntimeError(f"headless tam-pane did not start; log:\n{(cls.root / 'tam-pane.log').read_text()}")

    @classmethod
    def tearDownClass(cls):
        if getattr(cls, "pane_proc", None) is not None:
            cls.pane_proc.terminate()
            try:
                cls.pane_proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                cls.pane_proc.kill()
                cls.pane_proc.wait(timeout=5)
        if getattr(cls, "pane_log", None) is not None:
            cls.pane_log.close()
        if getattr(cls, "temp", None) is not None:
            cls.temp.cleanup()

    def base_env(self, *, include_tamlinux_bin=True, bin_dir=None):
        env = {
            "HOME": str(self.home),
            "PATH": "/usr/bin",
            "XDG_RUNTIME_DIR": str(self.run_dir),
            "XDG_CONFIG_HOME": str(self.config_home),
            "XDG_STATE_HOME": str(self.state_home),
            "WAYLAND_DISPLAY": "wayland-0",
            "TAM_PANE_SOCKET": str(self.ipc_sock),
            "TAMLINUX_COMPOSITOR_COMMANDS": str(self.host_dir),
            "TAMLINUX_PLUGINS_DIR": str(self.plugins_dir),
            "TAMLINUX_COMPOSITOR_LIVE_ACTIONS": "1",
        }
        if include_tamlinux_bin:
            env["TAMLINUX_BIN"] = str(bin_dir if bin_dir is not None else (self.stage / "bin"))
        return env

    def read_monitors(self):
        res = subprocess.run(
            [str(self.tam_pane), "msg", "-S", str(self.ipc_sock), "monitors"],
            cwd=str(self.cwd),
            capture_output=True,
            text=True,
            check=True,
            timeout=5,
        )
        return parse_tam_pane_monitors(res.stdout)

    def run_layout(self, args, payload=None, *, env=None):
        return subprocess.run(
            [str(self.layout_helper)] + list(args),
            cwd=str(self.cwd),
            input=json.dumps(payload) if payload is not None else None,
            capture_output=True,
            text=True,
            env=env if env is not None else self.base_env(),
            timeout=15,
            check=False,
        )

    def transaction_file(self):
        return self.run_dir / "tamlinux" / "monitor" / "layout-transaction.json"

    def clear_transaction(self):
        tx = self.transaction_file()
        if tx.exists():
            tx.unlink()

    def test_01_multi_output_mode_position_scale_rotation_and_enablement(self):
        self.clear_transaction()
        proposed = [
            {
                "name": "HEADLESS-1",
                "enabled": True,
                "width": 1280,
                "height": 720,
                "refreshRate": 59.95,
                "x": 0,
                "y": 0,
                "scale": 1.5,
                "transform": 1,
            },
            {
                "name": "HEADLESS-2",
                "enabled": True,
                "width": 1024,
                "height": 768,
                "refreshRate": 60,
                "x": 480,
                "y": 40,
                "scale": 1.25,
                "transform": 2,
            },
        ]
        res = self.run_layout(["preview"], proposed)
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        body = json.loads(res.stdout)
        self.assertTrue(body["ok"])
        self.assertEqual(body["action"], "preview")
        self.assertTrue(body["token"])

        mons = self.read_monitors()
        self.assertEqual(set(mons.keys()), {"HEADLESS-1", "HEADLESS-2"})
        self.assertTrue(mons["HEADLESS-1"]["enabled"])
        self.assertEqual((mons["HEADLESS-1"]["width"], mons["HEADLESS-1"]["height"]), (1280, 720))
        self.assertEqual((mons["HEADLESS-1"]["x"], mons["HEADLESS-1"]["y"]), (0, 0))
        self.assertAlmostEqual(mons["HEADLESS-1"]["scale"], 1.5, places=2)
        self.assertEqual(mons["HEADLESS-1"]["transform"], 1)
        self.assertTrue(mons["HEADLESS-2"]["enabled"])
        self.assertEqual((mons["HEADLESS-2"]["width"], mons["HEADLESS-2"]["height"]), (1024, 768))
        self.assertEqual((mons["HEADLESS-2"]["x"], mons["HEADLESS-2"]["y"]), (480, 40))
        self.assertAlmostEqual(mons["HEADLESS-2"]["scale"], 1.25, places=2)
        self.assertEqual(mons["HEADLESS-2"]["transform"], 2)

        # Disable HEADLESS-2 in one transaction, verify readback, then re-enable it.
        disable_second = [
            {
                "name": "HEADLESS-1",
                "enabled": True,
                "width": 1280,
                "height": 720,
                "refreshRate": 60,
                "x": 0,
                "y": 0,
                "scale": 1.0,
                "transform": 0,
            },
            {
                "name": "HEADLESS-2",
                "enabled": False,
                "width": 0,
                "height": 0,
                "refreshRate": 0,
                "x": 0,
                "y": 0,
                "scale": 1.0,
                "transform": 0,
            },
        ]
        res = self.run_layout(["preview"], disable_second)
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertTrue(json.loads(res.stdout)["ok"])
        mons = self.read_monitors()
        self.assertTrue(mons["HEADLESS-1"]["enabled"])
        self.assertFalse(mons["HEADLESS-2"]["enabled"])

        # Re-enable HEADLESS-2 using staged helper WITHOUT TAMLINUX_BIN set.
        reenable = [
            {
                "name": "HEADLESS-1",
                "enabled": True,
                "width": 1024,
                "height": 768,
                "refreshRate": 60,
                "x": 0,
                "y": 0,
                "scale": 1.0,
                "transform": 0,
            },
            {
                "name": "HEADLESS-2",
                "enabled": True,
                "width": 1024,
                "height": 768,
                "refreshRate": 60,
                "x": 1024,
                "y": 0,
                "scale": 1.0,
                "transform": 0,
            },
        ]
        res = self.run_layout(["preview"], reenable, env=self.base_env(include_tamlinux_bin=False))
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertTrue(json.loads(res.stdout)["ok"])
        mons = self.read_monitors()
        self.assertTrue(mons["HEADLESS-1"]["enabled"])
        self.assertTrue(mons["HEADLESS-2"]["enabled"])
        self.assertEqual((mons["HEADLESS-2"]["x"], mons["HEADLESS-2"]["y"]), (1024, 0))
        self.clear_transaction()

    def test_02_unknown_stale_and_rejected_configurations(self):
        self.clear_transaction()
        baseline = self.read_monitors()

        # Unknown output name.
        unknown = [
            {"name": "HEADLESS-1", "enabled": True, "width": 1024, "height": 768, "refreshRate": 60, "x": 0, "y": 0, "scale": 1.0, "transform": 0},
            {"name": "NONEXISTENT", "enabled": True, "width": 1024, "height": 768, "refreshRate": 60, "x": 1024, "y": 0, "scale": 1.0, "transform": 0},
        ]
        res = self.run_layout(["preview"], unknown)
        self.assertNotEqual(res.returncode, 0)
        body = json.loads(res.stdout)
        self.assertFalse(body["ok"])
        self.assertEqual(self.read_monitors(), baseline)
        self.assertFalse(self.transaction_file().exists())

        # Stale configuration (missing HEADLESS-2).
        stale = [
            {"name": "HEADLESS-1", "enabled": True, "width": 800, "height": 600, "refreshRate": 60, "x": 0, "y": 0, "scale": 1.0, "transform": 0},
        ]
        res = self.run_layout(["preview"], stale)
        self.assertNotEqual(res.returncode, 0)
        body = json.loads(res.stdout)
        self.assertFalse(body["ok"])
        self.assertEqual(self.read_monitors(), baseline)
        self.assertFalse(self.transaction_file().exists())

        # Rejected configuration: all outputs disabled.
        all_disabled = [
            {"name": "HEADLESS-1", "enabled": False, "width": 0, "height": 0, "refreshRate": 0, "x": 0, "y": 0, "scale": 1.0, "transform": 0},
            {"name": "HEADLESS-2", "enabled": False, "width": 0, "height": 0, "refreshRate": 0, "x": 0, "y": 0, "scale": 1.0, "transform": 0},
        ]
        res = self.run_layout(["preview"], all_disabled)
        self.assertNotEqual(res.returncode, 0)
        self.assertFalse(json.loads(res.stdout)["ok"])
        self.assertEqual(self.read_monitors(), baseline)

    def test_03_readback_mismatch_restores_and_emits_no_success(self):
        self.clear_transaction()
        baseline = self.read_monitors()

        # Wrapper tam-pane-output: first call (preview) succeeds without changing outputs,
        # second call (restoration) delegates to real staged tam-pane-output.
        wrap_bin = self.root / "wrap-mismatch-bin"
        wrap_bin.mkdir(exist_ok=True)
        counter = self.root / "mismatch-count"
        if counter.exists():
            counter.unlink()
        wrapper = wrap_bin / "tam-pane-output"
        wrapper.write_text(
            f"#!/bin/sh\n"
            f"if [ ! -f '{counter}' ]; then\n"
            f"  echo 1 > '{counter}'\n"
            f"  exit 0\n"
            f"fi\n"
            f"exec '{self.tam_pane_output}' \"$@\"\n",
            encoding="utf-8",
        )
        wrapper.chmod(0o755)

        proposed = [
            {"name": "HEADLESS-1", "enabled": True, "width": 800, "height": 600, "refreshRate": 60, "x": 0, "y": 0, "scale": 1.0, "transform": 0},
            {"name": "HEADLESS-2", "enabled": True, "width": 800, "height": 600, "refreshRate": 60, "x": 800, "y": 0, "scale": 1.0, "transform": 0},
        ]
        res = self.run_layout(["preview"], proposed, env=self.base_env(bin_dir=wrap_bin))
        self.assertNotEqual(res.returncode, 0)
        lines = [ln for ln in res.stdout.splitlines() if ln.strip()]
        self.assertEqual(len(lines), 1)
        body = json.loads(lines[0])
        self.assertFalse(body["ok"])
        self.assertIn("readback", body["error"])
        self.assertEqual(self.read_monitors(), baseline)
        self.assertFalse(self.transaction_file().exists())

    def test_04_restoration_failure_preserves_recovery_state(self):
        self.clear_transaction()
        wrap_bin = self.root / "wrap-restore-fail-bin"
        wrap_bin.mkdir(exist_ok=True)
        wrapper = wrap_bin / "tam-pane-output"
        wrapper.write_text(
            "#!/bin/sh\n"
            "echo 'output configuration rejected or stale' >&2\n"
            "exit 1\n",
            encoding="utf-8",
        )
        wrapper.chmod(0o755)

        proposed = [
            {"name": "HEADLESS-1", "enabled": True, "width": 800, "height": 600, "refreshRate": 60, "x": 0, "y": 0, "scale": 1.0, "transform": 0},
            {"name": "HEADLESS-2", "enabled": True, "width": 800, "height": 600, "refreshRate": 60, "x": 800, "y": 0, "scale": 1.0, "transform": 0},
        ]
        res = self.run_layout(["preview"], proposed, env=self.base_env(bin_dir=wrap_bin))
        self.assertNotEqual(res.returncode, 0)
        body = json.loads(res.stdout)
        self.assertFalse(body["ok"])
        self.assertIn("recovery state preserved", body["error"])
        self.assertTrue(self.transaction_file().exists(), "layout-transaction.json must be preserved")
        saved = json.loads(self.transaction_file().read_text(encoding="utf-8"))
        self.assertEqual(len(saved["before"]), 2)
        self.clear_transaction()

    def test_05_shortcut_route_opens_monitors_panel_with_staged_helpers(self):
        dock_src = TWIG_ROOT / "build" / "tam-dock"
        if not dock_src.is_file():
            self.skipTest(f"tam-dock binary not built at {dock_src}")
        staged_dock = self.stage / "bin" / "tam-dock"
        shutil.copy2(dock_src, staged_dock)
        staged_dock.chmod(0o755)

        shell_cfg = self.config_home / "tamlinux" / "shell"
        shell_cfg.mkdir(parents=True, exist_ok=True)
        layout_json = shell_cfg / "layout.json"
        layout_json.write_text(
            json.dumps({
                "centerAnchor": "fred.clock",
                "position": "top",
                "transparent": False,
                "layout": {
                    "left": ["tamlinux.menu"],
                    "center": ["fred.clock"],
                    "right": ["fred.monitor", "tamlinux.display"],
                },
            }),
            encoding="utf-8",
        )
        menu_json = self.stage / "share" / "tamlinux" / "menu" / "default.jsonc"
        dock_env = self.base_env()
        dock_env["TAMLINUX_BAR_LAYOUT"] = str(layout_json)
        dock_env["TAMLINUX_DOCK"] = str(staged_dock)

        dock_log = open(self.root / "tam-dock.log", "w", encoding="utf-8")
        dock_proc = subprocess.Popen(
            [str(staged_dock), "--menu", str(menu_json), "--menu-control"],
            cwd=str(self.cwd),
            env=dock_env,
            stdout=dock_log,
            stderr=subprocess.STDOUT,
        )
        try:
            # Wait for tam-dock menu IPC to respond.
            ready = False
            for _ in range(100):
                ping = subprocess.run(
                    [str(self.tam_shell), "menu", "ping"],
                    cwd=str(self.cwd),
                    env=dock_env,
                    capture_output=True,
                    text=True,
                    timeout=5,
                )
                if ping.returncode == 0 and ping.stdout.strip() == "ok":
                    ready = True
                    break
                time.sleep(0.05)
            self.assertTrue(ready, f"tam-dock did not start:\n{(self.root / 'tam-dock.log').read_text()}")

            # Exercise the Meta+Ctrl+d shortcut target: tam-shell tamlinux-shell toggle fred.monitor
            toggle = subprocess.run(
                [str(self.tam_shell), "tamlinux-shell", "toggle", "fred.monitor"],
                cwd=str(self.cwd),
                env=dock_env,
                capture_output=True,
                text=True,
                timeout=5,
            )
            self.assertEqual(toggle.returncode, 0, toggle.stdout + toggle.stderr)
            self.assertEqual(toggle.stdout.strip(), "ok")

            # Opening fred.monitor invokes staged fred-monitor-layout profile-list,
            # which captures live headless outputs and seeds profiles.json.
            profiles_file = self.state_home / "tamlinux" / "monitor" / "profiles.json"
            self.assertTrue(
                wait_for_path(profiles_file, timeout=5.0),
                f"Monitors panel did not run staged fred-monitor-layout:\n{(self.root / 'tam-dock.log').read_text()}",
            )
            profiles = json.loads(profiles_file.read_text(encoding="utf-8"))
            self.assertEqual(profiles["user"][0]["name"], "Default")
            names = {item["name"] for item in profiles["user"][0]["layout"]}
            self.assertEqual(names, {"HEADLESS-1", "HEADLESS-2"})

            hide = subprocess.run(
                [str(self.tam_shell), "tamlinux-shell", "hide", "fred.monitor"],
                cwd=str(self.cwd),
                env=dock_env,
                capture_output=True,
                text=True,
                timeout=5,
            )
            self.assertEqual(hide.returncode, 0, hide.stdout + hide.stderr)
            self.assertEqual(hide.stdout.strip(), "ok")
        finally:
            dock_proc.terminate()
            try:
                dock_proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                dock_proc.kill()
                dock_proc.wait(timeout=5)
            dock_log.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
