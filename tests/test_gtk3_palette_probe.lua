--- Opt-in GTK 3 surface proof in a private software-rendered compositor.
local H = require("harness")
local FX = require("theme_fixture")

local ROOT = H.ROOT
local DESKTOP = ROOT .. "/src/desktop"

local T = H.suite("test_gtk3_palette_probe")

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

local function parse_ppm(image)
  local w, h, e = image:match("^P6%s+(%d+)%s+(%d+)%s+255%s()")
  H.not_nil(w, "invalid PPM screenshot")
  w, h = tonumber(w), tonumber(h)
  local pixels = image:sub(e)
  H.eq(#pixels, w * h * 3)
  return w, h, pixels
end

T("window uses token colours", function()
  for _, command in ipairs({ "sway", "grim", "cc", "pkg-config" }) do
    if not H.which(command) then H.skip(command .. " is unavailable") end
  end
  local flags = H.run({ "pkg-config", "--cflags", "--libs", "gtk+-3.0" })
  if flags.code ~= 0 then H.skip("GTK 3 development files are unavailable") end
  local tokens = H.toml_decode(H.read(DESKTOP .. "/assets/tamarack.toml"))
  local fx = FX.new()
  local tmp = H.tmpdir("tamlinux-gtk3-proof")
  local runtime = tmp .. "/run"
  H.mkdirp(runtime)
  H.chmod("700", runtime)
  local home = tmp .. "/home"
  H.mkdirp(home)
  local config = tmp .. "/config"
  H.mkdirp(config .. "/gtk-3.0")
  local binary = tmp .. "/probe"
  local cc = { "cc", ROOT .. "/tests/fixtures/gtk3_palette_probe.c", "-o", binary }
  for _, f in ipairs(split_ws(flags.out)) do cc[#cc + 1] = f end
  H.eq(H.run(cc, { timeout = 30 }).code, 0)
  H.write(tmp .. "/sway.conf", "output HEADLESS-1 resolution 320x240\n")
  local env = {
    HOME = home, XDG_CONFIG_HOME = config, XDG_RUNTIME_DIR = runtime,
    PATH = os.getenv("PATH") or "/usr/bin", WLR_BACKENDS = "headless",
    WLR_LIBINPUT_NO_DEVICES = "1", WLR_RENDERER = "pixman",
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
  env.GDK_BACKEND = "wayland"
  env.GSETTINGS_BACKEND = "memory"
  local ok, err = pcall(function()
    for _, variant in ipairs({ "dark", "light" }) do
      local colors = tokens[variant]
      local function luminance(hex)
        local channels = {}
        for i = 2, #hex, 2 do channels[#channels + 1] = tonumber(hex:sub(i, i + 1), 16) / 255 end
        local sum = 0
        local weights = { 0.2126, 0.7152, 0.0722 }
        for i, c in ipairs(channels) do
          local v = c
          if v <= 0.04045 then v = v / 12.92
          else v = ((v + 0.055) / 1.055) ^ 2.4 end
          sum = sum + v * weights[i]
        end
        return sum
      end
      local low = luminance(colors.foreground)
      local high = luminance(colors.surface)
      if low > high then low, high = high, low end
      H.greater_eq((high + 0.05) / (low + 0.05), 4.5)
      fx:call("set", { "tamarack-" .. variant })
      H.write(config .. "/gtk-3.0/gtk.css", H.read(fx.current .. "/theme/gtk3.css"))
      local app = H.spawn({ binary }, { env = env })
      local app_ok, app_err = pcall(function()
        local deadline2 = H.now() + 10
        local line = nil
        while H.now() < deadline2 and app:alive() do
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
        local expected = exp("foreground")
        H.eq(#actual, 20)
        for i = 1, 4 do H.almost_eq(actual[i], expected[i], 3) end
        H.eq({ actual[9], actual[10], actual[11] }, { 1.0, 1.0, 1.0 },
          "entry bounds, focus or selection unavailable")
        for i = 12, 15 do H.almost_eq(actual[i], expected[i - 11], 3,
          "normal entry text did not use foreground") end
        H.eq(actual[20], 1.0, "normal entry bounds unavailable")
        local image = H.run({ "grim", "-o", "HEADLESS-1", "-t", "ppm", "-" },
          { env = env, timeout = 10 })
        H.eq(image.code, 0, image.err)
        local width, height, pixels = parse_ppm(image.out)
        local function count3(r, g, b)
          local n = 0
          for i = 1, #pixels, 3 do
            if pixels:byte(i) == r and pixels:byte(i + 1) == g
              and pixels:byte(i + 2) == b then n = n + 1 end
          end
          return n
        end
        local bg = hex_bytes(colors.background)
        H.greater(count3(bg[1], bg[2], bg[3]), width * height / 2,
          "window background did not use token")
        local function bounds_at(a, b, c, d)
          local x, y, w, h = math.floor(actual[a]), math.floor(actual[b]),
            math.floor(actual[c]), math.floor(actual[d])
          H.ok(0 <= x and x + w <= width and 0 <= y and y + h <= height, "bounds")
          return x, y, w, h
        end
        local x, y, w, h = bounds_at(5, 6, 7, 8)
        local entry = {}
        for row = y, y + h - 1 do
          for col = x, x + w - 1 do
            local i = (row * width + col) * 3 + 1
            entry[#entry + 1] = pixels:sub(i, i + 2)
          end
        end
        entry = table.concat(entry)
        local accent = hex_bytes(colors.accent)
        local coords = {}
        for i = 0, w * h - 1 do
          local j = i * 3 + 1
          if entry:byte(j) == accent[1] and entry:byte(j + 1) == accent[2]
            and entry:byte(j + 2) == accent[3] then
            coords[#coords + 1] = { i % w, math.floor(i / w) }
          end
        end
        H.greater(#coords, 100, "selected entry did not use accent fill")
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
            if entry:byte(j) == bg[1] and entry:byte(j + 1) == bg[2]
              and entry:byte(j + 2) == bg[3] then
              selected_text = selected_text + 1
            end
          end
        end
        H.greater(selected_text, 0, "selected entry text did not use selection foreground")
        local nx, ny, nw, nh = bounds_at(16, 17, 18, 19)
        local surface = hex_bytes(colors.surface)
        local foreground = hex_bytes(colors.foreground)
        local nsurf, nfg = 0, 0
        for row = ny, ny + nh - 1 do
          for col = nx, nx + nw - 1 do
            local j = ((row * width + col) * 3) + 1
            if pixels:byte(j) == surface[1] and pixels:byte(j + 1) == surface[2]
              and pixels:byte(j + 2) == surface[3] then nsurf = nsurf + 1 end
            if pixels:byte(j) == foreground[1] and pixels:byte(j + 1) == foreground[2]
              and pixels:byte(j + 2) == foreground[3] then nfg = nfg + 1 end
          end
        end
        H.greater(nsurf, 100, "normal entry did not use token surface")
        H.greater(nfg, 0, "normal entry text did not render in foreground colour")
      end)
      app:cleanup()
      if not app_ok then error(app_err, 0) end
    end
  end)
  cleanup()
  if not ok then error(err, 0) end
end)
