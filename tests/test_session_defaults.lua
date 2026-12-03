--- Evaluate the session defaults with a recording harness, never a live one.
local H = require("harness")

local ROOT = H.ROOT
local DESKTOP = ROOT .. "/src/desktop"
local SESSION = DESKTOP .. "/session"
local LUAJIT = os.getenv("LUAJIT") or "luajit"

local T = H.suite("test_session_defaults")

T("editor default replaces inherited launcher and preserves personal choices", function()
  for _, c in ipairs({
    { nil, "tam-launch-editor --inline" },
    { "", "tam-launch-editor --inline" },
    { "omarchy-launch-editor --inline", "tam-launch-editor --inline" },
    { "micro", "micro" },
    { "/personal/editor --wait", "/personal/editor --wait" },
  }) do
    local old, expected = c[1], c[2]
    local env = { HOME = "/user-home", PATH = "/usr/bin" }
    if old ~= nil then env.EDITOR = old end
    local r = H.run({ "/bin/bash", "-c", '. "$1"; printf %s "$EDITOR"',
      "test", SESSION .. "/uwsm-env" }, { env = env, timeout = 10 })
    H.eq(r.code, 0, r.err)
    H.eq(r.out, expected, "editor=" .. tostring(old))
  end
end)

T("uwsm boundary discards prior owner variables and keeps user roots", function()
  local env = {
    HOME = "/user-home", PATH = "/usr/bin", XDG_CONFIG_HOME = "/personal-config",
    OMARCHY_PATH = "/prior-owner", OMARCHY_CUSTOM = "/prior-choice",
    TAMLINUX_MENU_EXTENSION = "/personal-menu",
  }
  local r = H.run({ "/bin/bash", "-c", '. "$1"; /usr/bin/env', "test", SESSION .. "/uwsm-env" },
    { env = env, timeout = 10 })
  H.eq(r.code, 0, r.err)
  local got = {}
  for _, line in ipairs(H.splitlines(r.out)) do
    local k, v = line:match("^([^=]*)=(.*)$")
    if k then got[k] = v end
  end
  for k in pairs(got) do H.ok(k:sub(1, 8) ~= "OMARCHY_", "leaked " .. k) end
  H.eq(got.XDG_CONFIG_HOME, "/personal-config")
  H.eq(got.TAMLINUX_MENU_EXTENSION, "/personal-menu")
  H.eq(got.TAMLINUX_SESSION, "1")
  H.eq(got.XDG_CURRENT_DESKTOP, "tam-pane")
  H.eq(got.XDG_SESSION_DESKTOP, "tam-pane")
  H.contains(got.UWSM_FINALIZE_VARNAMES or "", "TAM_PANE_SOCKET")
  H.contains(got.UWSM_WAIT_VARNAMES or "", "TAM_PANE_SOCKET")
end)

T("uwsm env preserves tam pane identity and wait finalise vars", function()
  local env = { HOME = "/user-home", PATH = "/usr/bin", XDG_CURRENT_DESKTOP = "tam-pane" }
  local r = H.run({ "/bin/bash", "-c", '. "$1"; /usr/bin/env', "test", SESSION .. "/uwsm-env" },
    { env = env, timeout = 10 })
  H.eq(r.code, 0, r.err)
  local got = {}
  for _, line in ipairs(H.splitlines(r.out)) do
    local k, v = line:match("^([^=]*)=(.*)$")
    if k then got[k] = v end
  end
  H.eq(got.XDG_CURRENT_DESKTOP, "tam-pane")
  H.eq(got.XDG_SESSION_DESKTOP, "tam-pane")
  local function has(var)
    for w in (got[var] or ""):gmatch("%S+") do
      if w == "TAM_PANE_SOCKET" then return true end
    end
    return false
  end
  H.ok(has("UWSM_FINALIZE_VARNAMES"))
  H.ok(has("UWSM_WAIT_VARNAMES"))
end)

T("tam pane session defaults evaluate in sandbox contract", function()
  local temp = H.tmpdir("pane-session")
  local home = temp
  local share_lua = SESSION .. "/tam-pane.lua"
  local user_lua = home .. "/user-tam-pane.lua"
  H.write(user_lua, "local code, err = tp.read_file(" .. string.format("%q", share_lua) .. ")\n"
    .. "assert(code, err)\n"
    .. "assert(load(code, " .. string.format("%q", "@" .. share_lua) .. ', "t"))()\n')
  local harness = home .. "/harness.lua"
  H.write(harness, [==[
local real_open = io.open
io = nil; os = nil; package = nil; debug = nil; dofile = nil; loadfile = nil
local hooks = {}
tp = {
  home = "",
  config_dir = "",
  read_file = function(path)
    local f, err = real_open(path, "rb")
    if not f then return nil, err end
    local data = f:read("*a"); f:close(); return data
  end,
  include = function(path, opt)
    local f, err = real_open(path, "rb")
    if not f then if opt then return false end error(err) end
    local data = f:read("*a"); f:close()
    assert(load(data, "@" .. path, "t"))(); return true
  end,
  config = function(t) print("CONFIG\t" .. tostring(t.terminal or "") .. "\t" .. tostring(t.cursor_theme or "")) end,
  dsp = setmetatable({}, { __index = function(_, k) return function(v) return k .. ":" .. tostring(v or "") end end }),
  clear_binds = function() end,
  rule = function() end,
  monitor = function() end,
  mouse_bind = function(k, a) print("MOUSE\t" .. k .. "=" .. tostring(a)) end,
  bind = function(k, a) print("BIND\t" .. k .. "=" .. tostring(a)) end,
  on = function(ev, fn) hooks[ev] = fn end,
  spawn = function(cmd) print("SPAWN\t" .. cmd) end,
  capture = function(cmd)
    if type(cmd) == "table" then print("CAPTURE\t" .. table.concat(cmd, " "))
    else print("CAPTURE\t" .. tostring(cmd)) end
  end,
}
local Entry, err = tp.read_file(arg[1])
assert(Entry, err)
assert(load(Entry, "@" .. arg[1], "t"))()
if hooks.startup then hooks.startup() end
]==])
  local r = H.run({ LUAJIT, harness, user_lua }, { timeout = 10 })
  H.eq(r.code, 0, r.err)
  H.contains(r.out, "CONFIG\t/usr/bin/tamlinux/tam-launch-terminal --tam-last\tAdwaita")
  H.contains(r.out, "BIND\tMeta+Return=spawn:/usr/bin/tamlinux/tam-launch-terminal --tam-last")
  H.contains(r.out, "SPAWN\t/usr/bin/python3 -I /usr/lib/tamlinux/current/share/tamlinux/session/session-owner.py ready")
  H.contains(r.out, "CAPTURE\t/usr/lib/tamlinux/current/bin/xdg-desktop-portal-tamlinux")
  local ci = r.out:find("CAPTURE\t/usr/lib/tamlinux/current/bin/xdg-desktop-portal-tamlinux", 1, true)
  local si = r.out:find("SPAWN\t/usr/bin/python3 -I /usr/lib/tamlinux/current/share/tamlinux/session/session-owner.py ready", 1, true)
  H.not_nil(ci)
  H.not_nil(si)
  H.less(ci, si)
end)
