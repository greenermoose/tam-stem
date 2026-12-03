--- Opt-in proof of a GTK 4.20+ media query in a private compositor.
--
-- The probe changes GtkSettings directly. It does not prove portal propagation,
-- personal CSS integration, application coverage or safe installed theme changes.
local H = require("harness")
local FX = require("theme_fixture")

local ROOT = H.ROOT
local DESKTOP = ROOT .. "/src/desktop"

local T = H.suite("test_gtk4_media_probe")

H.skip_unless(os.getenv("TAMLINUX_GTK_PROOF") == "1", "opt-in headless GTK proof")

local function split_ws(s)
  local out = {}
  for w in s:gmatch("%S+") do out[#out + 1] = w end
  return out
end

T("generated palette changes in running libadwaita window", function()
  for _, command in ipairs({ "sway", "cc", "pkg-config" }) do
    if not H.which(command) then H.skip(command .. " is unavailable") end
  end
  if H.run({ "pkg-config", "--atleast-version=4.20", "gtk4" }).code ~= 0 then
    H.skip("GTK 4.20 or newer is unavailable")
  end
  local flags = H.run({ "pkg-config", "--cflags", "--libs", "libadwaita-1" })
  if flags.code ~= 0 then H.skip("libadwaita development files are unavailable") end
  local tokens = H.toml_decode(H.read(DESKTOP .. "/assets/tamarack.toml"))
  local fx = FX.new()
  local styles = {}
  for _, variant in ipairs({ "dark", "light" }) do
    fx:call("set", { "tamarack-" .. variant })
    styles[variant] = H.read(fx.current .. "/theme/gtk4.css")
  end
  local tmp = H.tmpdir("tamlinux-gtk-media")
  local runtime = tmp .. "/run"
  H.mkdirp(runtime)
  H.chmod("700", runtime)
  local home = tmp .. "/home"
  H.mkdirp(home)
  local config = tmp .. "/config"
  H.mkdirp(config .. "/gtk-4.0")
  local css = ""
  for _, mode in ipairs({ "dark", "light" }) do
    css = css .. "@media (prefers-color-scheme: " .. mode .. ") {\n" .. styles[mode] .. "\n}\n"
  end
  H.write(config .. "/gtk-4.0/gtk.css", css)
  local binary = tmp .. "/probe"
  local cc = { "cc", "-Wno-deprecated-declarations",
    ROOT .. "/tests/fixtures/gtk4_media_probe.c", "-o", binary }
  for _, f in ipairs(split_ws(flags.out)) do cc[#cc + 1] = f end
  local r = H.run(cc, { timeout = 30 })
  H.eq(r.code, 0, r.err)
  H.write(tmp .. "/sway.conf", "output HEADLESS-1 resolution 320x240\n")
  local env = {
    HOME = home, XDG_CONFIG_HOME = config, XDG_RUNTIME_DIR = runtime,
    PATH = os.getenv("PATH") or "/usr/bin", WLR_BACKENDS = "headless",
    WLR_LIBINPUT_NO_DEVICES = "1", WLR_RENDERER = "pixman", GDK_BACKEND = "wayland",
    GSETTINGS_BACKEND = "memory", GSK_RENDERER = "cairo",
  }
  local comp = H.spawn({ "sway", "-c", tmp .. "/sway.conf" }, { env = env })
  local function cleanup()
    comp:cleanup()
  end
  local deadline = H.now() + 10
  local socket = nil
  while H.now() < deadline and comp:alive() do
    for _, p in ipairs(H.find(runtime, "wayland-*")) do
      if p:sub(-5) ~= ".lock" then socket = p:match("([^/]*)$") break end
    end
    if socket then break end
    H.sleep(0.1)
  end
  if not socket then
    local out, err = comp:output()
    cleanup()
    error("headless compositor did not start: " .. (out .. err):sub(-1000))
  end
  env.WAYLAND_DISPLAY = socket
  local ok, err = pcall(function()
    local result = H.run({ binary }, { env = env, timeout = 10 })
    H.eq(result.code, 0, result.err)
    local rows = H.splitlines(result.out)
    H.eq(#rows, 2, result.err)
    for i, variant in ipairs({ "dark", "light" }) do
      local actual = {}
      for w in rows[i]:gmatch("%S+") do actual[#actual + 1] = tonumber(w) end
      local color = tokens[variant].foreground
      local expected = {}
      for _, o in ipairs({ 2, 4, 6 }) do
        expected[#expected + 1] = tonumber(color:sub(o, o + 1), 16) / 255
      end
      expected[#expected + 1] = 1.0
      H.eq(#actual, 4)
      for j = 1, 4 do
        H.almost_eq(actual[j], expected[j], 3, variant)
      end
    end
  end)
  cleanup()
  if not ok then error(err, 0) end
end)
