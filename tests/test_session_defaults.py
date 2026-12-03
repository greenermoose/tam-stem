"""Evaluate the session defaults with a recording harness, never a live one."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = (Path(__file__).resolve().parents[1] / "src/desktop") / 'session'
LUA = shutil.which('lua')


@unittest.skipUnless(LUA, 'Lua interpreter unavailable')
class SessionDefaults(unittest.TestCase):
    def test_editor_default_replaces_inherited_launcher_and_preserves_personal_choices(self):
        for old,expected in ((None,'tam-launch-editor --inline'),('', 'tam-launch-editor --inline'),
                             ('omarchy-launch-editor --inline','tam-launch-editor --inline'),
                             ('micro','micro'),('/personal/editor --wait','/personal/editor --wait')):
            with self.subTest(editor=old):
                env={'HOME':'/user-home','PATH':'/usr/bin'}
                if old is not None:env['EDITOR']=old
                result=subprocess.run(['/bin/bash','-c','. "$1"; printf %s "$EDITOR"',
                                       'test',str(ROOT/'uwsm-env')],env=env,
                                      capture_output=True,text=True,timeout=10,check=True)
                self.assertEqual(result.stdout,expected)

    def test_uwsm_boundary_discards_prior_owner_variables_and_keeps_user_roots(self):
        result = subprocess.run(['/bin/bash', '-c', '. "$1"; /usr/bin/env', 'test',
                                 str(ROOT / 'uwsm-env')],
            env={'HOME': '/user-home', 'PATH': '/usr/bin', 'XDG_CONFIG_HOME': '/personal-config',
                 'OMARCHY_PATH': '/prior-owner', 'OMARCHY_CUSTOM': 'prior-choice',
                 'TAMLINUX_MENU_EXTENSION': '/personal-menu'},
            capture_output=True, text=True, timeout=10, check=True)
        env = dict(line.split('=', 1) for line in result.stdout.splitlines())
        self.assertFalse(any(key.startswith('OMARCHY_') for key in env))
        self.assertEqual(env['XDG_CONFIG_HOME'], '/personal-config')
        self.assertEqual(env['TAMLINUX_MENU_EXTENSION'], '/personal-menu')
        self.assertEqual(env['TAMLINUX_SESSION'], '1')
        self.assertEqual(env['XDG_CURRENT_DESKTOP'], 'tam-pane')
        self.assertEqual(env['XDG_SESSION_DESKTOP'], 'tam-pane')
        self.assertIn('TAM_PANE_SOCKET', env.get('UWSM_FINALIZE_VARNAMES', ''))
        self.assertIn('TAM_PANE_SOCKET', env.get('UWSM_WAIT_VARNAMES', ''))

    def test_uwsm_env_preserves_tam_pane_identity_and_wait_finalize_vars(self):
        result = subprocess.run(['/bin/bash', '-c', '. "$1"; /usr/bin/env', 'test',
                                 str(ROOT / 'uwsm-env')],
            env={'HOME': '/user-home', 'PATH': '/usr/bin', 'XDG_CURRENT_DESKTOP': 'tam-pane'},
            capture_output=True, text=True, timeout=10, check=True)
        env = dict(line.split('=', 1) for line in result.stdout.splitlines())
        self.assertEqual(env['XDG_CURRENT_DESKTOP'], 'tam-pane')
        self.assertEqual(env['XDG_SESSION_DESKTOP'], 'tam-pane')
        self.assertIn('TAM_PANE_SOCKET', env.get('UWSM_FINALIZE_VARNAMES', '').split())
        self.assertIn('TAM_PANE_SOCKET', env.get('UWSM_WAIT_VARNAMES', '').split())

    def test_tam_pane_session_defaults_evaluate_in_sandbox_contract(self):
        with tempfile.TemporaryDirectory() as temporary:
            home = Path(temporary)
            share_lua = ROOT / 'tam-pane.lua'
            user_lua = home / 'user-tam-pane.lua'
            user_lua.write_text(
                f'local code, err = tp.read_file({str(share_lua)!r})\n'
                'assert(code, err)\n'
                f'assert(load(code, "@{share_lua}", "t"))()\n'
            )
            harness = home / 'harness.lua'
            harness.write_text(
                'local real_open = io.open\n'
                'io = nil; os = nil; package = nil; debug = nil; dofile = nil; loadfile = nil\n'
                'local hooks = {}\n'
                'tp = {\n'
                '  home = "",\n'
                '  config_dir = "",\n'
                '  read_file = function(path)\n'
                '    local f, err = real_open(path, "rb")\n'
                '    if not f then return nil, err end\n'
                '    local data = f:read("*a"); f:close(); return data\n'
                '  end,\n'
                '  include = function(path, opt)\n'
                '    local f, err = real_open(path, "rb")\n'
                '    if not f then if opt then return false end error(err) end\n'
                '    local data = f:read("*a"); f:close()\n'
                '    assert(load(data, "@" .. path, "t"))(); return true\n'
                '  end,\n'
                '  config = function(t) print("CONFIG\\t" .. tostring(t.terminal or "") .. "\\t" .. tostring(t.cursor_theme or "")) end,\n'
                '  dsp = setmetatable({}, { __index = function(_, k) return function(v) return k .. ":" .. tostring(v or "") end end }),\n'
                '  clear_binds = function() end,\n'
                '  rule = function() end,\n'
                '  monitor = function() end,\n'
                '  mouse_bind = function(k, a) print("MOUSE\\t" .. k .. "=" .. tostring(a)) end,\n'
                '  bind = function(k, a) print("BIND\\t" .. k .. "=" .. tostring(a)) end,\n'
                '  on = function(ev, fn) hooks[ev] = fn end,\n'
                '  spawn = function(cmd) print("SPAWN\\t" .. cmd) end,\n'
                '  capture = function(cmd)\n'
                '    if type(cmd) == "table" then print("CAPTURE\\t" .. table.concat(cmd, " "))\n'
                '    else print("CAPTURE\\t" .. tostring(cmd)) end\n'
                '  end,\n'
                '}\n'
                'local Entry, err = tp.read_file(arg[1])\n'
                'assert(Entry, err)\n'
                'assert(load(Entry, "@" .. arg[1], "t"))()\n'
                'if hooks.startup then hooks.startup() end\n'
            )
            result = subprocess.run([LUA, str(harness), str(user_lua)],
                                    capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('CONFIG\t/usr/bin/tamlinux/tam-launch-terminal --tam-last\tAdwaita', result.stdout)
            self.assertIn('BIND\tMeta+Return=spawn:/usr/bin/tamlinux/tam-launch-terminal --tam-last', result.stdout)
            self.assertIn('SPAWN\t/usr/bin/python3 -I /usr/lib/tamlinux/current/share/tamlinux/session/session-owner.py ready', result.stdout)
            self.assertIn('CAPTURE\t/usr/lib/tamlinux/current/bin/xdg-desktop-portal-tamlinux', result.stdout)
            self.assertLess(
                result.stdout.index('CAPTURE\t/usr/lib/tamlinux/current/bin/xdg-desktop-portal-tamlinux'),
                result.stdout.index('SPAWN\t/usr/bin/python3 -I /usr/lib/tamlinux/current/share/tamlinux/session/session-owner.py ready'),
            )


if __name__ == '__main__':
    unittest.main()
