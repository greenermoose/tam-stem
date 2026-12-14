--- Runtime parsing/resolution must use actual paths and omit secret values.
local H = require("harness")

local ROOT = H.ROOT
local HOME = os.getenv("HOME") or ""
package.path = ROOT .. "/../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local SCRIPT = ROOT .. "/tools/collect-session-runtime.lua"

local function load_collector()
  local src = assert(H.read(SCRIPT))
  src = src:gsub("^#![^\n]*\n", "\n")
  local chunk, err = loadstring(src, "@" .. SCRIPT)
  assert(chunk, err)
  return chunk("__tam_collect_session_runtime_module__")
end

local m = load_collector()

local T = H.suite("test_session_runtime_collector")

T("environment never copies credentials or inherited values", function()
  local values, names = m.environment("HOME=/home/alex\0TOKEN=private\0OMARCHY_SECRET=private\0PATH=/owned/bin:/usr/bin\0")
  H.eq(values, { HOME = "/home/alex", PATH = "/owned/bin:/usr/bin" })
  H.eq(names, { "OMARCHY_SECRET" })
  H.not_contains(H.json_encode(values) .. H.json_encode(names), "private")
end)

T("maps separates real paths spaces deleted files and anonymous objects", function()
  local result = m.mapped_paths("a-b r-xp 0 00:00 1 /opt/Qt library.so\n"
    .. "a-b r--p 0 00:00 1 /opt/Qt library.so\n"
    .. "a-b rw-p 0 00:00 0 [heap]\n"
    .. "a-b rw-p 0 00:00 0\n"
    .. "a-b r--p 0 00:00 1 /old/provider.so (deleted)\n")
  H.eq(result, { "/old/provider.so (deleted)", "/opt/Qt library.so" })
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
  local res1 = m.resolve_commands({ "tam-shell" }, path, tmp .. "/selected")
  H.eq(res1[1].matchesSelected, false)
  H.run({ "rm", "--", tmp .. "/other/tam-shell" })
  H.symlink(tmp .. "/selected/bin/tam-shell", tmp .. "/other/tam-shell")
  local res2 = m.resolve_commands({ "tam-shell" }, path, tmp .. "/selected")
  H.eq(res2[1].matchesSelected, true)
end)

T("broken resource links are reported with identity", function()
  local tmp = H.tmpdir("runtime-ident")
  H.symlink("/missing/font.ttf", tmp .. "/font")
  local result = m.file_identity(tmp .. "/font")
  H.eq(result.present, false)
  H.eq(result.link, "/missing/font.ttf")
end)

T("plugin payload follows selected manifests not a fixed count", function()
  local tmp = H.tmpdir("runtime-plugins")
  local selected = tmp .. "/selected"
  local installed = tmp .. "/installed"
  for index = 0, 8 do
    for _, base in ipairs({ selected, installed }) do
      H.mkdirp(base .. "/fred.p" .. index)
      H.write(base .. "/fred.p" .. index .. "/manifest.json", string.format('{"id": %d}', index))
    end
  end
  local records, extra = m.plugin_payload(selected, installed)
  H.eq(#records, 9)
  H.eq(extra, {})
  for _, row in ipairs(records) do H.eq(row.matchesSelected, true) end

  os.remove(installed .. "/fred.p8/manifest.json")
  local records2 = m.plugin_payload(selected, installed)
  local p8 = nil
  for _, row in ipairs(records2) do if row.id == "fred.p8" then p8 = row end end
  H.eq(p8.matchesSelected, false)

  H.write(installed .. "/fred.p8/manifest.json", '{"id": 8}')
  H.mkdirp(installed .. "/fred.extra")
  H.write(installed .. "/fred.extra/manifest.json", "{}")
  local _, extra2 = m.plugin_payload(selected, installed)
  H.eq(extra2, { "fred.extra" })
end)

T("qml path accepts managed alias only when it resolves to selected modules", function()
  local tmp = H.tmpdir("runtime-qml")
  H.mkdirp(tmp .. "/modules")
  H.symlink(tmp .. "/modules", tmp .. "/managed")
  local selected = tmp .. "/modules"
  H.eq(m.module_root_matches(tmp .. "/managed", selected), true)
  H.eq(m.module_root_matches(tmp .. "/other", selected), false)
end)

T("unit properties do not copy unrequested environment", function()
  local result = m.properties("MainPID=12\nEnvironment=API_TOKEN=secret\nActiveState=active\n")
  H.eq(result, { MainPID = "12", ActiveState = "active" })
end)

T("wm instances preserve escaped names and ignore non units", function()
  local result = m.wm_units("wayland-wm@Hyprland.service loaded active running Main service\n"
    .. "wayland-wm@tamlinux\\x2dhyprland.desktop.service loaded inactive dead Main service\n"
    .. "wayland-wm@Hyprland.service loaded active running Duplicate\n"
    .. "tamlinux-shell.service loaded active running Shell\n"
    .. "2 loaded units listed.\n")
  H.eq(result, { "wayland-wm@Hyprland.service",
    "wayland-wm@tamlinux\\x2dhyprland.desktop.service" })
end)

T("absent bus owner is not activated", function()
  local calls = 0
  local last_argv = nil
  local orig = m.command
  m.command = function(argv)
    calls = calls + 1
    last_argv = argv
    return { exit = 1, stdout = "", stderr = "" }
  end
  local result = m.bus_owner("org.freedesktop.secrets")
  m.command = orig
  H.eq(result, { exit = 1, name = "org.freedesktop.secrets" })
  H.eq(calls, 1)
  H.contains(table.concat(last_argv, " "), "GetNameOwner")
end)

local function graphics(args)
  args = args or {}
  local layers = {
    ["DP-1"] = {
      levels = {
        ["0"] = {
          { pid = 12, w = 1920, h = 1080, namespace = "tamlinux-bar-DP-1-0" },
          { pid = 12, w = 1920, h = 1080, namespace = "tamlinux-background" },
          { pid = 12, w = 1920, h = 1080, namespace = "tamlinux-notifications" },
        },
      },
    },
  }
  local renderer = args.renderer or "AMD Radeon Graphics (radeonsi, renoir, ACO)"
  local log = "qt.rhi.general: OpenGL VENDOR: AMD RENDERER: " .. renderer .. " VERSION: 4.6 Mesa"
  local mode = args.mode or "hardware"
  local env = args.env or {}
  if args.missing == "log" or args.missing == "all" then log = "" end
  if args.missing == "layers" or args.missing == "all" then layers = {} end
  local pid = args.pid or 12
  local outputs = args.outputs or { "DP-1" }
  local tokens = args.tokens or {}
  local notify = args.notify
  if notify == nil then notify = true end
  if args.other_renderer then
    log = "OpenGL VENDOR: AMD RENDERER: radeonsi VERSION: 4.6"
  end
  if args.other_layers then
    layers = { ["DP-1"] = { levels = { ["0"] = { { pid = 12, w = 1, h = 1, namespace = "tamlinux-background" } } } } }
  end
  if args.context_error then
    log = "EGL not available\nOpenGL VENDOR: AMD RENDERER: radeonsi VERSION: 4.6"
  end
  local r = m.graphics_evidence(pid, env, log, layers, outputs, mode, tokens, notify)
  return {
    passed = r.passed,
    checks = r.checks,
    software = r.softwareRendererObserved,
    hardware = r.hardwareRendererObserved,
  }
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
  local out = graphics({
    context_error = true, missing = "layers",
    outputs = {}, tokens = { "renoir" }, notify = false,
  })
  H.eq(out.checks.noContextErrors, false)
  H.eq(out.checks.rendererMatches, false)
end)
