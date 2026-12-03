--- Registry, settings, and clock-adapter checks for the shell proof.
local H = require("harness")
local P = require("pydriver")

local ROOT = H.ROOT
local DESKTOP = ROOT .. "/src/desktop"
local SHELL_HOST = DESKTOP .. "/shell/host"

local T = H.suite("test_host")

local PRE = ([==[
import importlib.util, json, os, sys
from pathlib import Path
sys.path.insert(0, "HOSTDIR")
import registry
import session_start
import settings_store
from unittest.mock import patch
]==]):gsub("HOSTDIR", SHELL_HOST)

local function manifest(root, plugin_id, entry)
  plugin_id = plugin_id or "fred.clock"
  entry = entry or "BarWidget.qml"
  H.write(root .. "/BarWidget.qml", "import QtQuick\nItem {}\n")
  H.write(root .. "/manifest.json", H.json_encode({
    schemaVersion = 1, id = plugin_id, kinds = { "bar-widget" },
    entryPoints = { barWidget = entry },
  }))
end

local function ev(script, opts)
  -- NB: gsub chains return (string, count); only a table opts is honored.
  if type(opts) ~= "table" then opts = { cwd = ROOT } end
  return P.eval(PRE .. script, opts)
end

T("bundle version wins over legacy version file", function()
  local tmp = H.tmpdir("host-shell")
  H.mkdirp(tmp .. "/share/tamlinux/shell")
  H.write(tmp .. "/share/tamlinux/version", "0.1.0\n")
  H.write(tmp .. "/BUNDLE", "format 1\nname tamlinux\nversion 1.2.3-dev\n")
  local out = ev(([==[
v1 = session_start.shell_version(Path("SHELLDIR"))
Path("ROOTDIR/BUNDLE").write_text("format 99\nname tamlinux\nversion 9.9.9\n")
emit({"v1": v1, "v2": session_start.shell_version(Path("SHELLDIR"))})
]==]):gsub("SHELLDIR", tmp .. "/share/tamlinux/shell"):gsub("ROOTDIR", tmp))
  H.eq(out.v1, "1.2.3-dev")
  H.eq(out.v2, "0.1.0")
end)

T("explicit provider wins and path precedes legacy profile", function()
  local out = ev(([==[
with patch.object(session_start.shutil, "which", return_value="/usr/bin/quickshell") as which:
    a = session_start.resolve_quickshell({"TAMLINUX_QUICKSHELL": "/chosen/quickshell"})
    called = which.called
    b = session_start.resolve_quickshell({"PATH": "/usr/bin"})
emit({"a": a, "called": called, "b": b})
]==]))
  H.eq(out.a, "/chosen/quickshell")
  H.eq(out.called, false)
  H.eq(out.b, "/usr/bin/quickshell")
end)

T("accepts a contained entry", function()
  local tmp = H.tmpdir("host-reg")
  manifest(tmp)
  local out = ev(([==[
record = registry.validate_directory(Path("ROOTDIR"))
emit({"id": record["id"], "entry": record["entry"]})
]==]):gsub("ROOTDIR", tmp))
  H.eq(out.id, "fred.clock")
  H.ok(out.entry:sub(-13) == "BarWidget.qml", out.entry)
end)

T("rejects duplicate ids", function()
  local tmp = H.tmpdir("host-reg")
  manifest(tmp)
  local out = ev(([==[
seen = set()
registry.validate_directory(Path("ROOTDIR"), seen)
try:
    registry.validate_directory(Path("ROOTDIR"), seen)
    emit({"raised": None})
except registry.RegistryError as error:
    emit({"raised": "RegistryError", "message": str(error)})
]==]):gsub("ROOTDIR", tmp))
  H.eq(out.raised, "RegistryError")
end)

T("accepts two plugins and rejects a repeated id", function()
  local tmp = H.tmpdir("host-reg")
  H.mkdirp(tmp .. "/first")
  H.mkdirp(tmp .. "/second")
  manifest(tmp .. "/first", "fred.clock")
  manifest(tmp .. "/second", "tamlinux.fixture")
  H.mkdirp(tmp .. "/again")
  manifest(tmp .. "/again", "fred.clock")
  local out = ev(([==[
records = registry.validate_directories([Path("R/first"), Path("R/second")])
try:
    registry.validate_directories([Path("R/first"), Path("R/again")])
    emit({"ids": [r["id"] for r in records], "raised": None})
except registry.RegistryError as error:
    emit({"ids": [r["id"] for r in records], "raised": "RegistryError"})
]==]):gsub("R/", tmp .. "/"))
  H.eq(out.ids, { "fred.clock", "tamlinux.fixture" })
  H.eq(out.raised, "RegistryError")
end)

T("rejects malformed manifest", function()
  local tmp = H.tmpdir("host-reg")
  H.write(tmp .. "/manifest.json", "{")
  local out = ev(([==[
try:
    registry.validate_directory(Path("ROOTDIR"))
    emit({"raised": None})
except registry.RegistryError:
    emit({"raised": "RegistryError"})
]==]):gsub("ROOTDIR", tmp))
  H.eq(out.raised, "RegistryError")
end)

T("rejects missing entry", function()
  local tmp = H.tmpdir("host-reg")
  manifest(tmp, "fred.clock", "Missing.qml")
  os.remove(tmp .. "/BarWidget.qml")
  local out = ev(([==[
try:
    registry.validate_directory(Path("ROOTDIR"))
    emit({"raised": None})
except registry.RegistryError:
    emit({"raised": "RegistryError"})
]==]):gsub("ROOTDIR", tmp))
  H.eq(out.raised, "RegistryError")
end)

T("rejects parent escape and symlink", function()
  local cases = { "escape", "linked", "jump" }
  for _, kind in ipairs(cases) do
    local tmp = H.tmpdir("host-reg")
    local outs = ev(([==[
import os
root = Path("ROOTDIR")
if "KIND" == "escape":
    (root / "manifest.json").write_text(json.dumps({"schemaVersion": 1, "id": "fred.clock",
        "kinds": ["bar-widget"], "entryPoints": {"barWidget": "../outside.qml"}}))
elif "KIND" == "linked":
    (root / "BarWidget.qml").write_text("import QtQuick\nItem {}\n")
    (root / "manifest.json").write_text(json.dumps({"schemaVersion": 1, "id": "fred.clock",
        "kinds": ["bar-widget"], "entryPoints": {"barWidget": "linked.qml"}}))
    (root / "real.qml").write_text("Item {}\n")
    (root / "linked.qml").symlink_to(root / "real.qml")
else:
    (root / "manifest.json").write_text(json.dumps({"schemaVersion": 1, "id": "fred.clock",
        "kinds": ["bar-widget"], "entryPoints": {"barWidget": "sub/jump"}}))
    (root / "secret").write_text("x")
    (root / "sub").mkdir()
    (root / "sub/jump").symlink_to(root / "secret")
    (root / "BarWidget.qml").write_text("import QtQuick\nItem {}\n")
try:
    registry.validate_directory(root)
    emit({"raised": None})
except registry.RegistryError:
    emit({"raised": "RegistryError"})
]==]):gsub("ROOTDIR", tmp):gsub("KIND", kind))
    H.eq(outs.raised, "RegistryError", kind)
  end
end)

local REGISTRY_CLI = { "python3", "-I", SHELL_HOST .. "/registry.py" }

local function run_registry(args, extra_env)
  local argv = {}
  for _, a in ipairs(REGISTRY_CLI) do argv[#argv + 1] = a end
  for _, a in ipairs(args or {}) do argv[#argv + 1] = a end
  return H.run(argv, { timeout = 20 })
end

T("validate prints the record or fails", function()
  local tmp = H.tmpdir("host-regcli")
  H.mkdirp(tmp .. "/fred.clock")
  manifest(tmp .. "/fred.clock")
  local done = run_registry({ "validate", tmp .. "/fred.clock" })
  H.eq(done.code, 0, done.err)
  H.eq(H.json_decode(done.out).id, "fred.clock")
  os.remove(tmp .. "/fred.clock/BarWidget.qml")
  done = run_registry({ "validate", tmp .. "/fred.clock" })
  H.eq(done.code, 1)
  H.contains(done.err, "entry point does not exist")
  H.eq(done.out, "")
end)

T("entries leave a bad plugin off and say so", function()
  local tmp = H.tmpdir("host-regcli")
  for _, name in ipairs({ "fred.clock", "fred.weather", "fred.broken", "fred.misnamed" }) do
    H.mkdirp(tmp .. "/" .. name)
  end
  manifest(tmp .. "/fred.clock", "fred.clock")
  manifest(tmp .. "/fred.weather", "fred.weather")
  manifest(tmp .. "/fred.broken", "fred.broken", "Missing.qml")
  manifest(tmp .. "/fred.misnamed", "fred.other")
  H.mkdirp(tmp .. "/.fred.clock.test.1")
  H.write(tmp .. "/README", "not a plugin\n")
  local done = run_registry({ "entries", tmp })
  H.eq(done.code, 0, done.err)
  local entries = H.json_decode(done.out)
  local keys = {}
  for k in pairs(entries) do keys[#keys + 1] = k end
  table.sort(keys)
  H.eq(keys, { "fred.clock", "fred.weather" })
  H.ok(entries["fred.clock"]:sub(-#"/fred.clock/BarWidget.qml") == "/fred.clock/BarWidget.qml")
  H.contains(done.err, "left off the bar: fred.broken: entry point does not exist")
  H.contains(done.err, "left off the bar: fred.misnamed: manifest id 'fred.other'")
end)

T("entries follow a linked plugin directory", function()
  local tmp = H.tmpdir("host-regcli")
  H.mkdirp(tmp .. "/store-fred.clock")
  manifest(tmp .. "/store-fred.clock", "fred.clock")
  H.mkdirp(tmp .. "/plugins")
  H.symlink(tmp .. "/store-fred.clock", tmp .. "/plugins/fred.clock")
  local out = ev(([==[
entries, problems = registry.plugin_entries(Path("PDIR"))
emit({"problems": problems, "entries": entries})
]==]):gsub("PDIR", tmp .. "/plugins"))
  H.eq(out.problems, {})
  H.eq(out.entries, { ["fred.clock"] = tmp .. "/store-fred.clock/BarWidget.qml" })
end)

T("usage and missing directory", function()
  H.eq(run_registry({}).code, 2)
  local done = run_registry({ "entries", "/nonexistent/plugins" })
  H.eq(done.code, 0)
  H.eq(H.json_decode(done.out), {})
  H.contains(done.err, "not a directory")
end)

T("version follows resolved package and overrides stale environment", function()
  local tmp = H.tmpdir("host-session")
  H.mkdirp(tmp .. "/share/tamlinux/shell")
  H.write(tmp .. "/share/tamlinux/shell/../version", "0.4.4-a\n")
  H.write(tmp .. "/share/tamlinux/version-notes.txt", "Tamlinux 0.4.4-a version notes\n")
  H.write(tmp .. "/VERSION", "9.9.9\n")
  local out = ev(([==[
shell = Path("SHELLDIR")
notes_path = str(Path("SHELLDIR").parent / "version-notes.txt")
with patch.object(session_start, "shell_version", return_value="0.4.4-a"), \
     patch.object(session_start, "shell_version_notes", return_value=notes_path):
    env, notes = session_start.session_environment({
        "HOME": "HOMEDIR", "TAMLINUX_BAR": "0", "TAMLINUX_VERSION": "stale",
        "TAMLINUX_VERSION_NOTES": "/stale/notes.txt"})
emit({"version": session_start.shell_version(shell),
      "notes_path": session_start.shell_version_notes(shell),
      "env_version": env["TAMLINUX_VERSION"],
      "env_notes": env["TAMLINUX_VERSION_NOTES"]})
]==]):gsub("SHELLDIR", tmp .. "/share/tamlinux/shell"):gsub("HOMEDIR", tmp))
  H.eq(out.version, "0.4.4-a")
  H.eq(out.notes_path, tmp .. "/share/tamlinux/version-notes.txt")
  H.eq(out.env_version, "0.4.4-a")
  H.eq(out.env_notes, tmp .. "/share/tamlinux/version-notes.txt")
end)

T("compositor version is bounded and fails closed", function()
  local out = ev([==[
import subprocess
from types import SimpleNamespace
seen = {}
def fake_run(*args, **kwargs):
    seen.update(kwargs)
    return fake_run.response
fake_run.response = SimpleNamespace(stdout='')
with patch.object(session_start.subprocess, "run", side_effect=lambda *a, **k: fake_run(*a, **k)):
    r0 = session_start.compositor_version({})
    fake_run.response = SimpleNamespace(stdout='{"version":"0.56.2"}')
    r1 = session_start.compositor_version({"HYPRLAND_INSTANCE_SIGNATURE": "test"})
    t1 = seen.get("timeout")
    fake_run.response = SimpleNamespace(stdout='{"version":"bad value"}')
    r2 = session_start.compositor_version({"HYPRLAND_INSTANCE_SIGNATURE": "test"})
    def boom(*a, **k):
        raise subprocess.TimeoutExpired("hyprctl", 2)
    with patch.object(session_start.subprocess, "run", side_effect=boom):
        r3 = session_start.compositor_version({"HYPRLAND_INSTANCE_SIGNATURE": "test"})
emit({"r0": r0, "r1": r1, "t1": t1, "r2": r2, "r3": r3})
]==])
  H.eq(out.r0, "")
  H.eq(out.r1, "0.56.2")
  H.eq(out.t1, 2)
  H.eq(out.r2, "")
  H.eq(out.r3, "")
end)

T("relative provider is rejected without execution", function()
  local out = ev([==[
import os as _os
saved = dict(_os.environ)
try:
    _os.environ.clear()
    _os.environ.update({"TAMLINUX_QUICKSHELL": "qs", "TAMLINUX_BAR": "0", "PATH": "/usr/bin"})
    with patch.object(session_start.os, "execve") as execute, \
         patch.object(session_start, "initialize_defaults") as initialize:
        code = session_start.main()
        emit({"code": code, "exec_called": execute.called,
              "init_called": initialize.called})
finally:
    _os.environ.clear()
    _os.environ.update(saved)
]==])
  H.eq(out.code, 2)
  H.eq(out.exec_called, false)
  H.eq(out.init_called, false)
end)

T("missing quickshell fails clearly without execution", function()
  local tmp = H.tmpdir("host-noqs")
  local out = ev(([==[
import os as _os
saved = dict(_os.environ)
try:
    _os.environ.clear()
    _os.environ.update({"HOME": "HOMEDIR", "TAMLINUX_BAR": "0", "PATH": "/usr/bin"})
    with patch.object(session_start.shutil, "which", return_value=None), \
         patch.object(session_start.os, "execve") as execute, \
         patch.object(session_start, "initialize_defaults") as initialize:
        try:
            session_start.resolve_quickshell({"HOME": "HOMEDIR"})
            emit({"resolved": True})
        except FileNotFoundError:
            code = session_start.main()
            emit({"resolved": False, "code": code,
                  "exec_called": execute.called, "init_called": initialize.called})
finally:
    _os.environ.clear()
    _os.environ.update(saved)
]==]):gsub("HOMEDIR", tmp))
  H.eq(out.resolved, false)
  H.eq(out.code, 3)
  H.eq(out.exec_called, false)
  H.eq(out.init_called, false)
end)

T("bar maps the deployed plugins and names the layout", function()
  local tmp = H.tmpdir("host-bar")
  local config = tmp .. "/config"
  local plugins = config .. "/tamlinux/plugins"
  H.mkdirp(plugins .. "/fred.clock")
  H.mkdirp(plugins .. "/fred.broken")
  manifest(plugins .. "/fred.clock", "fred.clock")
  manifest(plugins .. "/fred.broken", "fred.broken", "Missing.qml")
  local out = ev(([==[
env, notes = session_start.session_environment(
    {"HOME": "/home/u", "XDG_CONFIG_HOME": "CONFDIR"})
emit({"layout": env.get("TAMLINUX_BAR_LAYOUT"),
      "entries": sorted(json.loads(env.get("TAMLINUX_PLUGIN_ENTRIES", "{}")).keys()),
      "notes": notes})
]==]):gsub("CONFDIR", config))
  H.eq(out.layout, config .. "/tamlinux/shell/layout.json")
  H.eq(out.entries, { "fred.clock" })
  local notes = table.concat(out.notes, "\n")
  H.contains(notes, "left off the bar: fred.broken: entry point does not exist: Missing.qml")
  H.contains(notes, "plugins: fred.clock")
  H.ok(H.isfile(DESKTOP .. "/shell/host/hyprland_backend.py"))
  H.ok(H.isfile(DESKTOP .. "/shell/host/compositor_commands.py"))
end)

T("the environment wins", function()
  local out = ev([==[
env, notes = session_start.session_environment({
    "HOME": "/home/u", "QML_IMPORT_PATH": "/x", "TAMLINUX_BAR_LAYOUT": "/l.json",
    "TAMLINUX_PLUGIN_ENTRIES": "{}", "TAMLINUX_COMPOSITOR_COMMANDS": "/c"})
emit({"qml": env.get("QML_IMPORT_PATH"), "layout": env.get("TAMLINUX_BAR_LAYOUT"),
      "entries": env.get("TAMLINUX_PLUGIN_ENTRIES"),
      "commands": env.get("TAMLINUX_COMPOSITOR_COMMANDS"), "notes": notes})
]==])
  H.eq({ out.qml, out.layout, out.entries, out.commands }, { "/x", "/l.json", "{}", "/c" })
  H.eq(out.notes, {})
end)

T("no plugins directory is not fatal", function()
  local out = ev([==[
env, notes = session_start.session_environment(
    {"HOME": "/nonexistent-home", "TAMLINUX_PLUGINS_DIR": "/nonexistent/plugins"})
emit({"entries": json.loads(env.get("TAMLINUX_PLUGIN_ENTRIES", "{}")), "notes": notes})
]==])
  H.eq(out.entries, {})
  H.contains(table.concat(out.notes, "\n"), "plugins: none")
end)

T("settings round trip and rejection", function()
  local tmp = H.tmpdir("host-settings")
  local dir = tmp .. "/settings"
  H.mkdirp(dir)
  H.chmod("700", dir)
  local out = ev(([==[
import stat as _stat
path = settings_store.write_settings(Path("SETDIR"), {
    "version": 1,
    "entries": {"fred.clock": {"id": "fred.clock", "format": "HH:mm", "badgeMinutes": 60}},
}, {"fred.clock"})
mode = oct(_stat.S_IMODE(Path(path).stat().st_mode))
loaded = settings_store.read_settings(path, {"fred.clock"})
errors = []
for doc in ({"version": 1, "entries": {"other": {"id": "other"}}},
            {"version": 1, "entries": {"fred.clock": {"id": "fred.clock", "format": {"bad": True}}}}):
    try:
        settings_store.write_settings(Path("SETDIR"), doc, {"fred.clock"}) if "other" in doc["entries"] else settings_store.validate_document(doc, {"fred.clock"})
        errors.append(None)
    except settings_store.SettingsError:
        errors.append("SettingsError")
emit({"path": str(path), "mode": mode,
      "format": loaded["entries"]["fred.clock"]["format"], "errors": errors})
]==]):gsub("SETDIR", dir))
  H.eq(out.mode, "0o600")
  H.eq(out.format, "HH:mm")
  H.eq(out.errors, { "SettingsError", "SettingsError" })
end)

T("settings allows each registered id", function()
  local tmp = H.tmpdir("host-settings")
  local dir = tmp .. "/settings"
  H.mkdirp(dir)
  H.chmod("700", dir)
  local out = ev(([==[
allowed = {"fred.clock", "tamlinux.fixture"}
path = settings_store.write_settings(Path("SETDIR"), {
    "version": 1,
    "entries": {
        "fred.clock": {"id": "fred.clock", "format": "HH:mm"},
        "tamlinux.fixture": {"id": "tamlinux.fixture", "marker": "step2"},
    },
}, allowed)
loaded = settings_store.read_settings(path, allowed)
try:
    settings_store.validate_document({
        "version": 1,
        "entries": {"omarchy.osd": {"id": "omarchy.osd"}},
    }, allowed)
    emit({"marker": loaded["entries"]["tamlinux.fixture"]["marker"], "raised": None})
except settings_store.SettingsError:
    emit({"marker": loaded["entries"]["tamlinux.fixture"]["marker"], "raised": "SettingsError"})
]==]):gsub("SETDIR", dir))
  H.eq(out.marker, "step2")
  H.eq(out.raised, "SettingsError")
end)

T("settings refuses a shared directory", function()
  local tmp = H.tmpdir("host-settings")
  local dir = tmp .. "/open"
  H.mkdirp(dir)
  H.chmod("755", dir)
  local out = ev(([==[
try:
    settings_store.write_settings(Path("SETDIR"), {
        "version": 1,
        "entries": {"fred.clock": {"id": "fred.clock"}},
    }, {"fred.clock"})
    emit({"raised": None})
except settings_store.SettingsError:
    emit({"raised": "SettingsError"})
]==]):gsub("SETDIR", dir))
  H.eq(out.raised, "SettingsError")
end)

T("source version and missing metadata", function()
  local tmp = H.tmpdir("host-srcver")
  H.mkdirp(tmp .. "/src/desktop/shell")
  local out = ev(([==[
shell = Path("SHELLDIR/src/desktop/shell")
before = session_start.shell_version(shell)
(Path("ROOTDIR/VERSION")).write_text("0.4.4-a\n")
emit({"before": before, "after": session_start.shell_version(shell)})
]==]):gsub("SHELLDIR", tmp):gsub("ROOTDIR", tmp))
  H.eq(out.before, "unknown")
  H.eq(out.after, "0.4.4-a")
end)

T("services only adds nothing but the import and backend paths", function()
  local out = ev([==[
env, notes = session_start.session_environment({"HOME": "/home/u", "TAMLINUX_BAR": "0"})
emit({"notes": notes,
      "qml": env.get("QML_IMPORT_PATH"),
      "commands": env.get("TAMLINUX_COMPOSITOR_COMMANDS"),
      "has_entries": "TAMLINUX_PLUGIN_ENTRIES" in env,
      "has_layout": "TAMLINUX_BAR_LAYOUT" in env})
]==])
  H.eq(out.notes, {})
  H.eq(out.qml, DESKTOP .. "/shell/modules")
  H.eq(out.commands, DESKTOP .. "/shell/host")
  H.eq(out.has_entries, false)
  H.eq(out.has_layout, false)
end)

T("selected immutable provider receives resolved shell and environment", function()
  local tmp = H.tmpdir("host-main")
  local chosen = "/nix/store/selected-provider/bin/quickshell"
  local out = ev(([==[
import os as _os
saved = dict(_os.environ)
try:
    _os.environ.clear()
    _os.environ.update({"TAMLINUX_QUICKSHELL": "CHOSEN", "TAMLINUX_BAR": "0",
                        "HOME": "HOMEDIR", "XDG_CONFIG_HOME": "HOMEDIR/config",
                        "OMARCHY_PATH": "/prior-owner", "OMARCHY_CUSTOM": "/prior-user-setting",
                        "PATH": "/usr/bin"})
    calls = {}
    with patch.object(session_start.os, "execve") as execute, \
         patch.object(session_start, "initialize_defaults"):
        calls["record"] = lambda: execute.call_args.args
        session_start.main()
    exe, argv, env = calls["record"]()
    leaked = sorted(k for k in env if k.startswith("OMARCHY_"))
    emit({"exe": exe, "argv": argv, "env_qs": env.get("TAMLINUX_QUICKSHELL"),
          "leaked": leaked, "shell": str(session_start.SHELL)})
finally:
    _os.environ.clear()
    _os.environ.update(saved)
]==]):gsub("CHOSEN", chosen):gsub("HOMEDIR", tmp))
  H.eq(out.exe, chosen)
  H.eq(out.argv, { chosen, "-p", out.shell })
  H.eq(out.env_qs, chosen)
  H.eq(out.leaked, {})
end)
