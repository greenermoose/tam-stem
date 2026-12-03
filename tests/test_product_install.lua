--- Native stem installation stays under its prefix and is reproducible.
local H = require("harness")
local P = require("pydriver")

local ROOT = H.ROOT
local CURRENT = "/usr/lib/tamlinux/current"

local T = H.suite("test_product_install")

local PRE = [==[
import importlib.util, json, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("install_stem", "ROOTDIR/src/desktop/install-stem.py")
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)
prog = json.loads(sys.stdin.read() or "{}")
if isinstance(prog, list):
    prog = {}
]==]
PRE = (function() local s = PRE:gsub("ROOTDIR", ROOT) return s end)()

local function inst(op, args)
  args = args or {}
  args.op = op
  return P.eval(PRE .. [==[
op = prog.get("op")
try:
    if op == "install":
        installer.install(prog["prefix"], prog["stage"],
                          cultivar_version=prog["version"],
                          cultivar_name=prog["name"])
        emit({"ok": True})
    elif op == "validate":
        installer.validate_cultivar(prog["version"], prog["name"])
        emit({"ok": True})
    else:
        emit({"ok": False, "error": "ValueError", "message": "unknown op"})
except ValueError as error:
    emit({"ok": False, "error": "ValueError", "message": str(error)})
]==], { cwd = ROOT, input = H.json_encode(args) })
end

T("benchmark installs in the cultivar bin", function()
  local tmp = H.tmpdir("stem-install")
  H.mkdirp(tmp)
  local r = H.run({ "make", "-s", "-C", ROOT .. "/src/commands/tam-session-bench",
    "install", "PREFIX=" .. CURRENT, "DESTDIR=" .. tmp }, { timeout = 120 })
  H.eq(r.code, 0, r.err)
  local command = tmp .. CURRENT .. "/bin/tam-session-bench"
  r = H.run({ command, "compare", "--help" }, { timeout = 30 })
  H.eq(r.code, 0, r.err)
  H.contains(r.out, "--since")
  H.contains(r.out, "--label")
end)

local function payload_install(tmp)
  local r = inst("install", { prefix = CURRENT, stage = tmp,
    version = "0.7.11", name = "Northern Torch" })
  H.eq(r.ok, true, r.message)
  return tmp .. CURRENT
end

T("native payload", function()
  local tmp = H.tmpdir("stem-payload")
  local root = payload_install(tmp)
  H.ok(not H.exists(tmp .. "/etc"))
  H.ok(not H.exists(tmp .. "/home"))
  for _, name in ipairs({ "tam-menu", "tam-pane-session", "tam-desktop", "tam-app",
    "tam-protocol-shadow" }) do
    H.eq(H.run({ "test", "-x", root .. "/bin/" .. name }).code, 0, name)
  end
  H.ok(H.isfile(root .. "/share/systemd/user/tam-pane-session.target"))
  H.ok(not H.exists(root .. "/share/tamlinux/session/uwsm-env"))
  H.ok(H.isfile(root .. "/share/tamlinux/shell/host/dock_start.py"))
  H.ok(not H.exists(root .. "/share/tamlinux/shell/host/dock-layout.json"))
  H.ok(H.isfile(root .. "/share/tamlinux/plugins/fred.clock/fetch-events.py"))
  H.ok(H.isfile(root .. "/share/tamlinux/plugins/fred.keyboard/layouts/index.json"))
  H.ok(H.isfile(root .. "/share/tamlinux/plugins/fred.monitor/fred-monitor-state"))
  H.eq(#H.find(root .. "/share/tamlinux", "*.qml"), 0)
  H.ok(H.isfile(root .. "/share/tamlinux/native/defaults/origins.json"))
  H.ok(not H.exists(root .. "/share/tamlinux/native/hyprland-reload-guard"))
  H.ok(not H.exists(root .. "/bin/tam-hyprland-session"))
  H.ok(not H.exists(root .. "/share/tamlinux/shell/host/session_start.py"))
  H.not_contains(H.read(root .. "/share/tamlinux/capture-tools.json"), "hyprpicker")
  local menu = H.read(root .. "/share/tamlinux/menu/default.jsonc")
  H.contains(menu, "tam-capture-color")
  H.not_contains(menu, "hyprpicker")
  H.eq(H.read(root .. "/share/tamlinux/README"), H.read(ROOT .. "/src/desktop/README"))
  H.eq(H.read(root .. "/share/tamlinux/plugins/README"),
    H.read(ROOT .. "/src/desktop/plugins/README"))
  H.eq(#H.find(root .. "/share/tamlinux", "README.md"), 0)
  H.ok(not H.exists(root .. "/share/tamlinux/assets/fonts/source.ttf"))
  H.ok(H.isfile(root .. "/share/fonts/truetype/TamlinuxIcons.ttf"))
  H.eq(#H.find(root .. "/share/tamlinux", "*.pyc"), 0)
  H.eq(#H.find(root .. "/share/tamlinux/assets/themes", "vscode.json"), 0)
  H.ok(not H.exists(root .. "/share/systemd/user/tamlinux-shell.service"))
  local unit = H.read(root .. "/share/systemd/user/tamlinux-dock.service")
  H.contains(unit, "/usr/lib/tamlinux/current/share/tamlinux/shell/host/dock_start.py")
  H.not_contains(unit, tmp)
  H.not_contains(unit, "/nix/store/")
  local r = H.run({ root .. "/bin/tam-menu", "--help" }, { cwd = "/", timeout = 30 })
  H.eq(r.code, 0, r.err)
  H.eq((H.read(root .. "/share/tamlinux/version"):gsub("%s+$", "")), "0.7.11")
  H.eq((H.read(root .. "/share/tamlinux/cultivar"):gsub("%s+$", "")), "Northern Torch")
end)

T("reproducible data", function()
  local tmp = H.tmpdir("stem-repro")
  local function contents(sub)
    local stage = tmp .. sub
    payload_install(stage)
    local r = H.run({ "find", stage .. CURRENT, "-type", "f", "-print" },
      { timeout = 60 })
    H.eq(r.code, 0, r.err)
    local out = {}
    for _, p in ipairs(H.splitlines(r.out)) do
      out[p:sub(#(stage .. CURRENT) + 2)] = H.sha256(p)
    end
    return out
  end
  H.eq(contents("/a"), contents("/b"))
end)

T("bad prefix", function()
  for _, prefix in ipairs({ "relative", "/usr/../etc", "/usr/./lib" }) do
    local r = inst("install", { prefix = prefix, stage = "/unused",
      version = "0.7.11", name = "Northern Torch" })
    H.eq(r.ok, false, prefix)
    H.eq(r.error, "ValueError", prefix)
  end
end)

T("validate cultivar", function()
  for _, c in ipairs({
    { "0.7.11", "Northern Torch" }, { "0.6.42", "KBN WB" }, { "0.8.0", "Stubby" },
    { "1.0.0", "Craftsbury Flats" }, { "0.1.0", "Development" },
  }) do
    local r = inst("validate", { version = c[1], name = c[2] })
    H.eq(r.ok, true, c[1] .. "/" .. c[2])
  end
  for _, c in ipairs({
    { "0.7.3", "KBN WB" }, { "0.8.0", "Northern Torch" }, { "1.4.0", "Northern Torch" },
    { "0.7.3", "" }, { "invalid", "Northern Torch" },
  }) do
    local r = inst("validate", { version = c[1], name = c[2] })
    H.eq(r.ok, false, c[1] .. "/" .. c[2])
    H.eq(r.error, "ValueError", c[1] .. "/" .. c[2])
  end
end)
