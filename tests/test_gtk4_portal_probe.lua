--- Opt-in GTK portal proof, with an isolated bus, display and dconf profile.
local H = require("harness")
local FX = require("theme_fixture")

local ROOT = H.ROOT
local DESKTOP = ROOT .. "/src/desktop"
local P = require("pydriver")

local T = H.suite("test_gtk4_portal_probe")

local FIXDIR = ROOT .. "/tests/fixtures"

local function portal_eval(body)
  return P.eval(body:gsub("FIXDIR", FIXDIR), { cwd = ROOT })
end

local function split_ws(s)
  local out = {}
  for w in s:gmatch("%S+") do out[#out + 1] = w end
  return out
end

T("kill stops being used from the fixed version", function()
  local out = portal_eval([==[
import importlib.util
spec = importlib.util.spec_from_file_location("portal_exit", "FIXDIR/portal_exit.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
cases = ["xdg-desktop-portal-hyprland v1.4.1\n", "xdg-desktop-portal-hyprland v1.4.9\n",
         "xdg-desktop-portal-hyprland v1.5.0\n", "xdg-desktop-portal-hyprland v1.10.2\n",
         "xdg-desktop-portal-hyprland v2.0.0\n"]
emit({"results": [m.exits_cleanly(t) for t in cases]})
]==])
  H.eq(out.results, { false, false, true, true, true })
end)

T("an unclear version keeps the kill", function()
  local out = portal_eval([==[
import importlib.util
spec = importlib.util.spec_from_file_location("portal_exit", "FIXDIR/portal_exit.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
emit({"results": [m.exits_cleanly(t) for t in ["", "xdg-desktop-portal-hyprland\n", "version unknown\n"]]})
]==])
  H.eq(out.results, { false, false, false })
end)

T("a missing portal reports no version", function()
  local out = portal_eval([==[
import importlib.util
from unittest.mock import patch
spec = importlib.util.spec_from_file_location("portal_exit", "FIXDIR/portal_exit.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
with patch.object(m, "PORTAL", "/nonexistent/portal"):
    emit({"text": m.installed_version_text()})
]==])
  H.eq(out.text, "")
end)

T("generated palette follows portal without restarting window", function()
  if os.getenv("TAMLINUX_GTK_PROOF") ~= "1" then
    H.skip("opt-in headless GTK proof")
  end
  for _, command in ipairs({ "sway", "grim", "cc", "pkg-config", "dbus-run-session",
    "dconf", "gsettings" }) do
    if not H.which(command) then H.skip(command .. " is unavailable") end
  end
  if not H.isfile("/usr/lib/xdg-desktop-portal") then
    H.skip("desktop portal is unavailable")
  end
  if H.run({ "pkg-config", "--atleast-version=4.20", "gtk4" }).code ~= 0 then
    H.skip("GTK 4.20 or newer is unavailable")
  end
  local flags = H.run({ "pkg-config", "--cflags", "--libs", "libadwaita-1" })
  if flags.code ~= 0 then H.skip("libadwaita development files are unavailable") end
  local tokens = H.toml_decode(H.read(DESKTOP .. "/assets/tamarack.toml"))
  local fx = FX.new()
  local styles = {}
  for _, mode in ipairs({ "dark", "light" }) do
    fx:call("set", { "tamarack-" .. mode })
    styles[mode] = H.read(fx.current .. "/theme/gtk4.css")
  end
  local tmp = H.tmpdir("tamlinux-portal-proof")
  for _, d in ipairs({ "run", "home", "config/gtk-4.0", "data", "cache" }) do
    H.mkdirp(tmp .. "/" .. d)
    H.chmod("700", tmp .. "/" .. d)
  end
  H.write(tmp .. "/profile", "user-db:tamprobe\n")
  local css = ""
  for _, mode in ipairs({ "dark", "light" }) do
    css = css .. "@media (prefers-color-scheme: " .. mode .. ") {\n" .. styles[mode] .. "\n}\n"
  end
  H.write(tmp .. "/config/gtk-4.0/gtk.css", css)
  local cc = { "cc", "-Wno-deprecated-declarations",
    ROOT .. "/tests/fixtures/gtk4_portal_probe.c", "-o", tmp .. "/probe" }
  for _, f in ipairs(split_ws(flags.out)) do cc[#cc + 1] = f end
  H.eq(H.run(cc, { timeout = 30 }).code, 0)
  H.write(tmp .. "/sway.conf", "output HEADLESS-1 resolution 320x240\n")
  local env = {
    HOME = tmp .. "/home", XDG_CONFIG_HOME = tmp .. "/config",
    XDG_RUNTIME_DIR = tmp .. "/run", XDG_DATA_HOME = tmp .. "/data",
    XDG_CACHE_HOME = tmp .. "/cache", DCONF_PROFILE = tmp .. "/profile",
    XDG_CURRENT_DESKTOP = "sway", PATH = "/usr/local/bin:/usr/bin:/bin",
    WLR_BACKENDS = "headless", WLR_LIBINPUT_NO_DEVICES = "1", WLR_RENDERER = "pixman",
    GDK_BACKEND = "wayland", GSK_RENDERER = "cairo",
  }
  local comp = H.spawn({ "sway", "-c", tmp .. "/sway.conf" }, { env = env })
  local function cleanup()
    comp:cleanup()
  end
  local deadline = H.now() + 10
  local socket = nil
  while H.now() < deadline and comp:alive() do
    for _, p in ipairs(H.find(tmp .. "/run", "wayland-*")) do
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
  local function color(mode)
    local value = tokens[mode].foreground
    local parts = {}
    for i = 2, 6, 2 do
      parts[#parts + 1] = string.format("%.3f", tonumber(value:sub(i, i + 1), 16) / 255)
    end
    return table.concat(parts, " ") .. " 1.000"
  end
  local ok, err = pcall(function()
    local r = H.run({ "dbus-run-session", "--", "python3",
      DESKTOP .. "/tests/fixtures/gtk4_portal_runner.py", tmp,
      color("dark"), color("light"), H.json_encode(tokens) },
      { env = env, timeout = 45 })
    H.eq(r.code, 0, r.out .. r.err)
    H.contains(r.out, "temporary database and dark-to-light portal change verified")
  end)
  cleanup()
  if not ok then error(err, 0) end
end)
