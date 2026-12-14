-- Preserving GTK 4 integration in disposable homes and state directories.
-- Ported from test_gtk4_adapter.py.

local ffi = require("ffi")
local test = require("tam_test")

local function script_dir()
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  ffi.cdef[[
    char *realpath(const char *path, char *resolved_path);
    void free(void *ptr);
    int setenv(const char *name, const char *value, int overwrite);
    int unsetenv(const char *name);
  ]]
  local r = ffi.C.realpath(src, nil)
  local resolved = r ~= nil and ffi.string(r) or src
  if r ~= nil then ffi.C.free(r) end
  return resolved:match("^(.*)/[^/]+$") or "."
end

local TESTS_DIR = script_dir()
local SRC_ROOT = TESTS_DIR:match("^(.*)/commands/tam%-theme%-set/tests$")
local HOME = os.getenv("HOME") or ""
package.path = SRC_ROOT .. "/../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local P = require("tam.posix")

local ENGINE_PATH = SRC_ROOT .. "/desktop/theme/engine.lua"
local function load_engine()
  local src = assert(P.read_file(ENGINE_PATH))
  src = src:gsub("^#![^\n]*\n", "\n")
  local chunk, err = loadstring(src, "@" .. ENGINE_PATH)
  assert(chunk, err)
  return chunk("__tam_theme_engine_module__")
end

local engine = load_engine()
local orig_media_supported = engine.gtk4_media_supported
local orig_prepare_gtk4_pair = engine.prepare_gtk4_pair

local function eq(a, b)
  assert(a == b, "expected " .. tostring(b) .. ", got " .. tostring(a))
end

local function contains(haystack, needle)
  assert(tostring(haystack):find(needle, 1, true),
    "expected " .. tostring(needle) .. " in " .. tostring(haystack))
end

local function with_fx(fn)
  local root = assert(P.mkdtemp("gtk4-adapter-"))
  local home = root .. "/home"; P.makedirs(home)
  local config = root .. "/config"
  local state = root .. "/state/tamlinux"
  local current = state .. "/current"; P.makedirs(current)
  local bin = root .. "/bin"; P.makedirs(bin)

  local function stub(cmd, body)
    local p = bin .. "/" .. cmd
    P.unlink(p)
    assert(P.write_file(p, "#!/bin/bash\n" .. body .. "\n"))
    P.chmod(p, tonumber("755", 8))
  end

  for _, cmd in ipairs({ "tam-theme-set-templates", "tam-theme-color", "tam-theme-colors-from-alacritty" }) do
    assert(P.symlink(SRC_ROOT .. "/commands/" .. cmd .. "/" .. cmd, bin .. "/" .. cmd))
  end
  for _, name in ipairs(engine.ADAPTERS) do
    stub("tam-theme-set-" .. name, "exit 0")
  end
  for _, name in ipairs({ "terminal", "compositor", "btop", "opencode", "helix" }) do
    stub("tam-restart-" .. name, "exit 0")
  end
  stub("tam-hook", "exit 0")

  local saved_env = {}
  local new_env = {
    HOME = home,
    XDG_CONFIG_HOME = config,
    XDG_STATE_HOME = root .. "/state",
    XDG_CACHE_HOME = root .. "/cache",
    TAMLINUX_ASSETS_DIR = SRC_ROOT .. "/desktop/assets",
    TAMLINUX_THEME_OFFLINE = "",
    DBUS_SESSION_BUS_ADDRESS = "",
    PATH = bin .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
  }
  for k, v in pairs(new_env) do
    saved_env[k] = os.getenv(k)
    ffi.C.setenv(k, v, 1)
  end

  engine.set_paths({
    HOME = home,
    CONFIG = config,
    STATE = state,
    CURRENT = current,
    BACKGROUND_SELECTION = current .. "/background.selection",
    CACHE = root .. "/cache/tamlinux",
    ASSETS = SRC_ROOT .. "/desktop/assets",
  })
  engine.gtk4_media_supported = function() return true end
  engine.prepare_gtk4_pair = orig_prepare_gtk4_pair
  engine.sync_shell = function() end
  engine.gtk4_lib = "libgtk-4.so.1"

  local fx = {
    root = root, home = home, config = config, state = state, current = current,
    css = config .. "/gtk-4.0/gtk.css",
    stub = stub,
  }

  function fx.capture_stderr(call_fn)
    local buf = {}
    local prev = engine.stderr
    engine.stderr = { write = function(_, s) buf[#buf + 1] = tostring(s) end }
    local ok, err = pcall(call_fn)
    engine.stderr = prev
    if not ok then error(err, 0) end
    return table.concat(buf)
  end

  local ok, err = pcall(fn, fx)

  engine.stderr = io.stderr
  engine.gtk4_media_supported = orig_media_supported
  engine.prepare_gtk4_pair = orig_prepare_gtk4_pair
  engine.gtk4_lib = "libgtk-4.so.1"
  for k, v in pairs(saved_env) do
    if v == nil then ffi.C.unsetenv(k) else ffi.C.setenv(k, v, 1) end
  end
  P.rmtree(root)
  if not ok then error(err, 0) end
end

local suite = test.suite("tam-theme-set-gtk4")

suite.test("both variants share one adaptive file and switch away preserves user control", function()
  with_fx(function(fx)
    local msg = fx.capture_stderr(function() engine.set_theme("tamarack-dark") end)
    assert(P.is_link(fx.css))
    eq(P.readlink(fx.css), fx.current .. "/theme/gtk4-adaptive.css")
    local dark = assert(P.read_file(fx.css))
    local dark_css = assert(P.read_file(fx.current .. "/theme/gtk4.css"))
    contains(dark, "@media (prefers-color-scheme: dark)")
    contains(dark, "@media (prefers-color-scheme: light)")
    contains(dark, "#e4e6d8")
    contains(dark, "#18231b")
    contains(msg, "restart already-open applications")

    msg = fx.capture_stderr(function() engine.set_theme("tamarack-light") end)
    local light_css = assert(P.read_file(fx.current .. "/theme/gtk4.css"))
    eq(assert(P.read_file(fx.css)), dark)
    eq(dark, string.format("@media (prefers-color-scheme: dark) {\n%s\n}\n@media (prefers-color-scheme: light) {\n%s\n}\n",
      dark_css, light_css))
    assert(not msg:find("restart already-open applications", 1, true))

    msg = fx.capture_stderr(function() engine.set_theme("tokyo-night") end)
    assert(not P.lexists(fx.css))
    contains(msg, "restart already-open applications")
  end)
end)

suite.test("existing personal css file is never replaced", function()
  with_fx(function(fx)
    P.makedirs(P.dirname(fx.css))
    assert(P.write_file(fx.css, "/* personal */\n"))
    local msg = fx.capture_stderr(function() engine.set_theme("tamarack-dark") end)
    assert(not P.is_link(fx.css))
    eq(assert(P.read_file(fx.css)), "/* personal */\n")
    contains(msg, "preserving existing personal stylesheet")
  end)
end)

suite.test("personal dangling symlink is never replaced", function()
  with_fx(function(fx)
    P.makedirs(P.dirname(fx.css))
    assert(P.symlink("personal.css", fx.css))
    fx.capture_stderr(function() engine.set_theme("tamarack-dark") end)
    eq(P.readlink(fx.css), "personal.css")
  end)
end)

suite.test("failed later adapter restores absence and previous theme", function()
  with_fx(function(fx)
    engine.set_theme("tokyo-night")
    fx.stub("tam-theme-set-browser", "exit 7")
    local ok = pcall(engine.set_theme, "tamarack-dark")
    assert(not ok)
    assert(not P.lexists(fx.css))
    eq(assert(P.read_file(fx.current .. "/theme.name")), "tokyo-night\n")
  end)
end)

suite.test("failed switch restores owned link and previous palette", function()
  with_fx(function(fx)
    fx.capture_stderr(function() engine.set_theme("tamarack-dark") end)
    local original = assert(P.read_file(fx.css))
    fx.stub("tam-theme-set-browser", "exit 7")
    local ok = pcall(engine.set_theme, "tamarack-light")
    assert(not ok)
    assert(P.is_link(fx.css))
    eq(assert(P.read_file(fx.css)), original)
    eq(assert(P.read_file(fx.current .. "/theme.name")), "tamarack-dark\n")
  end)
end)

suite.test("variant color override is in pair in either direction", function()
  with_fx(function(fx)
    local user = fx.config .. "/tamlinux/themes/tamarack-dark"
    P.makedirs(user)
    local modified = engine.tamarack_colors("dark"):gsub("#e4e6d8", "#f0f1ea")
    assert(P.write_file(user .. "/colors.toml", modified))
    fx.capture_stderr(function() engine.set_theme("tamarack-light") end)
    local pair = assert(P.read_file(fx.css))
    contains(pair, "#f0f1ea")
    fx.capture_stderr(function() engine.set_theme("tamarack-dark") end)
    eq(assert(P.read_file(fx.css)), pair)
  end)
end)

suite.test("personal template is preserved and not nested", function()
  with_fx(function(fx)
    local tpl = fx.config .. "/tamlinux/themed/gtk4.css.tpl"
    P.makedirs(P.dirname(tpl))
    assert(P.write_file(tpl, "/* personal */\n"))
    fx.capture_stderr(function() engine.set_theme("tamarack-dark") end)
    assert(not P.lexists(fx.css))
    eq(assert(P.read_file(fx.current .. "/theme/gtk4.css")), "/* personal */\n")
  end)
end)

suite.test("personal variant css disables only our link", function()
  with_fx(function(fx)
    fx.capture_stderr(function() engine.set_theme("tamarack-dark") end)
    local personal = fx.config .. "/tamlinux/themes/tamarack-light/gtk4.css"
    P.makedirs(P.dirname(personal))
    assert(P.write_file(personal, "/* personal variant */\n"))
    local msg = fx.capture_stderr(function() engine.set_theme("tamarack-light") end)
    assert(not P.lexists(fx.css))
    eq(assert(P.read_file(personal)), "/* personal variant */\n")
    eq(assert(P.read_file(fx.current .. "/theme/gtk4.css")), "/* personal variant */\n")
    contains(msg, "restart already-open applications")
  end)
end)

suite.test("unsupported gtk does not install managed css", function()
  with_fx(function(fx)
    engine.gtk4_media_supported = function() return false end
    local msg = fx.capture_stderr(function() engine.set_theme("tamarack-dark") end)
    assert(not P.lexists(fx.css))
    contains(msg, "GTK 4.20 or newer")
  end)
end)

suite.test("missing library lookup is treated as unsupported", function()
  with_fx(function()
    engine.gtk4_lib = "libgtk-4-nonexistent-999.so.0"
    eq(orig_media_supported(), false)
  end)
end)

suite.test("unavailable alternate palette does not block theme switch", function()
  with_fx(function(fx)
    engine.prepare_gtk4_pair = function() error("unavailable") end
    local msg = fx.capture_stderr(function() engine.set_theme("tamarack-dark") end)
    eq(assert(P.read_file(fx.current .. "/theme.name")), "tamarack-dark\n")
    assert(not P.lexists(fx.css))
    contains(msg, "adaptive palette unavailable")
  end)
end)

suite.test("offline theme change preserves the managed css target", function()
  with_fx(function(fx)
    fx.capture_stderr(function() engine.set_theme("tamarack-dark") end)
    local before = assert(P.read_file(fx.css))
    ffi.C.setenv("TAMLINUX_THEME_OFFLINE", "1", 1)
    engine.set_theme("tokyo-night")
    assert(P.is_link(fx.css))
    eq(assert(P.read_file(fx.css)), before)
  end)
end)

return suite
