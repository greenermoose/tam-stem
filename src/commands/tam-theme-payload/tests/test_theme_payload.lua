-- Exercise the packaged theme adapter with synthetic TOML and isolated user state.
-- Ported from test_theme_payload.py and test_theme_payload_edges.py.

local bit = require("bit")
local ffi = require("ffi")
local test = require("tam_test")

local function script_dir()
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
  local r = ffi.C.realpath(src, nil)
  local resolved = r ~= nil and ffi.string(r) or src
  if r ~= nil then ffi.C.free(r) end
  return resolved:match("^(.*)/[^/]+$") or "."
end

local TESTS_DIR = script_dir()
local ROOT = TESTS_DIR:match("^(.*)/[^/]+$")
local HOME = os.getenv("HOME") or ""
package.path = ROOT .. "/../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local json = require("tam.json")
local P = require("tam.posix")

ffi.cdef[[
  int mkfifo(const char *pathname, unsigned int mode);
  unsigned int geteuid(void);
  unsigned int getuid(void);
  int kill(int pid, int sig);
  int waitpid(int pid, int *status, int options);
  struct rlimit { unsigned long rlim_cur; unsigned long rlim_max; };
  int setrlimit(int resource, const struct rlimit *rlim);
]]

local SCRIPT = os.getenv("TAM_THEME_PAYLOAD_TEST_SCRIPT") or (ROOT .. "/tam-theme-payload")
local LIMIT = 64 * 1024

local COLORS = [[
foreground = "#d8dee9"
background = "#2e3440"
accent = "#81a1c1"
light_foreground = "#adb5c4"
red = "#bf616a"
muted = "#4c566a"
]]

local PALETTE = {
  foreground = "#d8dee9",
  background = "#2e3440",
  accent = "#81a1c1",
  accentText = "#adb5c4",
  urgent = "#bf616a",
  muted = "#4c566a",
}

local DEFAULTS = {
  foreground = "#d7dde2",
  background = "#14181c",
  accent = "#8eb6c9",
  accentText = "#d7dde2",
  urgent = "#c46b6b",
  muted = "#d7dde2",
}

local function palette_of(foreground, background)
  return {
    foreground = foreground,
    background = background or "#14181c",
    accent = "#8eb6c9",
    accentText = foreground,
    urgent = "#c46b6b",
    muted = foreground,
  }
end

local ONLY_FOREGROUND = palette_of("#112233")

local SHELL = [[
# A comment the adapter has no reason to keep.
[bar]
background = "#112233"   # an inline comment, likewise
text       = 'rgb(445566)'
nonsense   = "#000000"   # a key no role reads

[hyprland]
active-border = "#aabbcc"

[chain]
one = "chain.two"
two = "#0a0b0c"

[popups]
background   = "transparent"
border       = "rgba(778899aa)"
border-alpha = 0.5

[tooltip]
background = 12            # a number is not a color
text       = ["#ffffff"]   # a list is not a color either
border     = "#fff"        # three digits are not six

[notifications]
countdown = "accent"

[menu]
background          = "#010203"
text                = "text"
border              = "hyprland.active-border"
scrim               = "transparent"
selected-background = "#040506"
selected-text       = "muted"

[polkit]
background   = "#111111"
text         = "foreground"
text-error   = "urgent"
border       = "menu.border"
border-error = "rgba(778899aa)"
accent       = "accent"
scrim        = "transparent"
border-alpha = 0.5

[image-picker]
scrim             = "background"
text              = "foreground"
selected-border   = "accent"
unselected-border = "urgent"

[controls]
normal-color = "#999999"

[lock]
border = "#777777"

[font]
base-size = 14
caption    = 10

[spacing]
scale = 0.8
]]

local function deep_eq(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) ~= "table" then return a == b end
  for k, v in pairs(a) do
    if not deep_eq(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

local function make_env_fixture()
  local scratch = os.getenv("TAM_TEST_SCRATCH")
  if scratch and scratch ~= "" then P.makedirs(scratch) end
  local base = assert(P.mkdtemp("tam-theme-payload-", (scratch and scratch ~= "" and scratch or "/tmp")))
  local home = base .. "/home"
  local config = base .. "/xdg config"
  local state = base .. "/xdg state"
  P.makedirs(home)
  P.makedirs(config)
  P.makedirs(state)

  local env = {
    HOME = home,
    XDG_CONFIG_HOME = config,
    XDG_STATE_HOME = state,
    PATH = "/usr/bin:/bin",
    TERM = "dumb",
  }

  local fx = {
    base = base,
    home = home,
    config = config,
    state = state,
    env = env,
  }

  function fx.cleanup()
    P.rmtree(base)
  end

  function fx.write(path, body)
    P.makedirs(path:match("^(.*)/[^/]+$"))
    assert(P.write_file(path, body))
  end

  function fx.theme(name)
    local dir = fx.state .. "/tamlinux/current/theme"
    return name and (dir .. "/" .. name) or dir
  end

  function fx.override()
    return fx.config .. "/tamlinux/shell.toml"
  end

  function fx.state_file()
    return fx.state .. "/tamlinux/shell.toml"
  end

  function fx.write_theme(opts)
    local dir = opts.directory or fx.theme()
    if opts.colors ~= nil then fx.write(dir .. "/colors.toml", opts.colors) end
    if opts.shell ~= nil then fx.write(dir .. "/shell.toml", opts.shell) end
  end

  function fx.write_override(body)
    fx.write(fx.override(), body)
  end

  function fx.run_cli(...)
    local argv = { SCRIPT, ... }
    return P.run(argv, { env = fx.env, stdin = "" })
  end

  function fx.payload(...)
    local r = fx.run_cli(...)
    assert(r.code == 0, "expected exit 0, got " .. tostring(r.code) .. ": " .. r.stderr)
    assert(r.stderr == "", "expected empty stderr, got: " .. r.stderr)
    local _, nl_count = r.stdout:gsub("\n", "")
    assert(nl_count == 1, "expected 1 newline in stdout: " .. r.stdout)
    assert(r.stdout:sub(-1) == "\n", "expected trailing newline")
    local val, err = json.decode(r.stdout)
    assert(val, "invalid JSON: " .. tostring(err))
    return val
  end

  function fx.assert_payload(expected, ...)
    local got = fx.payload(...)
    assert(deep_eq(got, expected),
      "payload mismatch:\n  got:      " .. json.encode(got, { sort_keys = true })
      .. "\n  expected: " .. json.encode(expected, { sort_keys = true }))
  end

  return fx
end

local function with_fx(fn)
  local fx = make_env_fixture()
  local ok, err = pcall(fn, fx)
  fx.cleanup()
  if not ok then error(err, 0) end
end

local function load_adapter()
  local f = assert(io.open(SCRIPT, "rb"))
  local src = f:read("*a")
  f:close()
  src = src:gsub("^#![^\n]*\n", "\n")
  local chunk, err = loadstring(src, "@" .. SCRIPT)
  assert(chunk, err)
  return chunk("__tam_theme_payload_module__")
end

local function eq(a, b)
  assert(a == b, "expected " .. tostring(b) .. ", got " .. tostring(a))
end

local function contains(haystack, needle)
  assert(tostring(haystack):find(needle, 1, true), "expected " .. tostring(needle) .. " in " .. tostring(haystack))
end

local suite = test.suite("tam-theme-payload")

suite.test("missing files give the documented defaults", function()
  with_fx(function(fx)
    fx.assert_payload({ palette = DEFAULTS, surfaces = {}, style = {} })
    local r = fx.run_cli()
    eq(r.stdout,
      '{"palette":{"foreground":"#d7dde2","background":"#14181c","accent":"#8eb6c9",'
      .. '"accentText":"#d7dde2","urgent":"#c46b6b","muted":"#d7dde2"},'
      .. '"surfaces":{},"style":{}}\n')
    fx.write_theme({ colors = 'foreground = "#112233"\n' })
    fx.assert_payload({ palette = ONLY_FOREGROUND, surfaces = {}, style = {} })
  end)
end)

suite.test("explicit palette keys win over conflicting colorN keys", function()
  with_fx(function(fx)
    fx.write_theme({ colors = [[
foreground = "#111111"
background = "#222222"
accent = "#333333"
light_foreground = "#444444"
red = "#555555"
muted = "#666666"
color0 = "#aaaaaa"
color1 = "#bbbbbb"
color4 = "#cccccc"
color7 = "#dddddd"
color8 = "#eeeeee"
]] })
    fx.assert_payload({
      palette = {
        foreground = "#111111", background = "#222222", accent = "#333333",
        accentText = "#444444", urgent = "#555555", muted = "#666666",
      },
      surfaces = {},
      style = {},
    })
  end)
end)

suite.test("legacy colorN names populate the roles", function()
  with_fx(function(fx)
    fx.write_theme({ colors = [[
color7 = "#D8DEE9"
color0 = "#2E3440"
color4 = "#81A1C1"
color1 = "#BF616A"
color8 = "#4C566A"
]] })
    fx.assert_payload({
      palette = {
        foreground = "#d8dee9", background = "#2e3440", accent = "#81a1c1",
        accentText = "#d8dee9", urgent = "#bf616a", muted = "#4c566a",
      },
      surfaces = {},
      style = {},
    })
  end)
end)

suite.test("invalid palette values are ignored rather than guessed", function()
  with_fx(function(fx)
    fx.write_theme({
      colors = [[
foreground = ["#112233"]
background = 14
accent = true
light_foreground = "#fff"
red = "#12345678"
muted = "#1234567"
]],
      shell = [[
[menu]
background = "; touch $HOME/pwned; #"

[bar]
text = 1979-05-27T07:32:00Z
]],
    })
    fx.assert_payload({ palette = DEFAULTS, surfaces = {}, style = {} })
    assert(not P.exists(fx.home .. "/pwned"))
  end)
end)

suite.test("a second invocation keeps nothing from the first", function()
  with_fx(function(fx)
    local first = fx.base .. "/first theme"
    local second = fx.base .. "/second theme"
    fx.write_theme({ colors = COLORS, directory = first })
    fx.write_theme({ colors = 'foreground = "#010101"\nbackground = "#020202"\n', directory = second })
    fx.assert_payload({ palette = PALETTE, surfaces = {}, style = {} },
      "--theme-dir", first, "--override", fx.base .. "/none")
    fx.assert_payload({
      palette = {
        foreground = "#010101", background = "#020202", accent = "#8eb6c9",
        accentText = "#010101", urgent = "#c46b6b", muted = "#010101",
      },
      surfaces = {},
      style = {},
    }, "--theme-dir", second, "--override", fx.base .. "/none")
    local adapter = load_adapter()
    eq(adapter.build_palette({ accent = "#81a1c1" }).accent, "#81a1c1")
    eq(adapter.build_palette({}).accent, "#8eb6c9")
  end)
end)

suite.test("shell surfaces resolve and nothing else leaks", function()
  with_fx(function(fx)
    fx.write_theme({ colors = COLORS, shell = SHELL })
    fx.assert_payload({
      palette = PALETTE,
      surfaces = {
        ["bar.background"] = "#112233",
        ["bar.text"] = "#445566",
        ["popups.background"] = "#00000000",
        ["popups.border"] = "#55778899",
        ["notifications.countdown"] = PALETTE.accent,
        ["menu.background"] = "#010203",
        ["menu.text"] = PALETTE.foreground,
        ["menu.border"] = "#aabbcc",
        ["menu.scrim"] = "#00000000",
        ["menu.selected-background"] = "#040506",
        ["menu.selected-text"] = PALETTE.muted,
        ["polkit.background"] = "#111111",
        ["polkit.text"] = PALETTE.foreground,
        ["polkit.text-error"] = PALETTE.urgent,
        ["polkit.border"] = "#80aabbcc",
        ["polkit.border-error"] = "#55778899",
        ["polkit.accent"] = PALETTE.accent,
        ["polkit.scrim"] = "#00000000",
        ["image-picker.scrim"] = PALETTE.background,
        ["image-picker.text"] = PALETTE.foreground,
        ["image-picker.selected-border"] = PALETTE.accent,
        ["image-picker.unselected-border"] = PALETTE.urgent,
      },
      style = { fontBaseSize = 14, spacingScale = 0.8 },
    })
  end)
end)

suite.test("the override wins and a broken one changes nothing", function()
  with_fx(function(fx)
    local base = fx.base .. "/base"
    fx.write_theme({ colors = COLORS, directory = base })
    fx.write_theme({
      shell = [[
[popups]
background = "#112233"
text = "#445566"

[menu]
background = "#010203"
text = "#212121"
]],
      directory = base,
    })
    local base_payload = {
      palette = PALETTE,
      surfaces = {
        ["popups.background"] = "#112233",
        ["popups.text"] = "#445566",
        ["menu.background"] = "#010203",
        ["menu.text"] = "#212121",
      },
      style = {},
    }

    fx.write_override('[menu]\nbackground = "popups.background"\n')
    fx.assert_payload({
      palette = PALETTE,
      surfaces = {
        ["popups.background"] = "#112233",
        ["popups.text"] = "#445566",
        ["menu.background"] = "#112233",
        ["menu.text"] = "#212121",
      },
      style = {},
    }, "--theme-dir", base, "--override", fx.override())

    fx.write_override('[menu\nbackground = "#999999"\n')
    fx.assert_payload(base_payload, "--theme-dir", base, "--override", fx.override())

    fx.write_override('background = "#999999"\n\255\254')
    fx.assert_payload(base_payload, "--theme-dir", base, "--override", fx.override())

    fx.write_override('[menu]\nbackground = 7\nborder = "no-such-color"\n')
    fx.assert_payload({
      palette = PALETTE,
      surfaces = {
        ["popups.background"] = "#112233",
        ["popups.text"] = "#445566",
        ["menu.text"] = "#212121",
      },
      style = {},
    }, "--theme-dir", base, "--override", fx.override())
  end)
end)

suite.test("aliases resolve and loops do not", function()
  with_fx(function(fx)
    local function surfaces(shell)
      fx.write_theme({ colors = COLORS, shell = shell })
      return fx.payload("--override", fx.base .. "/none").surfaces
    end

    local function chain(links)
      local lines = { "[chain]" }
      for idx = 0, links - 2 do
        lines[#lines + 1] = string.format('h%d = "chain.h%d"', idx, idx + 1)
      end
      lines[#lines + 1] = string.format('h%d = "#0a0b0c"', links - 1)
      lines[#lines + 1] = '[bar]\ntext = "chain.h0"\n'
      return table.concat(lines, "\n")
    end

    assert(deep_eq(surfaces('[bar]\ntext = "foreground"\n'), { ["bar.text"] = "#d8dee9" }))
    assert(deep_eq(surfaces('[bar]\ntext = "text"\n'), { ["bar.text"] = "#d8dee9" }))
    assert(deep_eq(surfaces('[bar]\ntext = "background"\n'), { ["bar.text"] = "#2e3440" }))
    assert(deep_eq(surfaces('[bar]\ntext = "accent"\n'), { ["bar.text"] = "#81a1c1" }))
    assert(deep_eq(surfaces('[bar]\ntext = "urgent"\n'), { ["bar.text"] = "#bf616a" }))
    assert(deep_eq(surfaces('[bar]\ntext = "muted"\n'), { ["bar.text"] = "#4c566a" }))
    assert(deep_eq(surfaces('[hyprland]\nactive-border = "#445566"\n[bar]\nbackground = "hyprland.active-border"\n'),
      { ["bar.background"] = "#445566" }))
    assert(deep_eq(surfaces('[chain]\none = "chain.two"\ntwo = "#0a0b0c"\n[hyprland]\nactive-border = "chain.one"\n[bar]\nbackground = "hyprland.active-border"\n'),
      { ["bar.background"] = "#0a0b0c" }))
    assert(deep_eq(surfaces('[menu]\nborder = "#0a0b0c"\n[popups]\nborder = "menu.border"\n'),
      { ["menu.border"] = "#0a0b0c", ["popups.border"] = "#0a0b0c" }))
    assert(deep_eq(surfaces('[bar]\ntext = "chartreuse"\n'), {}))
    assert(deep_eq(surfaces('[bar]\ntext = "polkit"\n'), {}))
    assert(deep_eq(surfaces('[bar]\ntext = "chain.absent"\n'), {}))
    assert(deep_eq(surfaces('[bar]\ntext = "polkit.background"\n'), {}))
    assert(deep_eq(surfaces('[chain]\nabsent = 7\n[bar]\ntext = "chain.absent"\n'), {}))
    assert(deep_eq(surfaces('[font]\nbase-size = 12\n[bar]\ntext = "font.base-size"\n'), {}))
    assert(deep_eq(surfaces('[chain]\na = "chain.b"\nb = "chain.a"\n[bar]\ntext = "chain.a"\n'), {}))
    assert(deep_eq(surfaces('[chain]\na = "chain.a"\n[bar]\ntext = "chain.a"\n'), {}))
    assert(deep_eq(surfaces(chain(16)), { ["bar.text"] = "#0a0b0c" }))
    assert(deep_eq(surfaces(chain(17)), {}))
  end)
end)

suite.test("a cycle is caught by name and not by running out of depth", function()
  local adapter = load_adapter()
  local lookups = 0
  local backing = { a = "chain.b", b = "chain.a" }
  local chain_tbl = setmetatable({}, {
    __index = function(_, k)
      lookups = lookups + 1
      return backing[k]
    end,
  })
  assert(adapter.resolve_value({ chain = chain_tbl }, adapter.build_palette({}), "chain.a") == nil)
  assert(lookups <= 2, "the cycle ran past the alias it repeats: lookups=" .. tostring(lookups))
end)

suite.test("gradient borders resolve to the first stop", function()
  with_fx(function(fx)
    local function border(val)
      fx.write_theme({ colors = COLORS, shell = string.format('[popups]\nborder = "%s"\n', val) })
      return fx.payload("--override", fx.base .. "/none").surfaces
    end
    assert(deep_eq(border("#123456 #abcdef 45deg"), { ["popups.border"] = "#123456" }))
    assert(deep_eq(border("45deg rgb(123456) rgba(abcdef80)"), { ["popups.border"] = "#123456" }))
    assert(deep_eq(border("#123456 45deg rgba(abcdef80)"), { ["popups.border"] = "#123456" }))
    assert(deep_eq(border("#AABBCC #DDEEFF"), { ["popups.border"] = "#aabbcc" }))
    assert(deep_eq(border("rgba(12345680)"), { ["popups.border"] = "#80123456" }))
    assert(deep_eq(border("rgb(123456)"), { ["popups.border"] = "#123456" }))
    assert(deep_eq(border("#12345678"), { ["popups.border"] = "#78123456" }))
    assert(deep_eq(border("#123456"), { ["popups.border"] = "#123456" }))
    assert(deep_eq(border("  #123456  "), { ["popups.border"] = "#123456" }))
    assert(deep_eq(border("transparent"), { ["popups.border"] = "#00000000" }))
    assert(deep_eq(border("TRANSPARENT"), { ["popups.border"] = "#00000000" }))
    assert(deep_eq(border("45deg"), {}))
    assert(deep_eq(border("#fff #000"), {}))
    assert(deep_eq(border("45deg transparent"), { ["popups.border"] = "#00000000" }))
  end)
end)

suite.test("alpha companions clamp multiply and compose", function()
  with_fx(function(fx)
    local function surfaces(shell)
      fx.write_theme({ colors = COLORS, shell = shell })
      return fx.payload("--override", fx.base .. "/none").surfaces
    end
    local function menu(alpha, color)
      color = color or "#123456"
      return surfaces(string.format('[menu]\nbackground = "%s"\nbackground-alpha = %s\n', color, alpha))
    end
    assert(deep_eq(menu("0.5"), { ["menu.background"] = "#80123456" }))
    assert(deep_eq(menu("0.0"), { ["menu.background"] = "#00123456" }))
    assert(deep_eq(menu("1.0"), { ["menu.background"] = "#123456" }))
    assert(deep_eq(menu("0.999"), { ["menu.background"] = "#123456" }))
    assert(deep_eq(menu("-1"), { ["menu.background"] = "#00123456" }))
    assert(deep_eq(menu("2"), { ["menu.background"] = "#123456" }))
    assert(deep_eq(menu("-0.5"), { ["menu.background"] = "#00123456" }))
    assert(deep_eq(menu("0.5", "rgba(12345680)"), { ["menu.background"] = "#40123456" }))
    assert(deep_eq(menu("0.5", "#12345680"), { ["menu.background"] = "#40123456" }))
    for _, alpha in ipairs({ '"0.5"', "true", "nan", "inf", "-inf", '"nan"' }) do
      assert(deep_eq(menu(alpha), { ["menu.background"] = "#123456" }), "alpha=" .. alpha)
    end
    assert(deep_eq(surfaces('[menu]\nbackground = "#123456"\n'), { ["menu.background"] = "#123456" }))
    assert(deep_eq(surfaces('[image-picker]\nscrim = "#123456"\nscrim-alpha = 0.5\n'), { ["image-picker.scrim"] = "#80123456" }))
    assert(deep_eq(surfaces('[menu]\nselected-background = "#040506"\nselected-background-alpha = 0.08\n'),
      { ["menu.selected-background"] = "#14040506" }))
    assert(deep_eq(surfaces('[notifications]\nborder = "#123456"\nborder-alpha = 0.25\n'), { ["notifications.border"] = "#40123456" }))
    assert(deep_eq(surfaces('[polkit]\nborder = "#123456"\nborder-error = "#654321"\nborder-alpha = 0.5\n'),
      { ["polkit.border"] = "#80123456", ["polkit.border-error"] = "#80654321" }))
    assert(deep_eq(surfaces('[polkit]\nborder-error = "#654321"\nborder-alpha = 1.0\nborder-error-alpha = 0.5\n'),
      { ["polkit.border-error"] = "#654321" }))
    fx.write_theme({ colors = COLORS, shell = '[menu]\nbackground = "#123456"\n' })
    fx.write_override("[menu]\nbackground-alpha = 0.5\n")
    assert(deep_eq(fx.payload().surfaces, { ["menu.background"] = "#80123456" }))
  end)
end)

suite.test("style numbers are range checked and never defaulted", function()
  with_fx(function(fx)
    local function style(shell)
      fx.write_theme({ shell = shell })
      return fx.payload("--override", fx.base .. "/none").style
    end
    assert(deep_eq(style(""), {}))
    assert(deep_eq(style("[font]\nbase-size = 12\n[spacing]\nscale = 1.0\n"), { fontBaseSize = 12, spacingScale = 1 }))
    assert(deep_eq(style("[font]\nbase-size = 6\n[spacing]\nscale = 0.5\n"), { fontBaseSize = 6, spacingScale = 0.5 }))
    assert(deep_eq(style("[font]\nbase-size = 48\n[spacing]\nscale = 3\n"), { fontBaseSize = 48, spacingScale = 3 }))
    assert(deep_eq(style("[font]\nbase-size = 13.5\n[spacing]\nscale = 2.25\n"), { fontBaseSize = 13.5, spacingScale = 2.25 }))
    for _, v in ipairs({ "5", "5.9", "48.1", "49", "-6", "0", "true", "false", '"12"', "nan", "inf" }) do
      assert(deep_eq(style("[font]\nbase-size = " .. v .. "\n"), {}), "base-size=" .. v)
    end
    for _, v in ipairs({ "0.49", "3.01", "0", "4", "-1", "true", "false", '"1.0"', "nan", "-inf" }) do
      assert(deep_eq(style("[spacing]\nscale = " .. v .. "\n"), {}), "scale=" .. v)
    end
    assert(deep_eq(style("font = 12\n"), {}))
    assert(deep_eq(style("[font]\nsize = 12\n"), {}))
    fx.write_theme({ shell = "[font]\nbase-size = 12\n" })
    fx.write_override("[font]\nbase-size = 48\n")
    assert(deep_eq(fx.payload().style, { fontBaseSize = 48 }))
    fx.write_override("[font]\nbase-size = 99\n")
    assert(deep_eq(fx.payload().style, {}))
  end)
end)

suite.test("font family is validated and override wins", function()
  with_fx(function(fx)
    fx.write_theme({ shell = '[font]\nfamily = "Atkinson Hyperlegible"\n' })
    assert(deep_eq(fx.payload().style, { fontFamily = "Atkinson Hyperlegible" }))
    fx.write_override('[font]\nfamily = "Personal Font"\n')
    assert(deep_eq(fx.payload().style, { fontFamily = "Personal Font" }))
    fx.write_override('[font]\nfamily = "bad;command"\n')
    assert(deep_eq(fx.payload().style, {}))
  end)
end)

suite.test("broken inputs degrade independently", function()
  with_fx(function(fx)
    fx.write_theme({ colors = COLORS, shell = '[menu\nbackground = "#123456"\n' })
    fx.assert_payload({ palette = PALETTE, surfaces = {}, style = {} })

    fx.write_theme({ colors = 'foreground = "#112233\n', shell = '[menu]\nbackground = "#123456"\n' })
    fx.assert_payload({ palette = DEFAULTS, surfaces = { ["menu.background"] = "#123456" }, style = {} })

    fx.write_theme({ colors = COLORS, shell = '[menu]\nbackground = "#123456"\n\255\254\n' })
    fx.assert_payload({ palette = PALETTE, surfaces = {}, style = {} })

    fx.write_theme({ shell = '[menu]\nbackground = "#123456"\n' })
    fx.assert_payload({ palette = PALETTE, surfaces = { ["menu.background"] = "#123456" }, style = {} })

    if tonumber(ffi.C.geteuid()) ~= 0 then
      local secret = fx.theme("colors.toml")
      fx.write(secret, COLORS)
      P.chmod(secret, 0)
      local ok, err = pcall(function()
        fx.assert_payload({ palette = DEFAULTS, surfaces = { ["menu.background"] = "#123456" }, style = {} })
      end)
      P.chmod(secret, tonumber("644", 8))
      if not ok then error(err, 0) end
    end

    local surviving = { ["menu.background"] = "#123456" }
    fx.write(fx.theme("colors.toml"), 'foreground = "#112233"\n# ' .. string.rep("x", LIMIT) .. "\n")
    fx.assert_payload({ palette = DEFAULTS, surfaces = surviving, style = {} })

    local filler = LIMIT - #'foreground = "#112233"\n# \n' - 1
    fx.write(fx.theme("colors.toml"), 'foreground = "#112233"\n# ' .. string.rep("x", filler) .. "\n")
    fx.assert_payload({ palette = ONLY_FOREGROUND, surfaces = surviving, style = {} })

    for _, name in ipairs({ "colors.toml", "shell.toml" }) do
      P.unlink(fx.theme(name))
      P.makedirs(fx.theme(name))
    end
    fx.assert_payload({ palette = DEFAULTS, surfaces = {}, style = {} })
  end)
end)

suite.test("an oversize file is never read past the limit", function()
  with_fx(function(fx)
    local fifo = fx.theme("colors.toml")
    P.makedirs(fx.theme())
    assert(ffi.C.mkfifo(fifo, tonumber("600", 8)) == 0)
    -- Spawn a tiny LuaJIT feeder that writes LIMIT+100 bytes and waits without closing.
    local feeder = fx.base .. "/feed.lua"
    fx.write(feeder, string.format([[
      local f = io.open(%q, "wb")
      if f then
        f:setvbuf("no")
        f:write('foreground = "#112233"\n# ' .. string.rep("x", %d) .. "\n")
        f:flush()
        os.execute("sleep 10")
        f:close()
      end
    ]], fifo, LIMIT))
    local pid = ffi.C.fork()
    if pid == 0 then
      local argv = ffi.new("const char*[3]", { "luajit", feeder, nil })
      ffi.C.execvp("luajit", ffi.cast("char* const*", argv))
      ffi.C._exit(127)
    end
    local ok, err = pcall(function()
      fx.assert_payload({ palette = DEFAULTS, surfaces = {}, style = {} })
    end)
    ffi.C.kill(pid, 9)
    ffi.C.waitpid(pid, nil, 0)
    if not ok then error(err, 0) end
  end)
end)

suite.test("paths with spaces are ordinary paths", function()
  with_fx(function(fx)
    local spaced = fx.base .. "/a theme dir"
    fx.write_theme({ colors = COLORS, shell = SHELL, directory = spaced })
    local spaced_override = fx.base .. "/an override file.toml"
    fx.write(spaced_override, '[menu]\nbackground = "#0f0f0f"\n')
    local expected = fx.payload("--theme-dir", spaced, "--override", spaced_override)
    assert(deep_eq(expected.palette, PALETTE))
    assert(deep_eq(expected.style, { fontBaseSize = 14, spacingScale = 0.8 }))
    fx.write_theme({ colors = COLORS, shell = SHELL })
    fx.write_override('[menu]\nbackground = "#0f0f0f"\n')
    assert(deep_eq(fx.payload(), expected))
  end)
end)

suite.test("defaults read the documented locations", function()
  with_fx(function(fx)
    fx.write_theme({ colors = COLORS, shell = '[menu]\nbackground = "#112233"\n' })
    fx.write_override('[menu]\ntext = "#445566"\n')
    fx.assert_payload({
      palette = PALETTE,
      surfaces = { ["menu.background"] = "#112233", ["menu.text"] = "#445566" },
      style = {},
    })
  end)
end)

suite.test("theme default falls back to home", function()
  with_fx(function(fx)
    fx.env.XDG_STATE_HOME = nil
    fx.write(fx.home .. "/.local/state/tamlinux/current/theme/colors.toml", 'foreground = "#123456"\n')
    eq(fx.payload().palette.foreground, "#123456")
  end)
end)

suite.test("theme does not read historical distribution state", function()
  with_fx(function(fx)
    fx.write(fx.home .. "/.local/state/omarchy/current/theme/colors.toml", 'foreground = "#000001"\n')
    assert(deep_eq(fx.payload().palette, DEFAULTS))
    fx.write_theme({ colors = 'foreground = "#abcdef"\n' })
    eq(fx.payload().palette.foreground, "#abcdef")
  end)
end)

suite.test("explicit paths beat the defaults", function()
  with_fx(function(fx)
    fx.write_theme({ colors = COLORS })
    fx.write_override('[menu]\nbackground = "#111111"\n')
    local chosen = fx.base .. "/chosen theme"
    fx.write_theme({ colors = 'foreground = "#010101"\n', directory = chosen })
    local chosen_override = fx.base .. "/chosen override.toml"
    fx.write(chosen_override, '[menu]\nbackground = "#020202"\n')
    fx.assert_payload({
      palette = palette_of("#010101"),
      surfaces = { ["menu.background"] = "#020202" },
      style = {},
    }, "--theme-dir", chosen, "--override", chosen_override)
    fx.assert_payload({ palette = DEFAULTS, surfaces = {}, style = {} },
      "--theme-dir", fx.base .. "/absent theme",
      "--override", fx.base .. "/absent override.toml")
  end)
end)

suite.test("the text size state wins over the override", function()
  with_fx(function(fx)
    fx.write_theme({ colors = COLORS, shell = "[font]\nbase-size = 14\n[spacing]\nscale = 1.5\n" })
    fx.write_override("[font]\nbase-size = 11\n")
    fx.write(fx.state_file(), "[font]\nbase-size = 16\n")
    assert(deep_eq(fx.payload().style, { fontBaseSize = 16, spacingScale = 1.5 }))
    fx.write(fx.state_file(), "[spacing]\nscale = 2\n")
    assert(deep_eq(fx.payload().style, { fontBaseSize = 11, spacingScale = 2 }))
    local chosen = fx.base .. "/chosen state.toml"
    fx.write(chosen, "[font]\nbase-size = 9\n")
    assert(deep_eq(fx.payload("--state", chosen).style, { fontBaseSize = 9, spacingScale = 1.5 }))
    assert(deep_eq(fx.payload("--state", fx.base .. "/absent.toml").style, { fontBaseSize = 11, spacingScale = 1.5 }))
  end)
end)

suite.test("the state default falls back to home", function()
  with_fx(function(fx)
    fx.env.XDG_STATE_HOME = nil
    fx.write(fx.home .. "/.local/state/tamlinux/shell.toml", "[font]\nbase-size = 13\n")
    assert(deep_eq(fx.payload().style, { fontBaseSize = 13 }))
  end)
end)

suite.test("help is usage and unknown option exits 2", function()
  with_fx(function(fx)
    local r = fx.run_cli("--help")
    eq(r.code, 0)
    eq(r.stderr, "")
    assert(r.stdout:sub(1, 29) == "usage: tam-theme-payload [-h]", r.stdout)
    contains(r.stdout, "--theme-dir")
    contains(r.stdout, "--override")
    contains(r.stdout, "--state")
    eq(fx.run_cli("--nope").code, 2)
  end)
end)

suite.test("the adapter writes nothing", function()
  with_fx(function(fx)
    fx.write_theme({ colors = COLORS, shell = SHELL })
    local function snapshot(root)
      local out = {}
      local function walk(dir, rel)
        for _, name in ipairs(P.listdir(dir) or {}) do
          local p = dir .. "/" .. name
          local r = rel == "" and name or (rel .. "/" .. name)
          local st = P.lstat(p)
          if st and st.is_file then
            out[r] = tostring(st.size) .. ":" .. tostring(st.mode)
          else
            out[r] = "other"
            if st and st.is_dir then walk(p, r) end
          end
        end
      end
      walk(root, "")
      return out
    end
    local before = snapshot(fx.base)
    fx.payload()
    assert(deep_eq(snapshot(fx.base), before))
  end)
end)

suite.test("the adapter has no way to reach outside itself", function()
  local text = assert(P.read_file(SCRIPT))
  for _, forbidden in ipairs({
    "os%.execute", "io%.popen", "posix%.run", "os%.remove", "os%.rename",
    "loadstring", "loadfile", "dofile", "ffi%.C%.fork", "ffi%.C%.exec",
  }) do
    assert(not text:find(forbidden), "forbidden pattern found: " .. forbidden)
  end
end)

suite.test("the script is executable luajit with a trailing newline", function()
  local st = P.stat(SCRIPT)
  assert(st and st.is_file, "script missing")
  assert(bit.band(st.mode, tonumber("111", 8)) ~= 0, "script not executable")
  local text = assert(P.read_file(SCRIPT))
  assert(text:sub(1, 2) == "#!", "missing shebang")
  local first_line = text:match("^([^\n]+)")
  assert(first_line:find("luajit", 1, true), "expected luajit shebang: " .. first_line)
  assert(text:sub(-1) == "\n", "no trailing newline")
  local chunk, err = loadstring(text:gsub("^#![^\n]*\n", "\n"), "@" .. SCRIPT)
  assert(chunk, err)
end)

-- Regression coverage for parser and numeric limits (from test_theme_payload_edges.py)

suite.test("huge style integers are omitted without losing surfaces", function()
  with_fx(function(fx)
    for _, number in ipairs({ string.rep("9", 400), "-" .. string.rep("9", 400) }) do
      fx.write_theme({
        colors = COLORS,
        shell = '[menu]\nbackground = "#123456"\n'
          .. "[font]\nbase-size = " .. number .. "\n"
          .. "[spacing]\nscale = " .. number .. "\n",
      })
      fx.assert_payload({
        palette = PALETTE,
        surfaces = { ["menu.background"] = "#123456" },
        style = {},
      })
    end
  end)
end)

suite.test("huge alpha integers clamp before float conversion", function()
  with_fx(function(fx)
    for _, pair in ipairs({
      { string.rep("9", 400), "#123456" },
      { "-" .. string.rep("9", 400), "#00123456" },
    }) do
      fx.write_theme({
        colors = COLORS,
        shell = '[menu]\nbackground = "#123456"\nbackground-alpha = ' .. pair[1] .. "\n",
      })
      fx.assert_payload({
        palette = PALETTE,
        surfaces = { ["menu.background"] = pair[2] },
        style = {},
      })
    end
  end)
end)

suite.test("parser limits discard only the affected input file", function()
  with_fx(function(fx)
    for _, body in ipairs({
      "unused = " .. string.rep("9", 5000) .. "\n",
      "unused = " .. string.rep("[", 1500) .. "0" .. string.rep("]", 1500) .. "\n",
    }) do
      fx.write_theme({ colors = COLORS, shell = body })
      fx.write_override("[font]\nbase-size = 11\n")
      fx.assert_payload({ palette = PALETTE, surfaces = {}, style = { fontBaseSize = 11 } })
      fx.write_theme({ colors = body, shell = '[menu]\nbackground = "#123456"\n' })
      fx.assert_payload({ palette = DEFAULTS, surfaces = { ["menu.background"] = "#123456" }, style = { fontBaseSize = 11 } })
      fx.write_theme({ colors = COLORS })
      fx.write_override(body)
      fx.assert_payload({ palette = PALETTE, surfaces = { ["menu.background"] = "#123456" }, style = {} })
    end
  end)
end)

return suite
