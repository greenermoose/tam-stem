--- Check actual Micro 256-colour conversion of generated Tamarack pairs.
--
-- Micro is an optional external test dependency. Pair conversion and actual
-- keyboard-selection output are tested separately in isolated pseudo-terminals.
local H = require("harness")
local FX = require("theme_fixture")
local P = require("pydriver")

local ROOT = H.ROOT

local T = H.suite("test_micro_colour_output")

H.skip_unless(H.which("micro"), "Micro is needed for terminal colour conversion")

local MICRO = H.which("micro")

local function session(argv, env, steps, timeout)
  local tmp = H.tmpdir("micro-session")
  local spec = tmp .. "/spec.json"
  local function b64(s) return H.b64encode(s) end
  local js_steps = {}
  for _, st in ipairs(steps) do
    js_steps[#js_steps + 1] = { expect_b64 = b64(st[1]), send_b64 = b64(st[2] or ""),
      clear = st.clear ~= false }
  end
  H.write(spec, H.json_encode({ argv = argv, env = env, timeout = timeout or 8,
    steps = js_steps }))
  local r = H.run({ "python3", "-I", ROOT .. "/tests/lua/micro_session.py", spec },
    { timeout = (timeout or 8) + 10 })
  H.eq(r.code, 0, r.err .. r.out)
  local res = H.json_decode(r.out)
  return res.code, H.b64decode(res.output_b64)
end

local function luminance(rgb)
  local sum = 0
  local w = { 0.2126, 0.7152, 0.0722 }
  for i = 1, 3 do
    local v = rgb[i] / 255
    if v <= 0.04045 then v = v / 12.92
    else v = ((v + 0.055) / 1.055) ^ 2.4 end
    sum = sum + v * w[i]
  end
  return sum
end

local function check_contrast(fg, bg)
  local lo, hi = luminance(fg), luminance(bg)
  if lo > hi then lo, hi = hi, lo end
  H.greater_eq((hi + 0.05) / (lo + 0.05), 4.5,
    H.fmt(fg) .. " on " .. H.fmt(bg))
end

T("selection uses generated pair in both colour modes", function()
  local fx = FX.new()
  local config = fx.base .. "/micro-selection"
  H.mkdirp(config .. "/colorschemes")
  local sample = fx.base .. "/selection.txt"
  H.write(sample, "TEXTMARKER\n")
  for _, variant in ipairs({ "dark", "light" }) do
    fx:call("set", { "tamarack-" .. variant })
    local scheme = H.read(fx.current .. "/theme/micro.micro")
    local fg, bg = nil, nil
    for _, line in ipairs(H.splitlines(scheme)) do
      local inner = line:match('^color%-link selection "(.-)"$')
      if inner then
        fg, bg = inner:match("^(#%x%x%x%x%x%x),(#%x%x%x%x%x%x)$")
        if fg then break end
      end
    end
    H.not_nil(fg, variant .. " selection pair")
    H.write(config .. "/colorschemes/tamlinux.micro", scheme)
    for _, mode in ipairs({ "on", "off" }) do
      local env = H.full_env({ TERM = "xterm-256color", HOME = fx.base })
      local code, output = session(
        { MICRO, "-config-dir", config, "-colorscheme", "tamlinux",
          "-truecolor", mode, "-cursorline", "false", sample },
        env, { { "TEXTMARKER", "\x1b[1;2C" }, { "T", "\x11", clear = false } })
      H.eq(code, 0, variant .. "/" .. mode .. ": " .. output:sub(-500))
      if mode == "on" then
        local a, b, c, d, e, f = output:match("\x1b%[38;2;(%d+);(%d+);(%d+);48;2;(%d+);(%d+);(%d+)mT")
        H.not_nil(a, variant .. ": " .. output:sub(-500))
        local values = { tonumber(a), tonumber(b), tonumber(c),
          tonumber(d), tonumber(e), tonumber(f) }
        local expected = {}
        for _, hex in ipairs({ fg, bg }) do
          for i = 2, 6, 2 do expected[#expected + 1] = tonumber(hex:sub(i, i + 1), 16) end
        end
        H.eq(values, expected, variant)
        check_contrast({ values[1], values[2], values[3] },
          { values[4], values[5], values[6] })
      else
        local a, b = output:match("\x1b%[38;5;(%d+);48;5;(%d+)mT")
        H.not_nil(a, variant .. ": " .. output:sub(-500))
        check_contrast(H.xterm_rgb(tonumber(a)), H.xterm_rgb(tonumber(b)))
      end
    end
  end
end)

T("generated pairs survive xterm 256 colour conversion", function()
  local fx = FX.new()
  local config = fx.base .. "/micro-probe"
  H.mkdirp(config .. "/colorschemes")
  local sample = fx.base .. "/sample.txt"
  H.write(sample, "TEXTMARKER\n")
  for _, variant in ipairs({ "dark", "light" }) do
    fx:call("set", { "tamarack-" .. variant })
    local scheme = H.read(fx.current .. "/theme/micro.micro")
    local roles = {}
    for _, line in ipairs(H.splitlines(scheme)) do
      local role = line:match('^color%-link (%S+)')
      local inner = role and line:match('^color%-link %S+ "(.-)"$')
      if role and inner then
        local fg, bg = inner:gsub("^bold ", ""):match("^(#%x%x%x%x%x%x),(#%x%x%x%x%x%x)$")
        if fg then roles[#roles + 1] = { role, fg, bg } end
      end
    end
    H.eq(#roles, 22, variant .. "\n" .. scheme)
    local seen = {}
    for _, r in ipairs(roles) do
      local key = r[2] .. "," .. r[3]
      if not seen[key] then
        seen[key] = true
        H.write(config .. "/colorschemes/check.micro",
          'color-link default "' .. r[2] .. "," .. r[3] .. '"\n')
        local env = H.full_env({ TERM = "xterm-256color", HOME = fx.base })
        local code, output = session(
          { MICRO, "-config-dir", config, "-colorscheme", "check",
            "-truecolor", "off", "-cursorline", "false", sample },
          env, { { "TEXTMARKER", "\x11", clear = false } })
        H.eq(code, 0, variant .. " " .. key .. ": " .. output:sub(-500))
        local a, b = output:match("\x1b%[38;5;(%d+);48;5;(%d+)m(.-)TEXTMARKER")
        H.not_nil(a, variant .. " " .. key .. ": " .. output:sub(-500))
        local lo = luminance(H.xterm_rgb(tonumber(a)))
        local hi = luminance(H.xterm_rgb(tonumber(b)))
        if lo > hi then lo, hi = hi, lo end
        H.greater_eq((hi + 0.05) / (lo + 0.05), 4.5, variant .. " " .. key)
      end
    end
  end
end)
