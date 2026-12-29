-- Native feasibility CLI checks; no DRM device or session is contacted.
local HOME = os.getenv("HOME") or ""
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local ffi = require("ffi")
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local pty = require("tam_test.pty")
local json = require("tam.json")
local posix = require("tam.posix")
local suite = T.suite("tam-monitor native_cli")

local FIXTURE_BIN = "./build/tam-monitor-fixture"
local PRODUCT_BIN = "./build/tam-monitor"

local function run_cli(args, opts)
  opts = opts or {}
  local exe = opts.fixture == false and PRODUCT_BIN or FIXTURE_BIN
  local argv = { exe }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  return P.run(argv, { env = opts.env, clear_env = opts.env ~= nil, timeout = 5 })
end

local function make_console_fixture(tmp, modes, drm_device)
  modes = modes or "DP-1=2560x1440,DP-2=1920x1080,HDMI-A-1=1920x1080"
  if drm_device == nil then drm_device = true end
  local fb = tmp .. "/graphics/fb0"
  H.mkdirp(fb .. "/device/drm/card1")
  H.write(fb .. "/name", "amdgpudrmfb\n")
  H.write(fb .. "/virtual_size", "2560,1440\n")
  H.mkdirp(tmp .. "/dev/dri")
  local var = ffi.new("uint32_t[40]")
  var[0], var[1], var[2], var[3] = 1920, 1080, 2560, 1440
  var[6] = 32
  H.write(tmp .. "/dev/fb0", ffi.string(var, 160))
  if drm_device then H.write(tmp .. "/dev/dri/card1", "") end
  local env = H.ambient_env()
  env.TAM_MONITOR_FIXTURE_GRAPHICS = tmp .. "/graphics"
  env.TAM_MONITOR_FIXTURE_DEV = tmp .. "/dev"
  env.TAM_MONITOR_FIXTURE_DRM = tmp .. "/drm"
  env.TAM_MONITOR_FIXTURE_CONSOLE_MODES = modes
  return env
end

local function fb_size(tmp)
  local data = H.read(tmp .. "/dev/fb0")
  local var = ffi.new("uint32_t[40]")
  ffi.copy(var, data, 160)
  return tonumber(var[0]), tonumber(var[1])
end

suite.test("shared crtc and framebuffer", function()
  local p = run_cli({ "inspect", "--fd", "42", "--keep", "DP-1", "--json" })
  T.eq(p.code, 0, p.stderr)
  local data = json.decode(p.stdout)
  T.eq(data.driver, 'fixture"driver\\')
  T.eq(data.read_only, true)
  T.eq(data.restorable, false)
  T.eq(data.analysis, {
    validated_by_kernel = false, keep = 100,
    detach = { 101, 102 }, disable_crtcs = { 11 }, disable_planes = { 201 },
  })
  T.eq(data.connectors[1].object.properties[1].value, "10")
end)

suite.test("other retained output", function()
  local p = run_cli({ "inspect", "--fd", "42", "--keep", "HDMI-A-1", "--json" })
  T.eq(json.decode(p.stdout).analysis.disable_crtcs, { 10 })
end)

suite.test("missing selection", function()
  local p = run_cli({ "inspect", "--fd", "42", "--keep", "missing", "--json" })
  T.eq(p.code, 1)
  T.eq(json.decode(p.stdout).ok, false)
end)

suite.test("errors are machine readable", function()
  for _, args in ipairs({
    {}, { "list", "--bad" }, { "inspect" }, { "inspect", "--fd", "-1" },
    { "inspect", "--fd", "999999999999999999999999" },
    { "inspect", "--fd", "12x" }, { "inspect", "--fd", "" },
    { "inspect", "--fd", "42", "--fd", "43" },
    { "inspect", "--fd", "42", "--keep" },
    { "inspect", "--fd", "42", "--keep", "" },
    { "inspect", "--fd", "42", "--keep", string.rep("x", 100) },
    { "keep" }, { "keep", "DP-1" }, { "keep", "DP-1", "--shell", "--seconds", "5" },
    { "blank", "--card", "1" }, { "wake", "DP-1", "--all" },
  }) do
    local full = {}
    for _, a in ipairs(args) do full[#full + 1] = a end
    full[#full + 1] = "--json"
    local p = run_cli(full)
    T.eq(p.code, 1, table.concat(args, " "))
    T.eq(json.decode(p.stdout).ok, false, table.concat(args, " "))
  end
end)

suite.test("real backend rejects non-drm descriptor", function()
  -- Use /bin/sh to open /dev/null on fd 3 and pass --fd 3 to tam-monitor.
  local p = P.run({ "/bin/sh", "-c", 'exec 3</dev/null; exec "$1" inspect --fd 3 --json', "_", PRODUCT_BIN }, { timeout = 5 })
  T.eq(p.code, 1)
  T.eq(json.decode(p.stdout).ok, false)
end)

suite.test("help is explicit about lifetime", function()
  local p = run_cli({ "--help" }, { fixture = false })
  T.eq(p.code, 0)
  T.contains(p.stdout, "does not blank any monitor")
end)

suite.test("version matches header", function()
  local header = H.read("version.h")
  local version = assert(header:match('TAM_MONITOR_VERSION%s+"([^"]+)"'))
  H.match(version, "^%d+%.%d+%.%d+$")
  for _, flag in ipairs({ "--version", "-v" }) do
    local p = run_cli({ flag }, { fixture = false })
    T.eq(p.code, 0, p.stderr)
    T.eq(p.stdout, "tam-monitor " .. version .. "\n")
  end
end)

suite.test("console size reports area and views", function()
  T.with_tempdir(function(tmp)
    local env = make_console_fixture(tmp)
    local p = run_cli({ "console-size", "--json" }, { env = env })
    T.eq(p.code, 0, p.stderr)
    local data = json.decode(p.stdout)
    T.eq({ data.width, data.height }, { 1920, 1080 })
    T.eq({ data.max_width, data.max_height }, { 2560, 1440 })
    T.eq({ data.card, data.modes_from, data.changed }, { 1, "drm", false })
    local views = {}
    for _, o in ipairs(data.outputs) do views[o.connector] = o.view end
    T.eq(views, { ["DP-1"] = "partial", ["DP-2"] = "full", ["HDMI-A-1"] = "full" })
    p = run_cli({ "console-size" }, { env = env })
    T.contains(p.stdout, "console uses the top-left 1920x1080")
  end)
end)

suite.test("console size fits one monitor then all", function()
  T.with_tempdir(function(tmp)
    local env = make_console_fixture(tmp)
    local p = run_cli({ "console-size", "DP-1", "--json" }, { env = env })
    T.eq(p.code, 0, p.stdout .. p.stderr)
    local data = json.decode(p.stdout)
    T.ok(data.changed and data.verified)
    local w, h = fb_size(tmp)
    T.eq({ w, h }, { 2560, 1440 })
    local views = {}
    for _, o in ipairs(data.outputs) do views[o.connector] = o.view end
    T.eq(views, { ["DP-1"] = "full", ["DP-2"] = "cropped", ["HDMI-A-1"] = "cropped" })
    p = run_cli({ "console-size", "card1-DP-1", "--json" }, { env = env })
    T.eq(json.decode(p.stdout).changed, false)
    p = run_cli({ "console-size", "--all" }, { env = env })
    T.eq(p.code, 0, p.stderr)
    T.contains(p.stdout, "Console area set to 1920x1080")
    w, h = fb_size(tmp)
    T.eq({ w, h }, { 1920, 1080 })
    p = run_cli({ "console-size", "2048x1152", "--json" }, { env = env })
    T.eq(p.code, 0, p.stdout)
    w, h = fb_size(tmp)
    T.eq({ w, h }, { 2048, 1152 })
  end)
end)

suite.test("console size all ignores dark monitors", function()
  T.with_tempdir(function(tmp)
    local env = make_console_fixture(tmp, "DP-1=2560x1440,DP-2=0x0,HDMI-A-1=0x0")
    local p = run_cli({ "console-size", "--all", "--json" }, { env = env })
    T.eq(p.code, 0, p.stdout)
    local w, h = fb_size(tmp)
    T.eq({ w, h }, { 2560, 1440 })
    p = run_cli({ "console-size", "HDMI-A-1", "--json" }, { env = env })
    T.eq(p.code, 1)
    T.eq(json.decode(p.stdout).code, 6)
  end)
end)

suite.test("console size refuses bad or oversized requests", function()
  T.with_tempdir(function(tmp)
    local env = make_console_fixture(tmp)
    for _, case in ipairs({
      { { "3840x2160" }, 3 }, { { "2561x1440" }, 3 }, { { "32x32" }, 1 },
      { { "2560x" }, 1 }, { { "2560" }, 1 }, { { "0x0" }, 1 }, { { "99999x1" }, 1 },
      { { "missing" }, 6 }, { { "DP-1", "DP-2" }, 1 }, { { "--all", "DP-1" }, 1 },
      { { "--fb" }, 1 }, { { "--fb", "32" }, 1 }, { { "--bogus" }, 1 },
      { { "--fb", "1" }, 6 }, { { "a/b" }, 1 },
    }) do
      local argv = { "console-size" }
      for _, a in ipairs(case[1]) do argv[#argv + 1] = a end
      argv[#argv + 1] = "--json"
      local p = run_cli(argv, { env = env })
      T.eq(p.code, 1, p.stdout)
      local data = json.decode(p.stdout)
      T.eq(data.ok, false)
      T.eq(data.code, case[2])
    end
    local w, h = fb_size(tmp)
    T.eq({ w, h }, { 1920, 1080 })
  end)
end)

suite.test("console size without device access", function()
  if posix.geteuid() == 0 then T.skip("root bypasses file modes") end
  T.with_tempdir(function(tmp)
    local env = make_console_fixture(tmp)
    H.chmod("444", tmp .. "/dev/fb0")
    local p = run_cli({ "console-size", "DP-1" }, { env = env })
    T.eq(p.code, 1)
    T.contains(p.stderr, "needs write access")
    T.contains(p.stderr, "sudo ")
    T.contains(p.stderr, "console-size DP-1")
    p = run_cli({ "console-size", "DP-1", "--json" }, { env = env })
    T.eq(json.decode(p.stdout).code, 8)
    H.chmod("000", tmp .. "/dev/fb0")
    p = run_cli({ "console-size", "--json" }, { env = env })
    T.eq(p.code, 0, p.stdout)
    local data = json.decode(p.stdout)
    T.eq(data.width, json.null)
    T.eq(data.max_width, 2560)
    for _, o in ipairs(data.outputs) do T.eq(o.view, "unknown") end
  end)
end)

suite.test("console size falls back to sysfs modes", function()
  T.with_tempdir(function(tmp)
    local env = make_console_fixture(tmp, nil, false)
    for _, spec in ipairs({
      { "card1-DP-1", "connected", "enabled", "2560x1440" },
      { "card1-DP-2", "connected", "disabled", "1920x1080" },
      { "card1-HDMI-A-1", "disconnected", "disabled", "" },
    }) do
      local d = tmp .. "/drm/" .. spec[1]
      H.mkdirp(d)
      H.write(d .. "/status", spec[2] .. "\n")
      H.write(d .. "/enabled", spec[3] .. "\n")
      H.write(d .. "/modes", spec[4] ~= "" and (spec[4] .. "\n") or "")
    end
    local p = run_cli({ "console-size", "--json" }, { env = env })
    local data = json.decode(p.stdout)
    T.eq(data.modes_from, "sysfs")
    local conns = {}
    for _, o in ipairs(data.outputs) do conns[#conns + 1] = o.connector end
    T.eq(conns, { "DP-1" })
  end)
end)

suite.test("preview options reject before access", function()
  for _, args in ipairs({
    {}, { "--card", "64" }, { "--card", "-1" },
    { "--card", "1", "--keep", "DP-1", "--seconds", "0" },
    { "--card", "1", "--keep", "DP-1", "--seconds", "61" },
    { "--card", "1", "--keep", "", "--seconds", "1" },
    { "--card", "1", "--card", "2" }, { "--seconds", "2x" },
    { "--card", "1", "--keep", "DP-1", "--seconds", "1", "--fd", "42" },
  }) do
    local argv = { "preview" }
    for _, a in ipairs(args) do argv[#argv + 1] = a end
    argv[#argv + 1] = "--json"
    local p = run_cli(argv, { fixture = false })
    T.eq(p.code, 1)
    T.eq(json.decode(p.stdout).code, 1)
  end
end)

suite.test("preview refuses a pseudoterminal", function()
  local res = pty.capture({ PRODUCT_BIN, "preview", "--card", "0", "--keep", "DP-1", "--seconds", "1", "--json" }, { timeout = 3 })
  T.eq(res.code, 1)
  T.contains(res.output, '"ok":false')
  T.contains(res.output, '"code":9')
end)

suite.test("human output", function()
  local p = run_cli({ "inspect", "--fd", "42", "--keep", "DP-1" })
  T.eq(p.code, 0)
  T.contains(p.stdout, "detach 2 connectors")
  T.contains(p.stdout, "no display state changed")
end)

suite.test("wake reports a failed discovery as JSON when asked", function()
  T.with_tempdir(function(tmp)
    local env = H.ambient_env()
    env.TAM_MONITOR_FIXTURE_DRM = tmp .. "/none"
    env.TAM_MONITOR_FIXTURE_VT = "1"
    env.TAM_MONITOR_RUNTIME_DIR = tmp
    local p = run_cli({ "wake", "DP-1", "--json" }, { env = env })
    T.eq(p.code, 1)
    local data = json.decode(p.stdout)
    T.eq(data.ok, false)
    T.contains(data.error, "/none")
  end)
end)

return suite
