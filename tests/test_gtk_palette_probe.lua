--- Opt-in proof of generated GTK4 CSS in a private software-rendered compositor.
--
-- Run with TAMLINUX_GTK_PROOF=1. This is a feasibility test, not an installed
-- theme adapter or a proof of application-specific controls and preferences.
local H = require("harness")
local FX = require("theme_fixture")

local ROOT = H.ROOT
local DESKTOP = ROOT .. "/src/desktop"

local T = H.suite("test_gtk_palette_probe")

H.skip_unless(os.getenv("TAMLINUX_GTK_PROOF") == "1", "opt-in headless GTK proof")

local function split_ws(s)
  local out = {}
  for w in s:gmatch("%S+") do out[#out + 1] = w end
  return out
end

local function hex_bytes(hex)
  local out = {}
  for i = 2, #hex, 2 do out[#out + 1] = tonumber(hex:sub(i, i + 1), 16) end
  return out
end

local function launch_sway(tmp, extra_env)
  local runtime = tmp .. "/run"
  H.mkdirp(runtime)
  H.chmod("700", runtime)
  local home = tmp .. "/home"
  H.mkdirp(home)
  local config = tmp .. "/config"
  H.mkdirp(config .. "/gtk-4.0")
  H.write(tmp .. "/sway.conf", "output HEADLESS-1 resolution 320x240\n")
  local env = {
    HOME = home, XDG_CONFIG_HOME = config, XDG_RUNTIME_DIR = runtime,
    PATH = os.getenv("PATH") or "/usr/bin", WLR_BACKENDS = "headless",
    WLR_LIBINPUT_NO_DEVICES = "1", WLR_RENDERER = "pixman", GSK_RENDERER = "cairo",
  }
  if extra_env then for k, v in pairs(extra_env) do env[k] = v end end
  local comp = H.spawn({ "sway", "-c", tmp .. "/sway.conf" }, { env = env })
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
    comp:cleanup()
    error("headless compositor did not start: " .. (out .. err):sub(-1000))
  end
  return comp, env, socket, home, config, runtime
end

-- Parse a P6 PPM screenshot; returns width, height, pixel bytes.
local function parse_ppm(image)
  local w, h, e = image:match("^P6%s+(%d+)%s+(%d+)%s+255%s()")
  H.not_nil(w, "invalid PPM screenshot")
  w, h = tonumber(w), tonumber(h)
  local pixels = image:sub(e)
  H.eq(#pixels, w * h * 3)
  return w, h, pixels
end

local function count_match(pixels, r, g, b)
  local n = 0
  for i = 1, #pixels, 3 do
    if pixels:byte(i) == r and pixels:byte(i + 1) == g and pixels:byte(i + 2) == b then
      n = n + 1
    end
  end
  return n
end

local function region_pixels(pixels, width, x, y, w, h)
  H.ok(0 <= x and x + w <= width and y >= 0, "bounds")
  local out = {}
  for row = y, y + h - 1 do
    for col = x, x + w - 1 do
      local i = (row * width + col) * 3 + 1
      out[#out + 1] = string.char(pixels:byte(i), pixels:byte(i + 1), pixels:byte(i + 2))
    end
  end
  return table.concat(out), w, h
end

T("libadwaita window uses token colours", function()
  for _, command in ipairs({ "sway", "grim", "cc", "pkg-config" }) do
    if not H.which(command) then H.skip(command .. " is unavailable") end
  end
  local flags = H.run({ "pkg-config", "--cflags", "--libs", "libadwaita-1" })
  if flags.code ~= 0 then H.skip("libadwaita development files are unavailable") end
  local tokens = H.toml_decode(H.read(DESKTOP .. "/assets/tamarack.toml"))
  local fx = FX.new()
  local tmp = H.tmpdir("tamlinux-gtk-proof")
  local binary = tmp .. "/probe"
  local cc = { "cc", "-Wno-deprecated-declarations",
    ROOT .. "/tests/fixtures/gtk_palette_probe.c", "-o", binary }
  for _, f in ipairs(split_ws(flags.out)) do cc[#cc + 1] = f end
  H.eq(H.run(cc, { timeout = 30 }).code, 0)
  local comp, env, socket, home, config = launch_sway(tmp)
  env.WAYLAND_DISPLAY = socket
  env.GDK_BACKEND = "wayland"
  env.GSETTINGS_BACKEND = "memory"
  local ok, err = pcall(function()
    for _, variant in ipairs({ "dark", "light" }) do
      local colors = tokens[variant]
      fx:call("set", { "tamarack-" .. variant })
      H.write(config .. "/gtk-4.0/gtk.css",
        H.read(fx.current .. "/theme/gtk4.css"))
      local app = H.spawn({ binary }, { env = env })
      local app_ok, app_err = pcall(function()
        -- wait for the label line on stdout
        local deadline = H.now() + 10
        local line = nil
        while H.now() < deadline and app:alive() do
          local out = H.read(app.out_path)
          local first = out:match("^(.-)\n")
          if first then line = first break end
          H.sleep(0.1)
        end
        H.not_nil(line, "GTK app did not report a label")
        local actual = {}
        for w in line:gmatch("%S+") do actual[#actual + 1] = tonumber(w) end
        local function exp(key)
          local c = colors[key]
          local o = {}
          for i = 2, 6, 2 do o[#o + 1] = tonumber(c:sub(i, i + 1), 16) / 255 end
          o[#o + 1] = 1.0
          return o
        end
        local expected, button_expected = exp("foreground"), exp("background")
        H.eq(#actual, 31)
        for i = 1, 4 do H.almost_eq(actual[i], expected[i], 3, variant) end
        for i = 5, 8 do H.almost_eq(actual[i], button_expected[i - 4], 3, variant) end
        H.eq({ actual[13], actual[14], actual[15] }, { 1.0, 1.0, 1.0 },
          "entry selection or focus not active")
        local error_expected = exp("danger")
        for i = 16, 19 do H.almost_eq(actual[i], error_expected[i - 15], 3, variant) end
        for i = 28, 31 do H.almost_eq(actual[i], button_expected[i - 27], 3, variant) end
        local image = H.run({ "grim", "-o", "HEADLESS-1", "-t", "ppm", "-" },
          { env = env, timeout = 10 })
        H.eq(image.code, 0, image.err)
        local width, height, pixels = parse_ppm(image.out)
        local bg = hex_bytes(colors.background)
        H.greater(count_match(pixels, bg[1], bg[2], bg[3]), 320 * 240 / 2,
          "window background did not use token")
        local accent = hex_bytes(colors.accent)
        local function pixels_in(bounds)
          local x, y, w, h = math.floor(bounds[1]), math.floor(bounds[2]),
            math.floor(bounds[3]), math.floor(bounds[4])
          H.ok(0 <= x and x + w <= width and 0 <= y and y + h <= height, "bounds")
          return region_pixels(pixels, width, x, y, w, h)
        end
        local button_pixels = pixels_in({ actual[20], actual[21], actual[22], actual[23] })
        local accent_count = 0
        for i = 1, #button_pixels, 3 do
          if button_pixels:byte(i) == accent[1] and button_pixels:byte(i + 1) == accent[2]
            and button_pixels:byte(i + 2) == accent[3] then
            accent_count = accent_count + 1
          end
        end
        H.greater(accent_count, 100, "suggested action fill did not use accent token")
        local danger = hex_bytes(colors.danger)
        local destructive, dw, dh = pixels_in({ actual[24], actual[25], actual[26], actual[27] })
        local danger_count = 0
        for i = 1, #destructive, 3 do
          if destructive:byte(i) == danger[1] and destructive:byte(i + 1) == danger[2]
            and destructive:byte(i + 2) == danger[3] then
            danger_count = danger_count + 1
          end
        end
        H.greater(danger_count, 100, "destructive action fill did not use danger token")
        local x, y, w, h = math.floor(actual[9]), math.floor(actual[10]),
          math.floor(actual[11]), math.floor(actual[12])
        H.ok(0 <= x and x + w <= width and 0 <= y and y + h <= height, "entry bounds")
        local entry_pixels = region_pixels(pixels, width, x, y, w, h)
        local selected = 0
        for i = 1, #entry_pixels, 3 do
          if entry_pixels:byte(i) == accent[1] and entry_pixels:byte(i + 1) == accent[2]
            and entry_pixels:byte(i + 2) == accent[3] then
            selected = selected + 1
          end
        end
        H.greater(selected, 100, "selected entry text did not use accent fill")
        local coords = {}
        for i = 0, (w * h) - 1 do
          local j = i * 3 + 1
          if entry_pixels:byte(j) == accent[1] and entry_pixels:byte(j + 1) == accent[2]
            and entry_pixels:byte(j + 2) == accent[3] then
            coords[#coords + 1] = { i % w, math.floor(i / w) }
          end
        end
        local left, right, top, bottom = w, 0, h, 0
        for _, c in ipairs(coords) do
          left = math.min(left, c[1])
          right = math.max(right, c[1])
          top = math.min(top, c[2])
          bottom = math.max(bottom, c[2])
        end
        local selected_text = 0
        for row = top, bottom do
          for col = left, right do
            local j = (row * w + col) * 3 + 1
            if entry_pixels:byte(j) == bg[1] and entry_pixels:byte(j + 1) == bg[2]
              and entry_pixels:byte(j + 2) == bg[3] then
              selected_text = selected_text + 1
            end
          end
        end
        H.greater(selected_text, 0, "selected entry text did not use selection foreground")
      end)
      app:cleanup()
      if not app_ok then error(app_err, 0) end
    end
  end)
  comp:cleanup()
  if not ok then error(err, 0) end
end)
