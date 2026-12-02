"""Exercise the delivered launcher, gate and watchdog with isolated providers."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SOURCE = (Path(__file__).resolve().parents[1] / "src/desktop") / "session"
spec = importlib.util.spec_from_file_location("wait_stopped", SOURCE / "wait-stopped.py")
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


class SessionLauncherTests(unittest.TestCase):
    def test_slow_stopping_session_waits_and_timeout_refuses_start(self):
        now = [0]
        def sleep(seconds): now[0] += seconds
        states = iter([True] * 34 + [False])
        gate.wait(lambda: next(states), lambda: now[0], sleep)
        self.assertEqual(now[0], 17)
        with self.assertRaises(TimeoutError):
            gate.wait(lambda: True, lambda: now[0], sleep, timeout=2)
        self.assertEqual(now[0], 19)

    def test_deactivating_unit_and_lingering_compositor_block_start(self):
        for active, pgrep_codes, expected in [
            ("deactivating", [], True),
            ("active", [], True),
            ("inactive", [0], True),
            ("inactive", [1, 0], True),
            ("failed", [1, 1], False),
        ]:
            side_effects = [subprocess.CompletedProcess([], 0, json.dumps([{"active": active}]))]
            side_effects.extend(subprocess.CompletedProcess([], code, b"") for code in pgrep_codes)
            with self.subTest(active=active, pgrep_codes=pgrep_codes), \
                    patch.object(gate.subprocess, "run", side_effect=side_effects) as run:
                self.assertEqual(gate.busy(), expected)
                if len(pgrep_codes) >= 1:
                    self.assertEqual(run.call_args_list[1].args[0][-2:], ["-x", "Hyprland"])
                if len(pgrep_codes) >= 2:
                    self.assertEqual(run.call_args_list[2].args[0][-2:], ["-x", "tam-pane"])
        with patch.object(gate.subprocess, "run", side_effect=[
            subprocess.CompletedProcess([], 0, json.dumps([{"active": "inactive"}])),
            subprocess.CompletedProcess([], 1, b""),
            subprocess.CompletedProcess([], 2, b""),
        ]):
            with self.assertRaises(RuntimeError):
                gate.busy()

    def test_provider_failure_never_means_stopped(self):
        with patch.object(gate.subprocess, "run", side_effect=subprocess.TimeoutExpired("systemctl", 2)):
            with self.assertRaises(subprocess.TimeoutExpired): gate.busy()

    def test_installed_symlink_preserves_identity_config_argv_and_failure(self):
        with tempfile.TemporaryDirectory(prefix="launcher home ") as temp:
            root = Path(temp)
            session = root / "package/share/tamlinux/session"
            session.mkdir(parents=True)
            binary = root / "package/bin"
            binary.mkdir()
            homebin = root / "home/.local/bin"
            homebin.mkdir(parents=True)
            config = root / "config with spaces/tamlinux/session/hyprland.lua"
            config.parent.mkdir(parents=True)
            config.touch()
            for name in ("tam-theme-init", "tam-session-init"):
                path = homebin / name
                path.write_text("#!/bin/sh\nexit 0\n")
                path.chmod(0o755)
            # Only the system provider is replaced; the entry resolves its own
            # immutable session directory through the managed symlink.
            uwsm = root / "uwsm"
            uwsm.write_text('#!/usr/bin/python3\nimport json,sys\nprint(json.dumps(sys.argv[1:]))\n')
            uwsm.chmod(0o755)
            start = binary / "tam-hyprland-session"
            start.write_text((SOURCE / "start").read_text().replace("/usr/bin/uwsm", '"' + str(uwsm) + '"'))
            start.chmod(0o755)
            link = homebin / start.name
            link.symlink_to(start)
            (session / "wait-stopped.py").write_text("pass\n")
            env = {"PATH": "/usr/bin:/bin", "HOME": str(root / "home"),
                   "XDG_CONFIG_HOME": str(config.parents[2])}
            result = subprocess.run([str(link)], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            argv = json.loads(result.stdout)
            self.assertEqual(argv, ["start", "-g", "-1", "-e", "-D", "Hyprland", "--", str(session / "Hyprland"),
                                    "--config", str(config)])
            self.assertEqual(Path(argv[7]).name, "Hyprland")
            (session / "wait-stopped.py").write_text("raise SystemExit(23)\n")
            result = subprocess.run([str(link)], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 23)
            self.assertEqual(result.stdout, "")

    def test_watchdog_passes_compositor_arguments_literally(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            provider = root / "watchdog"
            provider.write_text('#!/usr/bin/python3\nimport json,sys\nprint(json.dumps(sys.argv[1:]))\n')
            provider.chmod(0o755)
            wrapper = root / "Hyprland"
            wrapper.write_text((SOURCE / "Hyprland").read_text().replace("/usr/bin/start-hyprland", str(provider)))
            result = subprocess.run(["sh", str(wrapper), "--config", "/a path/config.lua"],
                                    capture_output=True, text=True, check=True)
            self.assertEqual(json.loads(result.stdout), ["--path", "/usr/bin/Hyprland", "--", "--config", "/a path/config.lua"])

    def test_tam_pane_session_honors_path_override_and_falls_back_to_cultivar_binary(self):
        with tempfile.TemporaryDirectory(prefix="pane launcher ") as temp:
            root = Path(temp)
            session = root / "package/share/tamlinux/session"
            session.mkdir(parents=True)
            binary = root / "package/bin"
            binary.mkdir()
            homebin = root / "home/.local/bin"
            homebin.mkdir(parents=True)
            config = root / "config with spaces/tamlinux/session/tam-pane.lua"
            config.parent.mkdir(parents=True)
            config.touch()
            for name in ("tam-theme-init", "tam-session-init"):
                path = homebin / name
                path.write_text("#!/bin/sh\nexit 0\n")
                path.chmod(0o755)
            cultivar_pane = binary / "tam-pane"
            cultivar_pane.write_text("#!/bin/sh\nexit 0\n")
            cultivar_pane.chmod(0o755)
            local_pane = homebin / "tam-pane"
            local_pane.write_text("#!/bin/sh\nexit 0\n")
            local_pane.chmod(0o755)
            uwsm = root / "uwsm"
            uwsm.write_text('#!/usr/bin/python3\nimport json,sys\nprint(json.dumps(sys.argv[1:]))\n')
            uwsm.chmod(0o755)
            start = binary / "tam-pane-session"
            start.write_text((SOURCE / "tam-pane-session").read_text().replace("/usr/bin/uwsm", '"' + str(uwsm) + '"'))
            start.chmod(0o755)
            (session / "wait-stopped.py").write_text("pass\n")
            env = {"PATH": f"{homebin}:/usr/bin:/bin", "HOME": str(root / "home"),
                   "XDG_CONFIG_HOME": str(config.parents[2])}
            # 1. With local development build on PATH (~/.local/bin/tam-pane), selects local build (D212/D270).
            result = subprocess.run([str(start)], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout),
                             ["start", "-g", "-1", "-e", "-D", "tam-pane", "--", str(local_pane), "-c", str(config)])
            # 2. With TAM_PANE_BIN set, selects explicit override.
            explicit_pane = root / "explicit-tam-pane"
            explicit_pane.write_text("#!/bin/sh\nexit 0\n")
            explicit_pane.chmod(0o755)
            result = subprocess.run([str(start)], env={**env, "TAM_PANE_BIN": str(explicit_pane)},
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout),
                             ["start", "-g", "-1", "-e", "-D", "tam-pane", "--", str(explicit_pane), "-c", str(config)])
            # 3. After removing local override (make uninstall / tam-dev stop), falls back to packaged cultivar binary.
            local_pane.unlink()
            result = subprocess.run([str(start)], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout),
                             ["start", "-g", "-1", "-e", "-D", "tam-pane", "--", str(cultivar_pane), "-c", str(config)])
            # 4. If neither local nor cultivar binary is executable, fails closed.
            cultivar_pane.unlink()
            result = subprocess.run([str(start)], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn("Tamlinux tam-pane binary is not installed", result.stderr)

    def test_shell_session_environment_and_unit_contracts_for_tam_pane(self):
        shell_start_spec = importlib.util.spec_from_file_location(
            "session_start", SOURCE.parent / "shell/host/session_start.py")
        shell_start = importlib.util.module_from_spec(shell_start_spec)
        shell_start_spec.loader.exec_module(shell_start)
        with tempfile.TemporaryDirectory() as temp:
            env, notes = shell_start.session_environment({
                "HOME": temp,
                "PATH": "/usr/local/bin:/usr/bin",
                "WAYLAND_DISPLAY": "wayland-1",
                "XDG_CURRENT_DESKTOP": "tam-pane",
                "XDG_SESSION_DESKTOP": "tam-pane",
                "TAM_PANE_SOCKET": "/run/user/1000/tam-pane/wayland-1.sock",
                "TAMLINUX_BAR": "0",
            })
        self.assertEqual(env["XDG_CURRENT_DESKTOP"], "tam-pane")
        self.assertEqual(env["TAM_PANE_SOCKET"], "/run/user/1000/tam-pane/wayland-1.sock")
        self.assertEqual(env["TAMLINUX_HYPRLAND_VERSION"], "")
        self.assertEqual(env["TAMLINUX_HOST_PATH"], "/usr/local/bin:/usr/bin")
        self.assertEqual(notes, [])
        # Verify systemd user unit contracts for session bring-up and cleanup.
        units = SOURCE.parent / "systemd/user"
        shell_unit = (units / "tamlinux-shell.service").read_text()
        self.assertIn("After=graphical-session.target\n", shell_unit)
        self.assertIn("PartOf=graphical-session.target\n", shell_unit)
        self.assertIn("ConditionEnvironment=WAYLAND_DISPLAY\n", shell_unit)
        self.assertIn(",polkit,", shell_unit)
        monitor_unit = (units / "tamlinux-monitor-watch.service").read_text()
        self.assertIn("ConditionEnvironment=HYPRLAND_INSTANCE_SIGNATURE\n", monitor_unit)
        dock_unit = (units / "tamlinux-dock.service").read_text()
        self.assertIn("After=graphical-session.target\n", dock_unit)
        self.assertIn("PartOf=graphical-session.target\n", dock_unit)
        self.assertIn("ConditionEnvironment=WAYLAND_DISPLAY\n", dock_unit)
        self.assertIn("Restart=on-failure\n", dock_unit)
        self.assertIn("WantedBy=graphical-session.target\n", dock_unit)

    def test_surface_owner_resolution_and_dock_start(self):
        owner_spec = importlib.util.spec_from_file_location(
            "surface_owner", SOURCE.parent / "shell/host/surface_owner.py")
        surface_owner = importlib.util.module_from_spec(owner_spec)
        owner_spec.loader.exec_module(surface_owner)

        dock_spec = importlib.util.spec_from_file_location(
            "dock_start", SOURCE.parent / "shell/host/dock_start.py")
        dock_start = importlib.util.module_from_spec(dock_spec)
        dock_spec.loader.exec_module(dock_start)

        with tempfile.TemporaryDirectory() as temp:
            base = {"HOME": temp, "PATH": "/usr/local/bin:/usr/bin"}
            # Default when neither env nor config file exists.
            self.assertEqual(surface_owner.resolve_surface_owner(base), ("quickshell", "default", []))

            # Config file selects tam-dock, ignoring blank lines and comments.
            owner_file = Path(temp) / ".config/tamlinux/shell/owner"
            owner_file.parent.mkdir(parents=True, exist_ok=True)
            owner_file.write_text("# surface owner\n\n  TAM-DOCK \n")
            self.assertEqual(surface_owner.resolve_surface_owner(base), ("tam-dock", "config", []))

            # Environment variable overrides config file.
            env_override = dict(base, TAMLINUX_SURFACE_OWNER="quickshell")
            self.assertEqual(surface_owner.resolve_surface_owner(env_override), ("quickshell", "env", []))

            # Unknown environment value falls back safely to quickshell with a note.
            bad_env = dict(base, TAMLINUX_SURFACE_OWNER="bogus")
            owner, source, notes = surface_owner.resolve_surface_owner(bad_env)
            self.assertEqual((owner, source), ("quickshell", "fallback"))
            self.assertTrue(notes)

            # Unknown config file value falls back safely to quickshell with a note.
            owner_file.write_text("bogus\n")
            owner, source, notes = surface_owner.resolve_surface_owner(base)
            self.assertEqual((owner, source), ("quickshell", "fallback"))
            self.assertTrue(notes)

            # dock_start exits 0 cleanly when owner is quickshell (standby for Restart=on-failure).
            owner_file.unlink()
            res = subprocess.run(
                [sys.executable, "-I", str(SOURCE.parent / "shell/host/dock_start.py")],
                env=base, capture_output=True, text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("standing by", res.stderr)

            # dock_start rejects relative TAMLINUX_DOCK executables when tam-dock is selected.
            res_rel = subprocess.run(
                [sys.executable, "-I", str(SOURCE.parent / "shell/host/dock_start.py")],
                env=dict(base, TAMLINUX_SURFACE_OWNER="tam-dock", TAMLINUX_DOCK="relative/tam-dock"),
                capture_output=True, text=True,
            )
            self.assertEqual(res_rel.returncode, 2, res_rel.stderr)

            # dock_start seeds shared layout.json & settings.json and execs --menu-control.
            fake_dock = Path(temp) / "fake-tam-dock"
            log_file = Path(temp) / "dock.log"
            fake_dock.write_text(
                "#!/bin/sh\n"
                "printf '%s\\n' \"$*\" > \"$TEST_DOCK_LOG\"\n"
                "printf 'LAYOUT=%s\\n' \"$TAMLINUX_BAR_LAYOUT\" >> \"$TEST_DOCK_LOG\"\n"
                "printf 'OMARCHY=%s\\n' \"${OMARCHY_STALE:-unset}\" >> \"$TEST_DOCK_LOG\"\n"
            )
            fake_dock.chmod(0o755)
            owner_file.write_text("tam-dock\n")
            res_run = subprocess.run(
                [sys.executable, "-I", str(SOURCE.parent / "shell/host/dock_start.py")],
                env=dict(base, TAMLINUX_DOCK=str(fake_dock), TEST_DOCK_LOG=str(log_file),
                         OMARCHY_STALE="old"),
                capture_output=True, text=True,
            )
            self.assertEqual(res_run.returncode, 0, res_run.stderr)
            logged = log_file.read_text()
            self.assertIn("--menu-control\n", logged)
            self.assertIn(f"LAYOUT={temp}/.config/tamlinux/shell/layout.json\n", logged)
            self.assertIn("OMARCHY=unset\n", logged)
            self.assertTrue((Path(temp) / ".config/tamlinux/shell/layout.json").is_file())
            self.assertTrue((Path(temp) / ".config/tamlinux/shell/settings.json").is_file())

    def test_session_environment_suppresses_quickshell_surfaces_for_tam_dock(self):
        spec = importlib.util.spec_from_file_location(
            "session_start", SOURCE.parent / "shell/host/session_start.py")
        session_start = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(session_start)
        with tempfile.TemporaryDirectory() as temp:
            base = {
                "HOME": temp,
                "PATH": "/usr/local/bin:/usr/bin",
                "TAMLINUX_SERVICES": (
                    "theme,notifications,osd,clipboard,emojis,imagepicker,reminders,"
                    "menu,background,polkit,media,idle,nightlight,battery,keybindings,panels"
                ),
                "TAMLINUX_PANELS": "audio,bluetooth,network,wifiqr,power,speedtest,disk-speedtest",
            }
            # Under default quickshell owner, bar, menu, and panels remain enabled.
            qs_env, _ = session_start.session_environment(base)
            self.assertNotEqual(qs_env.get("TAMLINUX_BAR"), "0")
            self.assertIn("menu", qs_env["TAMLINUX_SERVICES"].split(","))
            self.assertIn("panels", qs_env["TAMLINUX_SERVICES"].split(","))
            self.assertEqual(qs_env["TAMLINUX_PANELS"], base["TAMLINUX_PANELS"])

            # Under tam-dock owner (via config file), suppress bar, menu, and panels
            # while keeping all other Quickshell session services active.
            owner_file = Path(temp) / ".config/tamlinux/shell/owner"
            owner_file.parent.mkdir(parents=True, exist_ok=True)
            owner_file.write_text("tam-dock\n")
            dock_env, notes = session_start.session_environment(base)
            self.assertEqual(dock_env.get("TAMLINUX_BAR"), "0")
            services = dock_env["TAMLINUX_SERVICES"].split(",")
            self.assertNotIn("menu", services)
            self.assertNotIn("panels", services)
            for kept in (
                "theme", "notifications", "osd", "clipboard", "emojis", "imagepicker",
                "reminders", "background", "polkit", "media", "idle", "nightlight",
                "battery", "keybindings",
            ):
                self.assertIn(kept, services)
            self.assertEqual(dock_env["TAMLINUX_PANELS"], "")
            self.assertNotIn("TAMLINUX_PLUGIN_ENTRIES", dock_env)
            self.assertTrue(any("suppressing Quickshell bar, menu, and panels" in n for n in notes))

            # Explicit env override back to quickshell restores full Quickshell ownership.
            rb_env, _ = session_start.session_environment(
                dict(base, TAMLINUX_SURFACE_OWNER="quickshell")
            )
            self.assertNotEqual(rb_env.get("TAMLINUX_BAR"), "0")
            self.assertIn("menu", rb_env["TAMLINUX_SERVICES"].split(","))
            self.assertIn("panels", rb_env["TAMLINUX_SERVICES"].split(","))
