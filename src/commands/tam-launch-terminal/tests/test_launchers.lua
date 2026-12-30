-- Installed terminal/editor chains; record host effects with isolated state.
local HOME = os.getenv("HOME") or ""
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local ffi = require("ffi")
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local json = require("tam.json")
local posix = require("tam.posix")
local suite = T.suite("tam-launch-terminal")

ffi.cdef[[
struct sockaddr_un {
    unsigned short sun_family;
    char sun_path[108];
};
int socket(int domain, int type, int protocol);
int bind(int sockfd, const struct sockaddr_un *addr, unsigned int addrlen);
]]

local COMMANDS = posix.realpath("..")
local NAMES = {
  "tam-launch-terminal", "tam-cmd-terminal-cwd", "tam-launch-editor",
  "tam-launch-config-editor", "tam-launch-floating-terminal-with-presentation",
  "tam-show-logo", "tam-show-done", "tam-default-editor", "tam-default-terminal",
  "tam-cmd-present", "tam-launch-tui", "tam-notification-send", "tam-settings-preserve",
}

local LUA_ROOT = posix.realpath("../../../../libtam/lua")
  or (HOME ~= "" and posix.realpath(HOME .. "/.local/share/tamlinux/lua"))
  or posix.realpath("/usr/share/tamlinux/lua")
local STUB_SOURCE = [=[#!/usr/bin/env lua5.5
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
  cwd = posix.getcwd(),
  gum = os.getenv("GUM_INPUT_PROMPT_FOREGROUND") or json.null,
}) .. "\n")
log:close()

local function exec_list(fn, prog, list)
  local cargv = ffi.new("char *[?]", #list + 1)
  for i = 1, #list do cargv[i - 1] = ffi.cast("char *", list[i]) end
  cargv[#list] = nil
  fn(prog, cargv)
  os.exit(127)
end

local function slice(t, from)
  local out = {}
  for i = from, #t do out[#out + 1] = t[i] end
  return out
end

local function index_of(t, val)
  for i = 1, #t do if t[i] == val then return i end end
  return nil
end

if name == "setsid" or name == "tam-app" then
  if name == "tam-app" then
    assert(args[1] == "--", "tam-app requires --")
    args = slice(args, 2)
  end
  if name == "tam-app" and os.getenv("TEST_RECORD_ONLY") and os.getenv("TEST_RECORD_ONLY") ~= "" then
    os.exit(0)
  end
  if name == "tam-app" and os.getenv("TEST_EXEC_PRESENTATION") and os.getenv("TEST_EXEC_PRESENTATION") ~= "" then
    local idx = index_of(args, "-e")
    if idx then
      local sub = slice(args, idx + 1)
      exec_list(ffi.C.execvp, sub[1], sub)
    end
  end
  if name == "tam-app" and args[1] == "/usr/bin/env" then
    os.exit(0)
  end
  exec_list(ffi.C.execvp, args[1], args)
elseif name == "pgrep" then
  print(os.getenv("TEST_SHELL_PID") or "")
elseif name == "readlink" then
  local fixtures = {
    ["/proc/43/cwd"] = os.getenv("TEST_CWD"),
    ["/proc/43/exe"] = os.getenv("TEST_SHELL_EXE") or "",
    ["/usr/bin/tamlinux/tam-clam"] = "/usr/lib/tamlinux/versions/test/bin/tam-clam",
  }
  local pid = os.getenv("TEST_SHELL_PID")
  local last = args[#args]
  if pid and pid ~= "" and last and fixtures[last] ~= nil then
    print(fixtures[last])
  else
    local full = { "readlink" }
    for i = 1, #args do full[#full + 1] = args[i] end
    exec_list(ffi.C.execv, "/usr/bin/readlink", full)
  end
elseif name == "xdg-terminal-exec" then
  if #args == 1 and args[1] == "--print-id" then
    print(os.getenv("TEST_TERMINAL") or "foot.desktop:session")
  elseif os.getenv("TEST_EXEC_PRESENTATION") and os.getenv("TEST_EXEC_PRESENTATION") ~= "" then
    local idx = index_of(args, "-e")
    if idx then
      local sub = slice(args, idx + 1)
      exec_list(ffi.C.execvp, sub[1], sub)
    end
  end
elseif name == "hyprctl" then
  print(os.getenv("TEST_WINDOW") or "pid: 42")
elseif name == "tam-pane" then
  local win = os.getenv("TEST_WINDOW")
  if win == nil then win = "pid: 42" end
  if win:sub(1, 5) == "pid: " then
    print("window\tpid=" .. win:sub(6))
  elseif win ~= "" then
    print(win)
  end
elseif name == "kitten" then
  print(json.encode({ { tabs = { { windows = { { cwd = os.getenv("TEST_CWD") } } } } } }))
elseif name == "busctl" then
  os.exit(tonumber(os.getenv("TEST_BUS_STATUS") or "0"))
else
  os.exit(tonumber(os.getenv("TEST_COMMAND_STATUS") or "0"))
end
]=]

local STAGE_DIR = nil
local STAGE_PREFIX = nil

local function ensure_stage()
  if STAGE_PREFIX then return STAGE_PREFIX end
  STAGE_DIR = P.tmpdir("tam-launch-install")
  STAGE_PREFIX = STAGE_DIR .. "/usr"
  for _, name in ipairs(NAMES) do
    local r = P.run({ "make", "install", "PREFIX=" .. STAGE_PREFIX }, { cwd = COMMANDS .. "/" .. name, timeout = 30 })
    T.eq(r.code, 0, name .. " install failed:\n" .. r.stderr)
  end
  -- Grow stages libtam's shared Lua modules for these commands.
  local lua_dir = STAGE_PREFIX .. "/share/tamlinux/lua"
  H.mkdirp(lua_dir)
  local copied = P.run({ "cp", "-r", COMMANDS .. "/../../../libtam/lua/tam", lua_dir })
  T.eq(copied.code, 0, copied.stderr)
  return STAGE_PREFIX
end

local function with_fixture(fn)
  local prefix = ensure_stage()
  T.with_tempdir(function(root)
    local bindir = root .. "/bin"
    local home = root .. "/home"
    local config = root .. "/config"
    local state = root .. "/state"
    local runtime = root .. "/runtime"
    local work = root .. "/work with spaces"
    H.mkdirp(bindir)
    H.mkdirp(home)
    H.mkdirp(runtime)
    H.mkdirp(work)
    local log = root .. "/calls.jsonl"
    local shells = root .. "/shells"
    H.write(shells, "/bin/sh\n/usr/bin/bash\n/usr/bin/tamlinux/tam-clam\n")
    local base_env = {
      HOME = home,
      XDG_CONFIG_HOME = config,
      LUA_CPATH_5_5 = os.getenv("LUA_CPATH_5_5"),
      XDG_STATE_HOME = state,
      XDG_RUNTIME_DIR = runtime,
      PATH = prefix .. "/bin:" .. bindir,
      TEST_LOG = log,
      TEST_CWD = work,
      TAM_SHELLS_FILE = shells,
      LANG = "C",
      TERM = "dumb",
    }
    for _, name in ipairs({
      "bash", "awk", "grep", "tail", "mkdir", "dirname",
      "cat", "basename", "jq", "lua5.5", "mktemp", "mv", "rm",
    }) do
      local prog = assert(posix.which(name), "Tests require " .. name)
      H.symlink(prog, bindir .. "/" .. name)
    end
    for _, name in ipairs({
      "setsid", "tam-app", "xdg-terminal-exec", "hyprctl", "tam-pane", "kitten",
      "pgrep", "readlink", "busctl", "clear", "micro", "nano", "nvim", "vim", "code", "capture-args",
    }) do
      local path = bindir .. "/" .. name
      H.write(path, STUB_SOURCE)
      H.chmod("755", path)
    end

    local open_socks = {}
    local function kitty_socket(name)
      local sname = name or "tamlinux-kitty-42"
      local fd = ffi.C.socket(1, 1, 0) -- AF_UNIX, SOCK_STREAM
      assert(fd >= 0, "socket failed")
      local addr = ffi.new("struct sockaddr_un")
      addr.sun_family = 1
      local spath = runtime .. "/" .. sname
      assert(#spath < 108, "socket path too long")
      ffi.copy(addr.sun_path, spath)
      assert(ffi.C.bind(fd, addr, ffi.sizeof(addr)) == 0, "bind failed: " .. spath)
      open_socks[#open_socks + 1] = fd
    end

    local function run_command(name, args, extra_env)
      local env = {}
      for k, v in pairs(base_env) do env[k] = v end
      for k, v in pairs(extra_env or {}) do env[k] = v end
      local argv = { "/usr/bin/setsid", "-w", prefix .. "/bin/" .. name }
      for _, a in ipairs(args or {}) do argv[#argv + 1] = a end
      return P.run(argv, { cwd = home, env = env, clear_env = true, timeout = 10 })
    end

    local function calls(name)
      if not H.isfile(log) then return {} end
      local out = {}
      for _, line in ipairs(H.splitlines(H.read(log))) do
        if line ~= "" then
          local c = json.decode(line)
          if c.name == name then out[#out + 1] = c end
        end
      end
      return out
    end

    local function choose_editor(val)
      local path = state .. "/tamlinux/defaults/editor"
      H.mkdirp(posix.dirname(path))
      H.write(path, val .. "\n")
      return path
    end

    local function install_local_bin(name, executable)
      local local_bin = home .. "/.local/bin"
      H.mkdirp(local_bin)
      local path = local_bin .. "/" .. name
      H.write(path, "#!/bin/sh\n")
      H.chmod(executable == false and "644" or "755", path)
      return path
    end

    local ok, err = pcall(fn, {
      root = root, bin = bindir, home = home, config = config, state = state,
      runtime = runtime, work = work, log = log, shells = shells,
      run = run_command, calls = calls, choose_editor = choose_editor,
      kitty_socket = kitty_socket, install_local_bin = install_local_bin,
    })
    for _, fd in ipairs(open_socks) do ffi.C.close(fd) end
    if not ok then error(err, 0) end
  end)
end

suite.test("fresh defaults read without creating state", function()
  with_fixture(function(f)
    T.eq(f.run("tam-default-editor").stdout, "tam-edit\n")
    T.eq(f.run("tam-default-terminal").stdout, "tam-last\n")
    T.ok(not H.exists(f.state))
    T.ok(not H.exists(f.config))
  end)
end)

suite.test("editor choice preserves previous selection before replacement", function()
  with_fixture(function(f)
    local prior = f.choose_editor("vim")
    T.eq(f.run("tam-default-editor", { "helix" }).code, 0)
    local rec_dir = f.state .. "/tamlinux/settings-recovery"
    local snaps = {}
    for _, name in ipairs(H.listdir(rec_dir)) do
      if name:match("^default%-editor%.") then snaps[#snaps + 1] = rec_dir .. "/" .. name end
    end
    T.eq(#snaps, 1)
    T.eq(H.read(snaps[1] .. "/0"), "vim\n")
    T.eq(H.read(prior), "helix\n")
  end)
end)

suite.test("terminal recovery failure prevents preference write", function()
  with_fixture(function(f)
    local target = f.config .. "/xdg-terminals.list"
    H.mkdirp(f.config)
    H.write(target, "personal terminal preference\n")
    H.mkdirp(f.state)
    H.write(f.state .. "/tamlinux", "conflicting state parent")
    local r = f.run("tam-default-terminal", { "kitty" })
    T.ok(r.code ~= 0)
    T.eq(H.read(target), "personal terminal preference\n")
  end)
end)

suite.test("editor selector and launcher share owned state", function()
  with_fixture(function(f)
    local r = f.run("tam-default-editor", { "code" })
    T.eq(r.code, 0, r.stderr)
    T.eq(f.run("tam-default-editor").stdout, "code\n")
    T.eq(f.run("tam-launch-editor", { "file with spaces" }).code, 0)
    T.eq(f.calls("code")[1].args, { "file with spaces" })
    T.ok(not H.exists(f.home .. "/.local"))
  end)
end)

suite.test("canonical helix selection resolves native hx executable", function()
  with_fixture(function(f)
    f.choose_editor("helix")
    H.write(f.bin .. "/hx", STUB_SOURCE)
    H.chmod("755", f.bin .. "/hx")
    local r = f.run("tam-launch-editor", { "--inline", "file with spaces" })
    T.eq(r.code, 0, r.stderr)
    T.eq(f.calls("hx")[1].args, { "file with spaces" })
  end)
end)

suite.test("unsupported editor preserves selection", function()
  with_fixture(function(f)
    local path = f.choose_editor("vim")
    T.ok(f.run("tam-default-editor", { "invalid" }).code ~= 0)
    T.eq(H.read(path), "vim\n")
    T.eq(#f.calls("busctl"), 0)
  end)
end)

suite.test("all editor choices round trip", function()
  with_fixture(function(f)
    for _, pair in ipairs({
      { "code", "code" }, { "cursor", "cursor" }, { "zed", "zeditor" },
      { "zeditor", "zeditor" }, { "sublime_text", "sublime_text" },
      { "helix", "helix" }, { "hx", "helix" }, { "vim", "vim" },
      { "emacs", "emacs" }, { "micro", "micro" }, { "nano", "nano" },
    }) do
      T.eq(f.run("tam-default-editor", { pair[1] }).code, 0, pair[1])
      T.eq(f.run("tam-default-editor").stdout, pair[2] .. "\n", pair[1])
    end
  end)
end)

suite.test("terminal selector creates xdg config and retains choices", function()
  with_fixture(function(f)
    for _, pair in ipairs({
      { "tam-last", "tamlinux-tam-last.desktop" },
      { "alacritty", "Alacritty.desktop" },
      { "foot", "foot.desktop" },
      { "ghostty", "com.mitchellh.ghostty.desktop" },
      { "kitty", "kitty.desktop" },
    }) do
      local r = f.run("tam-default-terminal", { pair[1] })
      T.eq(r.code, 0, r.stderr)
      local list_text = H.read(f.config .. "/xdg-terminals.list")
      local suffix = pair[2] .. "\n"
      T.eq(list_text:sub(-#suffix), suffix, pair[1])
      T.eq(f.run("tam-default-terminal").stdout, pair[1] .. "\n", pair[1])
    end
    local before = H.read(f.config .. "/xdg-terminals.list")
    T.ok(f.run("tam-default-terminal", { "invalid" }).code ~= 0)
    T.eq(H.read(f.config .. "/xdg-terminals.list"), before)
    T.ok(not H.exists(f.home .. "/.config"))
  end)
end)

suite.test("terminal launcher reads owned kitty directory and preserves argv", function()
  with_fixture(function(f)
    f.kitty_socket()
    local values = { "program", 'space and "quotes"', "--flag", "$(touch NEVER)" }
    local r = f.run("tam-launch-terminal", values)
    T.eq(r.code, 0, r.stderr)
    T.eq(f.calls("tam-app")[1].args, {
      "--", "/usr/bin/env", "-C", f.work,
      "SHELL=/usr/bin/tamlinux/tam-clam", "/usr/bin/tamlinux/tam-last",
      "-e", values[1], values[2], values[3], values[4],
    })
    T.eq(f.calls("kitten")[1].args, {
      "@", "--to", "unix:" .. f.runtime .. "/tamlinux-kitty-42",
      "ls", "--match", "state:focused",
    })
    T.ok(not H.exists(f.home .. "/NEVER"))
  end)
end)

suite.test("shortcut launches packaged tam-clam in focused directory", function()
  with_fixture(function(f)
    local terminal = "/usr/bin/tamlinux/tam-last"
    local shell = "/usr/bin/tamlinux/tam-clam"
    for _, case in ipairs({
      { "pid: 42", "/usr/lib/tamlinux/versions/test/bin/tam-clam", f.work },
      { "pid: 42", "/usr/bin/sleep", f.home },
      { "", "", f.home },
    }) do
      H.unlink(f.log)
      local r = f.run("tam-launch-terminal", { "--tam-last" }, {
        TEST_RECORD_ONLY = "1",
        TEST_WINDOW = case[1],
        TEST_SHELL_EXE = case[2],
        TEST_SHELL_PID = "43",
      })
      T.eq(r.code, 0, r.stderr)
      T.eq(f.calls("tam-app")[1].args, {
        "--", "/usr/bin/env", "-C", case[3],
        "SHELL=" .. shell, terminal, "-e", shell,
      })
      T.eq(#f.calls("xdg-terminal-exec"), 0)
    end
  end)
end)

suite.test("shortcut prefers local bin versions when executable", function()
  with_fixture(function(f)
    for _, case in ipairs({ { false, true }, { true, false }, { true, true } }) do
      local has_last, has_clam = case[1], case[2]
      H.rmtree(f.home .. "/.local/bin")
      H.unlink(f.log)
      local exp_term = has_last and f.install_local_bin("tam-last") or "/usr/bin/tamlinux/tam-last"
      local exp_shell = has_clam and f.install_local_bin("tam-clam") or "/usr/bin/tamlinux/tam-clam"
      local shell_exe = has_clam and exp_shell or "/usr/lib/tamlinux/versions/test/bin/tam-clam"
      local r = f.run("tam-launch-terminal", { "--tam-last" }, {
        TEST_RECORD_ONLY = "1",
        TEST_WINDOW = "pid: 42",
        TEST_SHELL_EXE = shell_exe,
        TEST_SHELL_PID = "43",
      })
      T.eq(r.code, 0, r.stderr)
      T.eq(f.calls("tam-app")[1].args, {
        "--", "/usr/bin/env", "-C", f.work,
        "SHELL=/usr/bin/tamlinux/tam-clam", exp_term, "-e", exp_shell,
      })
    end
  end)
end)

suite.test("shortcut keeps valid login shell when tam-clam not in etc shells", function()
  with_fixture(function(f)
    H.write(f.shells, "/bin/sh\n/usr/bin/bash\n")
    for _, case in ipairs({
      { "/usr/bin/bash", "/usr/bin/bash" },
      { "/home/fred/.local/bin/tam-clam", "/bin/bash" },
    }) do
      H.unlink(f.log)
      local r = f.run("tam-launch-terminal", { "--tam-last" }, {
        TEST_RECORD_ONLY = "1",
        SHELL = case[1],
        TEST_WINDOW = "pid: 42",
        TEST_SHELL_EXE = "/usr/lib/tamlinux/versions/test/bin/tam-clam",
        TEST_SHELL_PID = "43",
      })
      T.eq(r.code, 0, r.stderr)
      T.eq(f.calls("tam-app")[1].args, {
        "--", "/usr/bin/env", "-C", f.work,
        "SHELL=" .. case[2], "/usr/bin/tamlinux/tam-last", "-e", "/usr/bin/tamlinux/tam-clam",
      })
    end
  end)
end)

suite.test("shortcut falls back when local bin is not executable or broken", function()
  with_fixture(function(f)
    f.install_local_bin("tam-clam", false)
    local local_bin = f.home .. "/.local/bin"
    H.symlink(local_bin .. "/missing-target", local_bin .. "/tam-last")
    local r = f.run("tam-launch-terminal", { "--tam-last" }, {
      TEST_RECORD_ONLY = "1",
      TEST_WINDOW = "pid: 42",
      TEST_SHELL_EXE = "/usr/lib/tamlinux/versions/test/bin/tam-clam",
      TEST_SHELL_PID = "43",
    })
    T.eq(r.code, 0, r.stderr)
    T.eq(f.calls("tam-app")[1].args, {
      "--", "/usr/bin/env", "-C", f.work,
      "SHELL=/usr/bin/tamlinux/tam-clam", "/usr/bin/tamlinux/tam-last",
      "-e", "/usr/bin/tamlinux/tam-clam",
    })
  end)
end)

suite.test("directory falls back without shell or valid window pid", function()
  with_fixture(function(f)
    for _, win in ipairs({ "", "pid: 42", "pid: invalid" }) do
      local r = f.run("tam-cmd-terminal-cwd", {}, { TEST_WINDOW = win })
      T.eq(r.code, 0)
      T.eq(r.stdout, f.home .. "\n")
    end
    for _, c in ipairs(f.calls("pgrep")) do
      T.eq(c.args, { "-P", "42" })
    end
  end)
end)

suite.test("directory rejects nonexistent kitty cwd", function()
  with_fixture(function(f)
    f.kitty_socket()
    local r = f.run("tam-cmd-terminal-cwd", {}, { TEST_CWD = f.root .. "/missing" })
    T.eq(r.stdout, f.home .. "\n")
  end)
end)

suite.test("old kitty socket is not a runtime fallback", function()
  with_fixture(function(f)
    f.kitty_socket("omarchy-kitty-42")
    local r = f.run("tam-cmd-terminal-cwd")
    T.eq(r.stdout, f.home .. "\n")
    T.eq(#f.calls("kitten"), 0)
  end)
end)

suite.test("terminal editor routes to tui with discrete arguments", function()
  with_fixture(function(f)
    f.choose_editor("vim")
    local r = f.run("tam-launch-editor", { "a b", "--", "$(touch NEVER)" })
    T.eq(r.code, 0, r.stderr)
    T.eq(f.calls("tam-app")[1].args, {
      "--", "/usr/bin/env", "-C", f.home,
      "SHELL=/usr/bin/tamlinux/tam-clam", "/usr/bin/tamlinux/tam-last",
      "-e", "vim", "a b", "--", "$(touch NEVER)",
    })
    T.eq(#f.calls("vim"), 0)
  end)
end)

suite.test("tam-edit opens its own window on the desktop, and a terminal on a console", function()
  with_fixture(function(f)
    H.write(f.bin .. "/tam-edit", STUB_SOURCE)
    H.chmod("755", f.bin .. "/tam-edit")
    f.choose_editor("tam-edit")
    local r = f.run("tam-launch-editor", { "a b" }, { WAYLAND_DISPLAY = "wayland-1" })
    T.eq(r.code, 0, r.stderr)
    T.eq(f.calls("tam-edit")[1].args, { "--gui", "a b" })
    r = f.run("tam-launch-editor", { "a b" })
    T.eq(r.code, 0, r.stderr)
    T.eq(#f.calls("tam-edit"), 1)
    local words = f.calls("tam-app")[#f.calls("tam-app")].args
    T.eq({ words[#words - 2], words[#words - 1], words[#words] }, { "-e", "tam-edit", "a b" })
    r = f.run("tam-launch-editor", { "--inline", "a b" }, { WAYLAND_DISPLAY = "wayland-1" })
    T.eq(r.code, 0, r.stderr)
    T.eq(f.calls("tam-edit")[2].args, { "a b" })
  end)
end)

suite.test("inline editor runs in current terminal", function()
  with_fixture(function(f)
    f.choose_editor("vim")
    local r = f.run("tam-launch-editor", { "--inline", "a b" })
    T.eq(r.code, 0, r.stderr)
    T.eq(f.calls("vim")[1].args, { "a b" })
    T.eq(#f.calls("xdg-terminal-exec"), 0)
  end)
end)

suite.test("missing selected editor uses baseline micro fallback", function()
  with_fixture(function(f)
    f.choose_editor("uninstalled")
    local r = f.run("tam-launch-editor", { "--inline", "file" })
    T.eq(r.code, 0, r.stderr)
    T.eq(f.calls("micro")[1].args, { "file" })
  end)
end)

suite.test("config editor notifies and opens same path", function()
  with_fixture(function(f)
    f.choose_editor("code")
    local path = f.config .. '/file with "quotes".lua'
    local r = f.run("tam-launch-config-editor", { path })
    T.eq(r.code, 0, r.stderr)
    T.eq(f.calls("code")[1].args, { path })
    local bus = table.concat(f.calls("busctl")[1].args, "\n")
    T.contains(bus, "tamlinux-action")
    T.contains(bus, "Editing config file")
    T.contains(bus, path)
  end)
end)

suite.test("config editor missing path does not launch", function()
  with_fixture(function(f)
    T.ok(f.run("tam-launch-config-editor").code ~= 0)
    T.eq(#f.calls("code"), 0)
    T.eq(#f.calls("busctl"), 0)
  end)
end)

suite.test("config editing still launches when notifications unavailable", function()
  with_fixture(function(f)
    f.choose_editor("code")
    local r = f.run("tam-launch-config-editor", { "file" }, { TEST_BUS_STATUS = "6" })
    T.eq(r.code, 0, r.stderr)
    T.eq(f.calls("code")[1].args, { "file" })
  end)
end)

suite.test("presentation argv is preserved", function()
  with_fixture(function(f)
    local values = { "capture-args", 'space and "quotes"', "--option", "$(touch NEVER)" }
    local r = f.run("tam-launch-floating-terminal-with-presentation", values, { TEST_EXEC_PRESENTATION = "1" })
    T.eq(r.code, 0, r.stderr)
    T.eq(f.calls("capture-args")[1].args, { values[2], values[3], values[4] })
    T.ok(not H.exists(f.home .. "/NEVER"))
    T.contains(r.stdout, "tam")
  end)
end)

suite.test("presentation keeps single expression menu contract", function()
  with_fixture(function(f)
    local r = f.run("tam-launch-floating-terminal-with-presentation",
      { 'capture-args "a b"; capture-args second' }, { TEST_EXEC_PRESENTATION = "1" })
    T.eq(r.code, 0, r.stderr)
    local got = {}
    for _, c in ipairs(f.calls("capture-args")) do got[#got + 1] = c.args end
    T.eq(got, { { "a b" }, { "second" } })
  end)
end)

suite.test("presentation retains failure status", function()
  with_fixture(function(f)
    local r = f.run("tam-launch-floating-terminal-with-presentation",
      { "capture-args", "argument" }, { TEST_EXEC_PRESENTATION = "1", TEST_COMMAND_STATUS = "7" })
    T.eq(r.code, 7, r.stderr)
  end)
end)

suite.test("presentation requires command and done is noninteractive without tty", function()
  with_fixture(function(f)
    T.ok(f.run("tam-launch-floating-terminal-with-presentation").code ~= 0)
    T.eq(#f.calls("xdg-terminal-exec"), 0)
    local r = f.run("tam-show-done")
    T.eq(r.code, 0, r.stderr)
  end)
end)

suite.test("cleanup stage", function()
  if STAGE_DIR then P.remove_tree(STAGE_DIR); STAGE_DIR = nil; STAGE_PREFIX = nil end
end)

return suite
