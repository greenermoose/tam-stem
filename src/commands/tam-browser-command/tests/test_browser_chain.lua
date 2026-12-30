-- Installed browser/focus chains with isolated XDG state and recorded IPC.
local HOME = os.getenv("HOME") or ""
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local json = require("tam.json")
local posix = require("tam.posix")
local suite = T.suite("tam-browser-command")

local COMMANDS = posix.realpath("..")
local TWIG_COMMANDS = posix.realpath("../../../../tam-twig/src/commands")
local LUA_ROOT = posix.realpath("../../../../libtam/lua")
  or (HOME ~= "" and posix.realpath(HOME .. "/.local/share/tamlinux/lua"))
  or posix.realpath("/usr/share/tamlinux/lua")

local function command_dir(name)
  local own = COMMANDS .. "/" .. name
  if H.isdir(own) then return own end
  if TWIG_COMMANDS then return TWIG_COMMANDS .. "/" .. name end
  return nil
end

local NAMES = {
  "tam-browser-command", "tam-default-browser", "tam-launch-browser",
  "tam-launch-webapp", "tam-pane-focus-app", "tam-launch-or-focus",
  "tam-launch-or-focus-webapp", "tam-launch-or-focus-tui", "tam-launch-tui",
  "tam-notification-send", "tam-settings-preserve",
}

local RECORDER = [=[#!/usr/bin/env lua5.5
package.path = ]=] .. string.format("%q", LUA_ROOT .. "/?.lua") .. [=[ .. ";" .. package.path
local ffi = require("ffi")
local json = require("tam.json")
local posix = require("tam.posix")

local name = posix.basename(arg[0])
local args = json.array()
for i = 1, #arg do args[i] = arg[i] end

local log = assert(io.open(os.getenv("TEST_LOG"), "ab"))
log:write(json.encode({
  name = name,
  args = args,
  browser = os.getenv("BROWSER") or json.null,
}) .. "\n")
log:close()

local function exec_list(list)
  local cargv = ffi.new("char *[?]", #list + 1)
  for i = 1, #list do cargv[i - 1] = ffi.cast("char *", list[i]) end
  cargv[#list] = nil
  ffi.C.execvp(list[1], cargv)
  os.exit(127)
end

local function slice(t, from)
  local out = {}
  for i = from, #t do out[#out + 1] = t[i] end
  return out
end

local function has(t, v)
  for i = 1, #t do if t[i] == v then return i end end
  return nil
end

local function env_true(k)
  local v = os.getenv(k)
  return v ~= nil and v ~= ""
end

if name == "xdg-settings" then
  if env_true("TEST_XDG_FAIL") then os.exit(1) end
  if args[1] == "get" then
    local d = os.getenv("TEST_DEFAULT")
    if d == nil then d = "chromium.desktop" end
    print(d)
  end
elseif name == "xdg-mime" then
  print("chromium.desktop")
elseif name == "systemd-run" then
  if env_true("TEST_RUN_FAIL") then os.exit(1) end
  local idx = assert(has(args, "tam-app"))
  exec_list(slice(args, idx))
elseif name == "setsid" or name == "tam-app" then
  if name == "tam-app" then
    if args[1] == "-t" and args[2] == "service" then args = slice(args, 3) end
    assert(args[1] == "--")
    args = slice(args, 2)
  end
  exec_list(args)
elseif name == "hyprctl" then
  if args[1] == "clients" and args[2] == "-j" then
    print(os.getenv("TEST_CLIENTS") or "[]")
  elseif env_true("TEST_LUA_FAIL") and args[2] and args[2]:sub(1, 3) == "hl." then
    os.exit(1)
  end
elseif name == "tam-pane" then
  if args[1] == "msg" and args[2] == "windows" then
    local wins = json.decode(os.getenv("TEST_WINDOWS") or "[]")
    for _, w in ipairs(wins) do
      print(("window\tapp_id=%s\ttitle=%s"):format(w.app_id or "", w.title or ""))
    end
  elseif args[1] == "msg" and args[2] == "dispatch" and args[3] == "focus_app" then
    if env_true("TEST_FOCUS_FAIL") then os.exit(1) end
  end
elseif has(args, "--help") and env_true("TEST_FIREFOX") then
  print("MOZ_LOG")
end
]=]

local STAGE_DIR = nil

local function ensure_stage()
  if STAGE_DIR then return STAGE_DIR end
  local missing = {}
  for _, name in ipairs(NAMES) do
    local d = command_dir(name)
    if not d or not H.isdir(d) then missing[#missing + 1] = name end
  end
  if #missing > 0 then T.skip("sibling tam-twig checkout lacks " .. table.concat(missing, ", ")) end
  STAGE_DIR = P.tmpdir("tam-browser-stage")
  for _, name in ipairs(NAMES) do
    local r = P.run({ "make", "install", "PREFIX=" .. STAGE_DIR }, { cwd = command_dir(name), timeout = 30 })
    T.eq(r.code, 0, name .. " install failed:\n" .. r.stderr)
  end
  -- Grow stages libtam's shared Lua modules for these commands.
  local lua_dir = STAGE_DIR .. "/share/tamlinux/lua"
  H.mkdirp(lua_dir)
  local copied = P.run({ "cp", "-r", COMMANDS .. "/../../../libtam/lua/tam", lua_dir })
  T.eq(copied.code, 0, copied.stderr)
  return STAGE_DIR
end

local function with_fixture(fn)
  local prefix = ensure_stage()
  T.with_tempdir(function(root)
    local bindir = root .. "/host-bin"
    local log = root .. "/calls.jsonl"
    local home = root .. "/home"
    local data = root .. "/data"
    H.mkdirp(bindir)
    H.mkdirp(home)
    local base_env = {
      HOME = home,
      PATH = prefix .. "/bin:" .. bindir,
      LUA_CPATH_5_5 = os.getenv("LUA_CPATH_5_5"),
      XDG_DATA_HOME = data,
      XDG_DATA_DIRS = root .. "/system-data",
      XDG_CONFIG_HOME = root .. "/config",
      TEST_LOG = log,
      TEST_DEFAULT = "chromium.desktop",
      BROWSER = "must-be-unset",
      LANG = "C",
    }
    for _, name in ipairs({ "lua5.5", "bash", "env", "jq", "grep", "date", "basename", "head", "awk" }) do
      local prog = assert(posix.which(name), "missing " .. name)
      H.symlink(prog, bindir .. "/" .. name)
    end
    for _, name in ipairs({
      "xdg-settings", "xdg-mime", "systemd-run", "tam-app",
      "setsid", "hyprctl", "tam-pane", "tam-launch-terminal",
      "busctl", "xdg-terminal-exec", "chromium", "firefox",
    }) do
      local p = bindir .. "/" .. name
      H.write(p, RECORDER)
      H.chmod("755", p)
    end

    local function desktop(name, command, dir_root, extra)
      local path = (dir_root or data) .. "/applications/" .. name
      H.mkdirp(posix.dirname(path))
      H.write(path, "[Desktop Entry]\nType=Application\nName=Browser Name\nExec=" .. command .. "\n" .. (extra or ""))
      return path
    end

    desktop("chromium.desktop", 'chromium --profile-directory="Default Profile" %U')

    -- records: a detached launch must be recorded before this returns, because
    -- the runner then ends the process group. Wait, within a bound, for that
    -- many chromium calls.
    local WAIT = [=[
want=$1; shift
"$@"; code=$?
for ((i = 0; i < 250; i++)); do
  (($(grep -c '"name": *"chromium"' "$TEST_LOG") >= want)) && exit "$code"
  /bin/sleep 0.02
done
exit 99
]=]
    local function run_cmd(name, args, extra_env, records)
      local env = {}
      for k, v in pairs(base_env) do env[k] = v end
      for k, v in pairs(extra_env or {}) do env[k] = v end
      local argv = { prefix .. "/bin/" .. name }
      if records then
        argv = { "/bin/bash", "-c", WAIT, "wait", tostring(records), argv[1] }
      end
      for _, a in ipairs(args or {}) do argv[#argv + 1] = a end
      return P.run(argv, { cwd = home, env = env, clear_env = true, timeout = 10 })
    end

    local function calls(name)
      if not H.isfile(log) then return {} end
      local out = {}
      for _, line in ipairs(H.splitlines(H.read(log))) do
        if line ~= "" then
          local v = json.decode(line)
          if v.name == name then out[#out + 1] = v end
        end
      end
      return out
    end

    fn({ root = root, home = home, data = data, log = log, desktop = desktop, run = run_cmd, calls = calls })
  end)
end

suite.test("xdg precedence and static arguments", function()
  with_fixture(function(f)
    f.desktop("chromium.desktop", "wrong", f.root .. "/system-data")
    local r = f.run("tam-browser-command", { "chromium.desktop" })
    T.eq(r.code, 0, r.stderr)
    T.eq(json.decode(r.stdout), { "chromium", "--profile-directory=Default Profile" })
    T.ok(not H.exists(f.log))
  end)
end)

suite.test("quoted executable and literal shell characters", function()
  with_fixture(function(f)
    f.desktop("custom.desktop", '"/opt/Browser With Spaces" "literal $(touch NEVER)" %U')
    local r = f.run("tam-browser-command", { "custom.desktop" })
    T.eq(json.decode(r.stdout), { "/opt/Browser With Spaces", "literal $(touch NEVER)" })
    T.ok(not H.exists(f.home .. "/NEVER"))
  end)
end)

suite.test("field codes expand as argv without recursive expansion", function()
  with_fixture(function(f)
    local path = f.desktop("custom.desktop", 'chromium %i %c %k "100%%" %U', nil, "Icon=browser-icon\n")
    local r = f.run("tam-browser-command", { "custom.desktop" })
    T.eq(json.decode(r.stdout), { "chromium", "--icon", "browser-icon", "Browser Name", path, "100%" })
  end)
end)

suite.test("invalid hidden missing and path entries fail before launch", function()
  with_fixture(function(f)
    f.desktop("bad.desktop", "chromium %Z")
    f.desktop("hidden.desktop", "chromium", nil, "Hidden=true\n")
    f.desktop("quote.desktop", '"chromium')
    for _, name in ipairs({ "bad.desktop", "hidden.desktop", "quote.desktop", "absent.desktop", "../chromium.desktop" }) do
      local r = f.run("tam-browser-command", { name })
      T.ok(r.code ~= 0, name)
      T.eq(r.stdout, "")
    end
    T.ok(not H.exists(f.log))
  end)
end)

suite.test("xdg data dirs provider and empty home", function()
  with_fixture(function(f)
    f.desktop("firefox.desktop", "firefox %u", f.root .. "/system-data")
    local r = f.run("tam-browser-command", { "firefox.desktop" })
    T.eq(json.decode(r.stdout), { "firefox" })
    T.eq(H.listdir(f.home), {})
  end)
end)

suite.test("profile provider fallback", function()
  with_fixture(function(f)
    f.desktop("profile.desktop", "chromium", f.home .. "/.nix-profile/share")
    local r = f.run("tam-browser-command", { "profile.desktop" })
    T.eq(json.decode(r.stdout), { "chromium" })
  end)
end)

suite.test("default get and set clear browser environment", function()
  with_fixture(function(f)
    T.eq(f.run("tam-default-browser").stdout, "chromium\n")
    local r = f.run("tam-default-browser", { "firefox" })
    T.eq(r.code, 0, r.stderr)
    local cs = f.calls("xdg-settings")
    T.eq(cs[#cs].args, { "set", "default-web-browser", "firefox.desktop" })
    for _, v in ipairs(cs) do T.eq(v.browser, json.null) end
  end)
end)

suite.test("rejected selection and failed handler do not notify", function()
  with_fixture(function(f)
    T.ok(f.run("tam-default-browser", { "unknown" }).code ~= 0)
    T.ok(f.run("tam-default-browser", { "firefox" }, { TEST_XDG_FAIL = "1" }).code ~= 0)
    T.eq(f.calls("busctl"), {})
  end)
end)

suite.test("browser private preserves urls and literal arguments", function()
  with_fixture(function(f)
    local literal = "https://example.org/?q=--private $(touch NEVER)"
    local r = f.run("tam-launch-browser", { "--private", literal, "second URL" })
    T.eq(r.code, 0, r.stderr)
    local cs = f.calls("chromium")
    T.eq(cs[#cs].args, { "--profile-directory=Default Profile", "--incognito", literal, "second URL" })
    T.ok(not H.exists(f.home .. "/NEVER"))
  end)
end)

for _, init in ipairs({ "openrc", "runit" }) do
suite.test(init .. " session launches without systemd-run", function()
  with_fixture(function(f)
    local url = "https://example.org/?q=$(touch NEVER) a"
    local r = f.run("tam-launch-browser", { url }, { TAM_SESSION_INIT = init }, 1)
    T.eq(r.code, 0, r.stderr)
    local cs = f.calls("chromium")
    T.eq(#cs, 1, "the browser starts once")
    T.eq(cs[1].args, { "--profile-directory=Default Profile", url })
    T.eq(f.calls("systemd-run"), {})
    T.ok(not H.exists(f.home .. "/NEVER"))
    H.write(f.data .. "/applications/chromium.desktop", "[Desktop Entry]\nType=Application\nName=Gone\nExec=absent-browser\n")
    T.ok(f.run("tam-launch-browser", {}, { TAM_SESSION_INIT = init }).code ~= 0)
  end)
end)
end

suite.test("firefox private and https handler fallback", function()
  with_fixture(function(f)
    f.desktop("firefox.desktop", "firefox %U")
    local r = f.run("tam-launch-browser", { "--private" }, { TEST_DEFAULT = "firefox.desktop", TEST_FIREFOX = "1" })
    T.eq(r.code, 0, r.stderr)
    local cs = f.calls("firefox")
    T.eq(cs[#cs].args, { "--private-window" })
    r = f.run("tam-launch-browser", {}, { TEST_DEFAULT = "" })
    T.eq(r.code, 0, r.stderr)
    T.eq(#f.calls("xdg-mime"), 1)
  end)
end)

suite.test("browser failure does not focus", function()
  with_fixture(function(f)
    local r = f.run("tam-launch-browser", { "https://example.org" }, { TEST_RUN_FAIL = "1", HYPRLAND_INSTANCE_SIGNATURE = "fixture" })
    T.ok(r.code ~= 0)
    T.eq(f.calls("hyprctl"), {})
  end)
end)

suite.test("webapp chromium fallback and argument boundaries", function()
  with_fixture(function(f)
    local literal = "https://example.org/?x=$(touch NEVER)&q=a b"
    local r = f.run("tam-launch-webapp", { literal, "--name=App With Spaces" }, { TEST_DEFAULT = "firefox.desktop" })
    T.eq(r.code, 0, r.stderr)
    local cs = f.calls("chromium")
    T.eq(cs[#cs].args, { "--profile-directory=Default Profile", "--app=" .. literal, "--name=App With Spaces" })
    T.ok(not H.exists(f.home .. "/NEVER"))
    T.ok(f.run("tam-launch-webapp").code ~= 0)
  end)
end)

suite.test("focus owned agent title and legacy dispatch fallback", function()
  with_fixture(function(f)
    local r = f.run("tam-pane-focus-app", { "codex" })
    T.eq(r.code, 0, r.stderr)
    local cs = f.calls("tam-pane")
    T.eq(cs[#cs].args, { "msg", "dispatch", "focus_app", "codex" })
  end)
end)

suite.test("old agent class does not act as runtime alias", function()
  with_fixture(function(f)
    T.ok(f.run("tam-pane-focus-app", { "codex" }, { TEST_FOCUS_FAIL = "1" }).code ~= 0)
    T.ok(f.run("tam-pane-focus-app").code ~= 0)
  end)
end)

suite.test("focus webapp keeps literal url and focus skips launch", function()
  with_fixture(function(f)
    local literal = "https://example.org/?q=$(touch NEVER)&x=a b"
    local r = f.run("tam-launch-or-focus-webapp", { "Example", literal })
    T.eq(r.code, 0, r.stderr)
    local cs = f.calls("chromium")
    T.eq(cs[#cs].args[#cs[#cs].args], "--app=" .. literal)
    T.ok(not H.exists(f.home .. "/NEVER"))
    local count = #cs
    local windows = json.encode({ { app_id = "Example", title = "Example" } })
    r = f.run("tam-launch-or-focus-webapp", { "Example", literal }, { TEST_WINDOWS = windows })
    T.eq(r.code, 0, r.stderr)
    T.eq(#f.calls("chromium"), count)
    local pcs = f.calls("tam-pane")
    T.eq(pcs[#pcs].args, { "msg", "dispatch", "focus_app", "Example" })
  end)
end)

suite.test("focus tui preserves argv and rejects empty request", function()
  with_fixture(function(f)
    local literal = "literal $(touch NEVER) with spaces"
    local r = f.run("tam-launch-or-focus-tui", { "micro", literal })
    T.eq(r.code, 0, r.stderr)
    local cs = f.calls("tam-launch-terminal")
    T.eq(cs[#cs].args, { "--app-id=org.tamlinux.micro", "-e", "micro", literal })
    T.ok(not H.exists(f.home .. "/NEVER"))
    T.ok(f.run("tam-launch-or-focus-tui").code ~= 0)
  end)
end)

suite.test("cleanup stage", function()
  if STAGE_DIR then P.remove_tree(STAGE_DIR); STAGE_DIR = nil end
end)

return suite
