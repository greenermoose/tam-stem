--- Runtime parsing/resolution must use actual paths and omit secret values.
local H = require("harness")
local P = require("pydriver")

local ROOT = H.ROOT
local SCRIPT = ROOT .. "/tools/collect-session-runtime.py"

local T = H.suite("test_session_runtime_collector")

local PRE = [==[
import importlib.util, json, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("runtime", "SCRIPTPATH")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
]==]
PRE = (PRE:gsub("SCRIPTPATH", SCRIPT))

local function rc(body, args)
  return P.eval(PRE .. 'prog = json.loads(sys.stdin.read() or "{}")\n'
    .. 'if isinstance(prog, list): prog = {}\n' .. body,
    { cwd = ROOT, input = H.json_encode(args or {}) })
end

T("environment never copies credentials or inherited values", function()
  local out = rc([==[
values, names = m.environment(b'HOME=/home/alex\0TOKEN=private\0OMARCHY_SECRET=private\0PATH=/owned/bin:/usr/bin\0')
emit({"values": values, "names": names})
]==])
  H.eq(out.values, { HOME = "/home/alex", PATH = "/owned/bin:/usr/bin" })
  H.eq(out.names, { "OMARCHY_SECRET" })
  H.not_contains(H.json_encode(out.values) .. H.json_encode(out.names), "private")
end)

T("maps separates real paths spaces deleted files and anonymous objects", function()
  local out = rc([==[
result = m.mapped_paths('a-b r-xp 0 00:00 1 /opt/Qt library.so\na-b r--p 0 00:00 1 /opt/Qt library.so\na-b rw-p 0 00:00 0 [heap]\na-b rw-p 0 00:00 0\na-b r--p 0 00:00 1 /old/provider.so (deleted)\n')
emit({"result": result})
]==])
  H.eq(out.result, { "/old/provider.so (deleted)", "/opt/Qt library.so" })
end)

T("resolution detects an executable shadowing selected package", function()
  local tmp = H.tmpdir("runtime-resolve")
  H.mkdirp(tmp .. "/selected/bin")
  H.mkdirp(tmp .. "/other")
  for _, d in ipairs({ tmp .. "/selected/bin", tmp .. "/other" }) do
    H.write(d .. "/tam-shell", "#!/bin/sh\n")
    H.chmod("700", d .. "/tam-shell")
  end
  local path = tmp .. "/other:" .. tmp .. "/selected/bin"
  local out = rc([==[
result = m.resolve_commands(["tam-shell"], prog["path"], Path(prog["selected"]))
emit({"matches": result[0]["matchesSelected"]})
]==], { path = path, selected = tmp .. "/selected" })
  H.eq(out.matches, false)
  H.run({ "rm", "--", tmp .. "/other/tam-shell" })
  H.symlink(tmp .. "/selected/bin/tam-shell", tmp .. "/other/tam-shell")
  out = rc([==[
result = m.resolve_commands(["tam-shell"], prog["path"], Path(prog["selected"]))
emit({"matches": result[0]["matchesSelected"]})
]==], { path = path, selected = tmp .. "/selected" })
  H.eq(out.matches, true)
end)

T("broken resource links are reported with identity", function()
  local tmp = H.tmpdir("runtime-ident")
  H.symlink("/missing/font.ttf", tmp .. "/font")
  local out = rc([==[
result = m.file_identity(Path(prog["path"]))
emit({"result": result})
]==], { path = tmp .. "/font" })
  H.eq(out.result.present, false)
  H.eq(out.result.link, "/missing/font.ttf")
end)

T("plugin payload follows selected manifests not a fixed count", function()
  local tmp = H.tmpdir("runtime-plugins")
  local out = rc([==[
import os as _os
root = Path(prog["root"])
selected = root / "selected"
installed = root / "installed"
for index in range(9):
    for base in (selected, installed):
        (base / ("fred.p%d" % index)).mkdir(parents=True)
        (base / ("fred.p%d" % index) / "manifest.json").write_text('{"id": %d}' % index)
records, extra = m.plugin_payload(selected, installed)
first = {"count": len(records), "extra": extra,
         "all_match": all(row["matchesSelected"] for row in records)}
(installed / "fred.p8/manifest.json").unlink()
records, _ = m.plugin_payload(selected, installed)
second = [r for r in records if r["id"] == "fred.p8"][0]["matchesSelected"]
(installed / "fred.p8/manifest.json").write_text('{"id": 8}')
(installed / "fred.extra").mkdir()
(installed / "fred.extra/manifest.json").write_text("{}")
_, extra2 = m.plugin_payload(selected, installed)
emit({"first": first, "second": second, "extra2": extra2})
]==], { root = tmp })
  H.eq(out.first.count, 9)
  H.eq(out.first.extra, {})
  H.eq(out.first.all_match, true)
  H.eq(out.second, false)
  H.eq(out.extra2, { "fred.extra" })
end)

T("qml path accepts managed alias only when it resolves to selected modules", function()
  local tmp = H.tmpdir("runtime-qml")
  H.mkdirp(tmp .. "/modules")
  H.symlink(tmp .. "/modules", tmp .. "/managed")
  local out = rc([==[
selected = Path(prog["root"]) / "modules"
emit({"alias": m.module_root_matches(str(Path(prog["root"]) / "managed"), selected),
      "other": m.module_root_matches(str(Path(prog["root"]) / "other"), selected)})
]==], { root = tmp })
  H.eq(out.alias, true)
  H.eq(out.other, false)
end)

T("unit properties do not copy unrequested environment", function()
  local out = rc([==[
result = m.properties("MainPID=12\nEnvironment=API_TOKEN=secret\nActiveState=active\n")
emit({"result": result})
]==])
  H.eq(out.result, { MainPID = "12", ActiveState = "active" })
end)

T("wm instances preserve escaped names and ignore non units", function()
  local out = rc([==[
result = m.wm_units("wayland-wm@Hyprland.service loaded active running Main service\n"
"wayland-wm@tamlinux\\x2dhyprland.desktop.service loaded inactive dead Main service\n"
"wayland-wm@Hyprland.service loaded active running Duplicate\n"
"tamlinux-shell.service loaded active running Shell\n"
"2 loaded units listed.\n")
emit({"result": result})
]==])
  H.eq(out.result, { "wayland-wm@Hyprland.service",
    "wayland-wm@tamlinux\\x2dhyprland.desktop.service" })
end)

T("absent bus owner is not activated", function()
  local out = rc([==[
from unittest.mock import patch
with patch.object(m, "command", return_value={"exit": 1, "stdout": "", "stderr": ""}) as call:
    result = m.bus_owner("org.freedesktop.secrets")
    emit({"result": result, "calls": call.call_count,
          "argv": call.call_args.args[0]})
]==])
  H.eq(out.result, { exit = 1, name = "org.freedesktop.secrets" })
  H.eq(out.calls, 1)
  H.contains(table.concat(out.argv, " "), "GetNameOwner")
end)

local function graphics(args)
  return rc([==[
layers = {"DP-1": {"levels": {"0": [
    {"pid": 12, "w": 1920, "h": 1080, "namespace": name}
    for name in ["tamlinux-bar-DP-1-0", "tamlinux-background", "tamlinux-notifications"]]}}}
renderer = prog.get("renderer", "AMD Radeon Graphics (radeonsi, renoir, ACO)")
log = "qt.rhi.general: OpenGL VENDOR: AMD RENDERER: " + renderer + " VERSION: 4.6 Mesa"
mode = prog.get("mode", "hardware")
env = prog.get("env", {})
if prog.get("missing") == "log" or prog.get("missing") == "all":
    log = ""
if prog.get("missing") == "layers" or prog.get("missing") == "all":
    layers = {}
pid = prog.get("pid", 12)
outputs = prog.get("outputs", ["DP-1"])
tokens = tuple(prog.get("tokens", []))
notify = prog.get("notify", True)
if prog.get("other_renderer"):
    log = "OpenGL VENDOR: AMD RENDERER: radeonsi VERSION: 4.6"
if prog.get("other_layers"):
    layers = {"DP-1": {"levels": {"0": [{"pid": 12, "w": 1, "h": 1,
             "namespace": "tamlinux-background"}]}}}
if prog.get("context_error"):
    log = "EGL not available\nOpenGL VENDOR: AMD RENDERER: radeonsi VERSION: 4.6"
r = m.graphics_evidence(pid, env, log, layers, outputs, mode, tokens, notify)
emit({"passed": bool(r.get("passed")),
      "checks": {k: bool(v) for k, v in r.get("checks", {}).items()},
      "software": bool(r.get("softwareRendererObserved")),
      "hardware": bool(r.get("hardwareRendererObserved"))})
]==], args or {})
end

T("hardware requires context and all surfaces", function()
  H.eq(graphics({}).passed, true)
  H.eq(graphics({ missing = "all" }).passed, false)
  H.eq(graphics({ pid = 99, other_renderer = true, other_layers = true }).passed, false)
end)

T("software vm is explicitly distinct from hardware", function()
  H.eq(graphics({ renderer = "llvmpipe (LLVM 21)" }).passed, false)
  local vm = graphics({ renderer = "llvmpipe (LLVM 21)", mode = "vm" })
  H.eq(vm.passed, true)
  H.eq(vm.software, true)
  H.eq(vm.hardware, false)
  H.eq(graphics({}).hardware, true)
  for _, key in ipairs({ "QT_QUICK_BACKEND", "LIBGL_ALWAYS_SOFTWARE", "QSG_RHI_BACKEND" }) do
    H.eq(graphics({ env = { [key] = "software" } }).passed, false, key)
  end
end)

T("context error is not hidden by later renderer", function()
  local out = graphics({ context_error = true, missing = "layers",
    outputs = {}, tokens = { "renoir" }, notify = false })
  H.eq(out.checks.noContextErrors, false)
  H.eq(out.checks.rendererMatches, false)
end)
