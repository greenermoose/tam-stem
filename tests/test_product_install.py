"""Native stem installation stays under its prefix and is reproducible."""
import hashlib
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parents[1]
CURRENT = "/usr/lib/tamlinux/current"
spec = importlib.util.spec_from_file_location("install_stem", SOURCE / "src/desktop/install-stem.py")
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)


class StemInstall(unittest.TestCase):
    def test_benchmark_installs_in_the_cultivar_bin(self):
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run([
                "make", "-s", "-C", SOURCE / "src/commands/tam-session-bench",
                "install", f"PREFIX={CURRENT}", f"DESTDIR={tmp}",
            ], check=True)
            command = Path(tmp) / CURRENT.lstrip("/") / "bin/tam-session-bench"
            result = subprocess.run([command, "compare", "--help"], check=True,
                                    capture_output=True, text=True)
            self.assertIn("--since", result.stdout)
            self.assertIn("--label", result.stdout)

    def test_native_payload(self):
        with tempfile.TemporaryDirectory() as tmp:
            stage = Path(tmp)
            installer.install(CURRENT, str(stage), cultivar_version="0.7.11", cultivar_name="Northern Torch")
            root = stage / CURRENT.lstrip("/")
            self.assertFalse((stage / "etc").exists())
            self.assertFalse((stage / "home").exists())
            for name in ("tam-menu", "tam-pane-session", "tam-desktop", "tam-app", "tam-protocol-shadow"):
                self.assertTrue(os.access(root / "bin" / name, os.X_OK), name)
            self.assertTrue((root / "share/systemd/user/tam-pane-session.target").is_file())
            self.assertFalse((root / "share/tamlinux/session/uwsm-env").exists())
            self.assertTrue((root / "share/tamlinux/shell/host/dock_start.py").is_file())
            self.assertTrue((root / "share/tamlinux/shell/host/dock-layout.json").is_file())
            self.assertTrue((root / "share/tamlinux/plugins/fred.clock/fetch-events.py").is_file())
            self.assertTrue((root / "share/tamlinux/plugins/fred.keyboard/layouts/index.json").is_file())
            self.assertTrue((root / "share/tamlinux/plugins/fred.monitor/fred-monitor-state").is_file())
            self.assertFalse(list(root.rglob("*.qml")))
            self.assertTrue((root / "share/tamlinux/native/defaults/origins.json").is_file())
            self.assertFalse((root / "share/tamlinux/native/hyprland-reload-guard").exists())
            self.assertFalse((root / "bin/tam-hyprland-session").exists())
            self.assertFalse((root / "share/tamlinux/shell/host/session_start.py").exists())
            self.assertEqual((root / "share/tamlinux/README").read_bytes(),
                             (SOURCE / "src/desktop/README").read_bytes())
            self.assertEqual((root / "share/tamlinux/plugins/README").read_bytes(),
                             (SOURCE / "src/desktop/plugins/README").read_bytes())
            self.assertFalse(list(root.rglob("README.md")))
            self.assertFalse((root / "share/tamlinux/assets/fonts/source.ttf").exists())
            self.assertTrue((root / "share/fonts/truetype/TamlinuxIcons.ttf").is_file())
            self.assertFalse(list(root.rglob("*.pyc")))
            self.assertFalse(list((root / "share/tamlinux/assets/themes").rglob("vscode.json")))
            self.assertFalse((root / "share/systemd/user/tamlinux-shell.service").exists())
            unit = (root / "share/systemd/user/tamlinux-dock.service").read_text()
            self.assertIn("/usr/lib/tamlinux/current/share/tamlinux/shell/host/dock_start.py", unit)
            self.assertNotIn(tmp, unit)
            self.assertNotIn("/nix/store/", unit)
            result = subprocess.run([str(root / "bin/tam-menu"), "--help"], cwd="/", capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr.decode())
            self.assertEqual((root / "share/tamlinux/version").read_text().strip(), "0.7.11")
            self.assertEqual((root / "share/tamlinux/cultivar").read_text().strip(), "Northern Torch")

    def test_reproducible_data(self):
        with tempfile.TemporaryDirectory() as tmp:
            def contents(stage):
                installer.install(CURRENT, str(stage), cultivar_version="0.7.11", cultivar_name="Northern Torch")
                root = stage / CURRENT.lstrip("/")
                return {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest()
                        for p in root.rglob("*") if p.is_file() and not p.is_symlink()}
            self.assertEqual(contents(Path(tmp) / "a"), contents(Path(tmp) / "b"))

    def test_bad_prefix(self):
        for prefix in ("relative", "/usr/../etc", "/usr/./lib"):
            with self.assertRaises(ValueError):
                installer.install(prefix, "/unused")

    def test_validate_cultivar(self):
        for ver, name in (
            ("0.7.11", "Northern Torch"),
            ("0.6.42", "KBN WB"),
            ("0.8.0", "Stubby"),
            ("1.0.0", "Craftsbury Flats"),
            ("0.1.0", "Development"),
        ):
            installer.validate_cultivar(ver, name)
        for ver, name in (
            ("0.7.3", "KBN WB"),
            ("0.8.0", "Northern Torch"),
            ("1.4.0", "Northern Torch"),
            ("0.7.3", ""),
            ("invalid", "Northern Torch"),
        ):
            with self.subTest(ver=ver, name=name), self.assertRaises(ValueError):
                installer.validate_cultivar(ver, name)


if __name__ == "__main__":
    unittest.main()
