-- No real console ioctls or monitor writes: sysfs, devices and tools are fixtures.
local HOME = os.getenv("HOME") or ""
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local ffi = require("ffi")
local bit = require("bit")
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local json = require("tam.json")
local posix = require("tam.posix")
local suite = T.suite("tam-monitor")

ffi.cdef[[
struct tam_mon_winsize { unsigned short ws_row, ws_col, ws_xpixel, ws_ypixel; };
struct tam_mon_termios {
    unsigned int c_iflag, c_oflag, c_cflag, c_lflag;
    unsigned char c_line;
    unsigned char c_cc[32];
    unsigned int c_ispeed, c_ospeed;
};
int tam_mon_openpty(int *master, int *slave, char *name, const void *term, const void *ws) __asm__("openpty");
int tcgetattr(int fd, struct tam_mon_termios *termios_p);
int ioctl(int fd, unsigned long request, ...);
]]

local TIOCSWINSZ = 0x5414
local TIOCSCTTY = 0x540e
local SIGWINCH, SIGSTOP, SIGCONT, SIGKILL = 28, 19, 18, 9
local FIXTURE_BIN = posix.realpath("./build/tam-monitor-fixture")
local PRODUCT_BIN = posix.realpath("./build/tam-monitor")

local function termios_bytes(fd)
  local t = ffi.new("struct tam_mon_termios[1]")
  assert(ffi.C.tcgetattr(fd, t) == 0, posix.strerror())
  return ffi.string(ffi.cast("const char *", t), ffi.sizeof(t))
end

local function set_winsize(fd, rows, cols)
  local ws = ffi.new("struct tam_mon_winsize", { rows, cols, 0, 0 })
  assert(ffi.C.ioctl(fd, TIOCSWINSZ, ws) == 0, posix.strerror())
end

local function open_pty()
  local m, s = ffi.new("int[1]"), ffi.new("int[1]")
  assert(ffi.C.tam_mon_openpty(m, s, nil, nil, nil) == 0, "openpty failed")
  return m[0], s[0]
end

local function poll_readable(fd, timeout_ms)
  local pfd = ffi.new("struct pollfd[1]")
  pfd[0].fd = fd
  pfd[0].events = posix.POLLIN
  return ffi.C.poll(pfd, 1, timeout_ms) > 0
end

local function fd_read(fd, n)
  local buf = ffi.new("char[?]", n)
  local got = tonumber(ffi.C.read(fd, buf, n))
  if got <= 0 then return "" end
  return ffi.string(buf, got)
end

-- Spawn child with stdin/stdout/stderr attached to slave (or pipes) and optional setsid+TIOCSCTTY.
local function spawn_pty(argv, opts)
  opts = opts or {}
  local cmd = { "/usr/bin/env", "-i", "--" }
  for k, v in pairs(opts.env or H.ambient_env()) do cmd[#cmd + 1] = k .. "=" .. tostring(v) end
  for _, a in ipairs(argv) do cmd[#cmd + 1] = a end
  local cargv = ffi.new("char *[?]", #cmd + 1)
  for i, s in ipairs(cmd) do cargv[i - 1] = ffi.cast("char *", s) end
  cargv[#cmd] = nil

  local out_file, err_file
  if opts.capture then
    out_file = opts.tmp .. "/out-" .. tostring(math.random(1000000))
    err_file = opts.tmp .. "/err-" .. tostring(math.random(1000000))
    H.write(out_file, "")
    H.write(err_file, "")
  end

  local pid = ffi.C.fork()
  if pid == 0 then
    if opts.setsid then ffi.C.setsid() end
    ffi.C.dup2(opts.slave, 0)
    if opts.capture then
      local ofd = ffi.C.open(out_file, bit.bor(posix.O_WRONLY, posix.O_TRUNC))
      local efd = ffi.C.open(err_file, bit.bor(posix.O_WRONLY, posix.O_TRUNC))
      ffi.C.dup2(ofd, 1)
      ffi.C.dup2(efd, 2)
      ffi.C.close(ofd)
      ffi.C.close(efd)
    else
      ffi.C.dup2(opts.slave, 1)
      ffi.C.dup2(opts.slave, 2)
    end
    if opts.ctty then ffi.C.ioctl(0, TIOCSCTTY, ffi.cast("int", 0)) end
    if opts.master then ffi.C.close(opts.master) end
    if opts.slave > 2 then ffi.C.close(opts.slave) end
    ffi.C.execvp(cmd[1], cargv)
    ffi.C._exit(127)
  end
  assert(pid > 0, "fork failed")

  local h = { pid = pid, code = nil }
  function h:poll()
    if self.code ~= nil then return self.code end
    local st = ffi.new("int[1]")
    local rc = ffi.C.waitpid(self.pid, st, posix.WNOHANG)
    if rc <= 0 then return nil end
    local sig = bit.band(st[0], 127)
    self.code = sig == 0 and bit.rshift(st[0], 8) or -sig
    return self.code
  end
  function h:wait(timeout)
    local deadline = P.now() + (timeout or 4)
    while self:poll() == nil do
      if P.now() >= deadline then
        ffi.C.kill(self.pid, SIGKILL)
        local st = ffi.new("int[1]")
        ffi.C.waitpid(self.pid, st, 0)
        error("process timed out", 2)
      end
      P.sleep(0.01)
    end
    local out = out_file and H.read(out_file) or ""
    local err = err_file and H.read(err_file) or ""
    return self.code, out, err
  end
  return h
end

local function with_hw(fn)
  T.with_tempdir(function(root)
    local drm = root .. "/drm"
    local backlight = root .. "/backlight"
    local bindir = root .. "/bin"
    local tool_log = root .. "/tools.log"
    local ddc_state = root .. "/ddc_value"
    local ddc_mode = root .. "/ddc_mode"
    H.mkdirp(drm)
    H.mkdirp(backlight)
    H.mkdirp(bindir)
    H.write(ddc_state, "50\n")
    H.write(ddc_mode, "ok\n")

    local ddc = bindir .. "/tam-brightness-display-ddc"
    H.write(ddc, "#!/bin/sh\n"
      .. ('mode=$(cat "%s")\n'):format(ddc_mode)
      .. 'if [ "$mode" = "denied" ]; then\n  echo "permission denied" >&2\n  exit 1\nfi\n'
      .. 'if [ $# -eq 2 ] && [ "$mode" != "stale" ]; then\n  val="${2%\\%}"\n'
      .. ('  printf "%%s\\n" "$val" > "%s"\nfi\n'):format(ddc_state)
      .. ('cat "%s"\n'):format(ddc_state))
    H.chmod("755", ddc)

    local hw = bindir .. "/tam-hw-display"
    H.write(hw, "#!/bin/sh\necho intel_backlight\n")
    H.chmod("755", hw)

    local bctl = bindir .. "/brightnessctl"
    H.write(bctl, "#!/bin/sh\nval=\"${4%\\%}\"\n"
      .. ('printf "%%s\\n" "$val" > "%s/intel_backlight/brightness"\n'):format(backlight))
    H.chmod("755", bctl)

    local function run_mon(args, extra_env)
      local env = {
        PATH = bindir .. ":/usr/bin:/bin",
        TAM_MONITOR_FIXTURE_DRM = drm,
        TAM_MONITOR_FIXTURE_BACKLIGHT = backlight,
        TAM_MONITOR_FIXTURE_TOOL_LOG = tool_log,
      }
      for k, v in pairs(extra_env or {}) do env[k] = v end
      local argv = { FIXTURE_BIN }
      for _, a in ipairs(args) do argv[#argv + 1] = a end
      return P.run(argv, { env = env, clear_env = true, timeout = 5 })
    end

    local function calls()
      if not H.isfile(tool_log) then return {} end
      local out = {}
      for _, line in ipairs(H.splitlines(H.read(tool_log))) do
        if line ~= "" then
          local row = {}
          for tok in line:gmatch("[^\t]+") do row[#row + 1] = tok end
          out[#out + 1] = row
        end
      end
      return out
    end

    local function clear_calls() H.unlink(tool_log) end

    local function discover(probe)
      local args = { "list", "--json" }
      if probe == false then args[#args + 1] = "--no-probe" end
      local p = run_mon(args)
      T.eq(p.code, 0, p.stderr)
      return json.decode(p.stdout)
    end

    local function connector(name, status)
      local path = drm .. "/" .. (name or "card1-DP-1")
      H.mkdirp(path)
      H.write(path .. "/status", status or "connected")
      H.write(path .. "/enabled", "enabled")
      return path
    end

    fn({
      root = root, drm = drm, backlight = backlight, bindir = bindir,
      ddc_mode = ddc_mode, run = run_mon, calls = calls, clear_calls = clear_calls,
      discover = discover, connector = connector,
    })
  end)
end

suite.test("without graphical environment and no probe", function()
  with_hw(function(f)
    f.connector()
    local items = f.discover(false)
    T.eq(#items, 1)
    T.eq(items[1].connection, "connected")
    T.eq(items[1].brightness, json.null)
    T.eq(f.calls(), {})
    local p = f.run({ "brightness", "DP-1" })
    T.eq(p.code, 0, p.stderr)
    T.eq(tonumber(p.stdout:match("^%s*(.-)%s*$")), 50)
    for _, c in ipairs(f.calls()) do
      for _, tok in ipairs(c) do T.ok(not tok:find("hypr", 1, true) and tok ~= "qs") end
    end
  end)
end)

suite.test("ddc write is verified and hotplug remapped", function()
  with_hw(function(f)
    local path = f.connector()
    local p = f.run({ "brightness", "DP-1", "75" })
    T.eq(p.code, 0, p.stderr)
    T.eq(tonumber(p.stdout:match("^%s*(.-)%s*$")), 75)
    local cs = f.calls()
    T.eq({ cs[#cs - 1], cs[#cs] }, {
      { "tam-brightness-display-ddc", "DP-1", "75%" },
      { "tam-brightness-display-ddc", "DP-1" },
    })
    H.write(path .. "/status", "disconnected")
    f.clear_calls()
    local p2 = f.run({ "brightness", "card1-DP-1", "50" })
    T.ok(p2.code ~= 0)
    T.eq(f.calls(), {})
  end)
end)

suite.test("brightness rejects invalid values before hardware", function()
  with_hw(function(f)
    f.connector()
    for _, val in ipairs({
      "0", "-1", "101", "4294967297", "-4294967295",
      "9223372036854775807", "9999999999999999999999999",
      "", "1x", " 1", "+1",
    }) do
      f.clear_calls()
      local r = f.run({ "brightness", "DP-1", val })
      T.ok(r.code ~= 0, val)
      T.eq(f.calls(), {})
    end
    for _, val in ipairs({ "1", "100" }) do
      T.eq(f.run({ "brightness", "DP-1", val }).code, 0)
    end
  end)
end)

suite.test("helper timeout survives early pipe close", function()
  with_hw(function(f)
    f.connector()
    local helper = f.bindir .. "/tam-brightness-display-ddc"
    H.write(helper, "#!/bin/sh\nexec 1>&- 2>&-\nsleep 1.2\n")
    H.chmod("755", helper)
    local t0 = P.now()
    local r = f.run({ "brightness", "DP-1" }, { TAM_MONITOR_FIXTURE_TOOL_TIMEOUT_MS = "100" })
    T.ok(r.code ~= 0)
    T.contains(r.stderr, "timed out")
    H.less(P.now() - t0, 0.9)
  end)
end)

suite.test("stale hardware write is failure", function()
  with_hw(function(f)
    f.connector()
    H.write(f.ddc_mode, "stale\n")
    local p = f.run({ "brightness", "DP-1", "75" })
    T.ok(p.code ~= 0)
    T.contains(p.stderr, "verification failed")
  end)
end)

suite.test("permission failure is unknown not off", function()
  with_hw(function(f)
    f.connector()
    H.write(f.ddc_mode, "denied\n")
    local items = f.discover(true)
    T.eq(items[1].brightness, json.null)
    T.contains(items[1].brightness_detail, "permission denied")
  end)
end)

suite.test("ambiguous card connector disables ddc", function()
  with_hw(function(f)
    f.connector()
    f.connector("card2-DP-1")
    for _, item in ipairs(f.discover(true)) do
      T.ok(item.brightness_backend == nil or item.brightness_backend == json.null or item.brightness_backend == "")
    end
    local p = f.run({ "brightness", "card1-DP-1", "50" })
    T.ok(p.code ~= 0)
    T.eq(f.calls(), {})
  end)
end)

suite.test("internal backlight and ambiguous internal mapping", function()
  with_hw(function(f)
    f.connector("card1-eDP-1")
    local dev = f.backlight .. "/intel_backlight"
    H.mkdirp(dev)
    H.write(dev .. "/brightness", "40")
    H.write(dev .. "/max_brightness", "100")
    local p = f.run({ "brightness", "eDP-1", "65" })
    T.eq(p.code, 0, p.stderr)
    T.eq(tonumber(p.stdout:match("^%s*(.-)%s*$")), 65)
    local found = false
    for _, c in ipairs(f.calls()) do
      if c[1] == "brightnessctl" and c[2] == "-d" and c[3] == "intel_backlight" and c[4] == "set" and c[5] == "65%" then
        found = true
      end
    end
    T.ok(found)
    f.connector("card2-eDP-2")
    f.clear_calls()
    for _, item in ipairs(f.discover(true)) do
      T.ok(item.brightness_backend == nil or item.brightness_backend == json.null or item.brightness_backend == "")
    end
    T.eq(f.calls(), {})
  end)
end)

suite.test("out of range brightness never writes", function()
  with_hw(function(f)
    f.connector()
    for _, val in ipairs({ "0", "-1", "101" }) do
      T.ok(f.run({ "brightness", "DP-1", val }).code ~= 0)
    end
    T.eq(f.calls(), {})
  end)
end)

suite.test("removed and malformed connector metadata", function()
  with_hw(function(f)
    f.connector("card1-DP-1", "unknown\27[31m\nvalue")
    f.connector("card1-evil;command")
    local items = f.discover(true)
    T.eq(#items, 1)
    T.eq(items[1].identity, "EDID unavailable")
    T.eq(f.calls(), {})
    local p = f.run({ "brightness", "bad\27[31m\nvalue" })
    T.ok(p.code ~= 0)
    T.not_contains(p.stderr, "\27")
  end)
end)

suite.test("valid edid and control characters", function()
  with_hw(function(f)
    local path = f.connector()
    local edid = ffi.new("uint8_t[128]")
    edid[0], edid[1], edid[2], edid[3], edid[4], edid[5], edid[6], edid[7] = 0, 255, 255, 255, 255, 255, 255, 0
    edid[8], edid[9] = 0x10, 0xAC
    edid[54], edid[55], edid[56], edid[57], edid[58] = 0, 0, 0, 0xfc, 0
    local name = "Fixture\27 LCD\n "
    for i = 1, #name do edid[58 + i] = name:byte(i) end
    local sum = 0
    for i = 0, 126 do sum = sum + edid[i] end
    edid[127] = (256 - (sum % 256)) % 256
    H.write(path .. "/edid", ffi.string(edid, 128))
    T.contains(f.discover(false)[1].identity, "Fixture? LCD")
    edid[127] = bit.bxor(edid[127], 1)
    H.write(path .. "/edid", ffi.string(edid, 128))
    T.eq(f.discover(false)[1].identity, "EDID unavailable")
  end)
end)

suite.test("no probe skips hardware queries", function()
  with_hw(function(f)
    f.connector()
    f.discover(false)
    T.eq(f.calls(), {})
  end)
end)

suite.test("rejects pseudoterminal and foreign owned vt", function()
  T.with_tempdir(function(tmp)
    local m, s = open_pty()
    local ok, err = pcall(function()
      local h1 = spawn_pty({ PRODUCT_BIN, "idle", "5" }, { master = m, slave = s, capture = true, tmp = tmp })
      local c1 = h1:wait(3)
      T.ok(c1 ~= 0)
      local env = H.ambient_env()
      env.TAM_MONITOR_FIXTURE_VT = "1"
      env.TAM_MONITOR_FIXTURE_VT_FOREIGN = "1"
      local h2 = spawn_pty({ FIXTURE_BIN, "idle", "5" }, { master = m, slave = s, capture = true, tmp = tmp, env = env })
      local c2, _, e2 = h2:wait(3)
      T.ok(c2 ~= 0)
      T.contains(e2, "belong to the calling user")
    end)
    ffi.C.close(m); ffi.C.close(s)
    if not ok then error(err, 0) end
  end)
end)

suite.test("inactive graphical or background cannot change idle", function()
  T.with_tempdir(function(tmp)
    local vt_state = tmp .. "/vt_state"
    local consoleblank = tmp .. "/consoleblank"
    H.write(consoleblank, "300\n")
    local m, s = open_pty()
    local ok, err = pcall(function()
      for _, case in ipairs({ { "no\n", "" }, { "yes\n", "1" } }) do
        H.write(vt_state, case[1])
        local env = H.ambient_env()
        env.TAM_MONITOR_FIXTURE_VT = "1"
        env.TAM_MONITOR_FIXTURE_VT_STATE = vt_state
        env.TAM_MONITOR_FIXTURE_VT_BG = case[2]
        env.TAM_MONITOR_FIXTURE_CONSOLEBLANK = consoleblank
        local h = spawn_pty({ FIXTURE_BIN, "idle", "5" }, { master = m, slave = s, capture = true, tmp = tmp, env = env })
        local code = h:wait(3)
        T.ok(code ~= 0)
        T.ok(not poll_readable(m, 50))
      end
    end)
    ffi.C.close(m); ffi.C.close(s)
    if not ok then error(err, 0) end
  end)
end)

suite.test("idle uses only console timer sequence", function()
  T.with_tempdir(function(tmp)
    local vt_state = tmp .. "/vt_state"
    local consoleblank = tmp .. "/consoleblank"
    H.write(vt_state, "yes\n")
    H.write(consoleblank, "300\n")
    local m, s = open_pty()
    local ok, err = pcall(function()
      local env = H.ambient_env()
      env.TAM_MONITOR_FIXTURE_VT = "1"
      env.TAM_MONITOR_FIXTURE_VT_STATE = vt_state
      env.TAM_MONITOR_FIXTURE_CONSOLEBLANK = consoleblank
      local h = spawn_pty({ FIXTURE_BIN, "idle", "5" },
        { master = m, slave = s, capture = true, tmp = tmp, env = env, setsid = true, ctty = true })
      local code, _, serr = h:wait(3)
      T.eq(code, 0, serr)
      T.ok(poll_readable(m, 500))
      T.contains(fd_read(m, 64), "\27[9;5]")
      local hbad = spawn_pty({ FIXTURE_BIN, "idle", "61" },
        { master = m, slave = s, capture = true, tmp = tmp, env = env })
      T.ok(hbad:wait(3) ~= 0)
    end)
    ffi.C.close(m); ffi.C.close(s)
    if not ok then error(err, 0) end
  end)
end)

suite.test("idle readback rejects a failed timer change", function()
  T.with_tempdir(function(tmp)
    local vt_state = tmp .. "/vt_state"
    local consoleblank = tmp .. "/consoleblank"
    H.write(vt_state, "yes\n")
    H.write(consoleblank, "0\n")
    local m, s = open_pty()
    local ok, err = pcall(function()
      local env = H.ambient_env()
      env.TAM_MONITOR_FIXTURE_VT = "1"
      env.TAM_MONITOR_FIXTURE_VT_STATE = vt_state
      env.TAM_MONITOR_FIXTURE_CONSOLEBLANK = consoleblank
      local h = spawn_pty({ FIXTURE_BIN, "idle", "5" },
        { master = m, slave = s, capture = true, tmp = tmp, env = env, setsid = true, ctty = true })
      local code, _, serr = h:wait(3)
      T.ok(code ~= 0)
      T.contains(serr, "verification failed")
    end)
    ffi.C.close(m); ffi.C.close(s)
    if not ok then error(err, 0) end
  end)
end)

suite.test("timeout kills helper descendants", function()
  T.with_tempdir(function(root)
    local child_pid = root .. "/child.pid"
    local drm = root .. "/drm"
    local bindir = root .. "/bin"
    H.mkdirp(drm .. "/card1-DP-1")
    H.mkdirp(bindir)
    H.write(drm .. "/card1-DP-1/status", "connected")
    H.write(drm .. "/card1-DP-1/enabled", "enabled")
    local ddc = bindir .. "/tam-brightness-display-ddc"
    H.write(ddc, "#!/usr/bin/env lua5.5\n"
      .. "local ffi = require('ffi')\n"
      .. "ffi.cdef[[ int fork(void); struct ts { long s, n; }; int nanosleep(const struct ts *, struct ts *); ]]\n"
      .. "local pid = ffi.C.fork()\n"
      .. ("if pid > 0 then local f = assert(io.open(%q, 'wb')); f:write(tostring(pid)); f:close() end\n"):format(child_pid)
      .. "ffi.C.nanosleep(ffi.new('struct ts', { 30, 0 }), nil)\n")
    H.chmod("755", ddc)
    local env = H.ambient_env()
    env.PATH = bindir .. ":/usr/bin:/bin"
    env.TAM_MONITOR_FIXTURE_DRM = drm
    env.TAM_MONITOR_FIXTURE_TOOL_TIMEOUT_MS = "200"
    local p = P.run({ FIXTURE_BIN, "brightness", "DP-1" }, { env = env, clear_env = true, timeout = 5 })
    T.ok(p.code ~= 0)
    T.contains(p.stderr, "timed out")
    local pid = tonumber(H.read(child_pid))
    local stat_path = "/proc/" .. pid .. "/stat"
    local alive = H.isfile(stat_path)
    if alive then
      local state = H.read(stat_path):match("^%d+%s+%b()%s+(%S)")
      T.eq(state, "Z")
    end
  end)
end)

local function with_owner(seconds, fn)
  T.with_tempdir(function(root)
    local events = root .. "/events"
    local state = root .. "/active"
    H.write(state, "yes\n")
    local m, s = open_pty()
    local original = termios_bytes(s)
    local env = H.ambient_env()
    env.TAM_MONITOR_FIXTURE_VT = "1"
    env.TAM_MONITOR_FIXTURE_VT_STATE = state
    env.TAM_MONITOR_FIXTURE_VT_EVENTS = events
    local proc = spawn_pty({ FIXTURE_BIN, "blank", "--seconds", tostring(seconds) },
      { master = m, slave = s, env = env, setsid = true, ctty = true })
    local function wait_text(path, text, watch_proc)
      local deadline = P.now() + 4
      while P.now() < deadline do
        if H.isfile(path) and H.read(path):find(text, 1, true) then return end
        if watch_proc and watch_proc:poll() ~= nil then
          error("process exited " .. tostring(watch_proc.code) .. " before " .. text, 2)
        end
        P.sleep(0.02)
      end
      error("missing " .. text, 2)
    end
    local ok, err = pcall(function()
      wait_text(events, "blank", proc)
      fn(proc, m, s, original, events, state, wait_text)
    end)
    if proc:poll() == nil then ffi.C.kill(proc.pid, SIGKILL); pcall(function() proc:wait(2) end) end
    ffi.C.close(m); ffi.C.close(s)
    if not ok then error(err, 0) end
  end)
end

suite.test("guard wakes on timeout and restores terminal", function()
  with_owner(1, function(proc, _, s, original, events)
    T.eq(proc:wait(4), 0)
    T.eq(H.read(events), "blank\nwake\n")
    T.eq(termios_bytes(s), original)
  end)
end)

suite.test("wake key is consumed and terminal restored", function()
  with_owner(10, function(proc, m, s, original, events)
    ffi.C.write(m, "x", 1)
    T.eq(proc:wait(4), 0)
    T.eq(H.read(events), "blank\nwake\n")
    T.eq(termios_bytes(s), original)
  end)
end)

suite.test("guard survives owner sigkill and hangup", function()
  with_owner(10, function(proc, _, _, _, events, _, wait_text)
    ffi.C.kill(proc.pid, SIGKILL)
    proc:wait(3)
    wait_text(events, "wake")
  end)
end)

suite.test("stopped owner cannot stop timeout recovery", function()
  with_owner(1, function(proc, _, s, original, events, _, wait_text)
    ffi.C.kill(proc.pid, SIGSTOP)
    local ok, err = pcall(wait_text, events, "wake")
    ffi.C.kill(proc.pid, SIGCONT)
    if not ok then error(err, 0) end
    T.eq(proc:wait(4), 0)
    T.eq(termios_bytes(s), original)
  end)
end)

suite.test("switching vt does not wake the other session", function()
  with_owner(10, function(proc, _, _, _, events, state)
    H.write(state, "no\n")
    T.eq(proc:wait(4), 0)
    T.eq(H.read(events), "blank\n")
  end)
end)

suite.test("ctrl-c recovers and restores terminal", function()
  with_owner(10, function(proc, m, s, original, events)
    ffi.C.write(m, "\3", 1)
    T.eq(proc:wait(4), 130)
    T.eq(H.read(events), "blank\nwake\n")
    T.eq(termios_bytes(s), original)
  end)
end)

suite.test("tui pty quit and resize without console", function()
  T.with_tempdir(function(root)
    local drm = root .. "/drm"
    H.mkdirp(drm .. "/card1-DP-1")
    H.write(drm .. "/card1-DP-1/status", "connected")
    H.write(drm .. "/card1-DP-1/enabled", "enabled")
    local m, s = open_pty()
    local original = termios_bytes(s)
    set_winsize(s, 24, 80)
    local env = H.ambient_env()
    env.TERM = "xterm"
    env.TAM_MONITOR_FIXTURE_DRM = drm
    env.TAM_MONITOR_FIXTURE_VT = "deny"
    local proc = spawn_pty({ FIXTURE_BIN }, { master = m, slave = s, env = env })
    local ok, err = pcall(function()
      T.ok(poll_readable(m, 3000))
      fd_read(m, 8192)
      set_winsize(s, 5, 30)
      ffi.C.kill(proc.pid, SIGWINCH)
      ffi.C.write(m, "boq", 3)
      T.eq(proc:wait(4), 0)
      T.eq(termios_bytes(s), original)
    end)
    if proc:poll() == nil then ffi.C.kill(proc.pid, SIGKILL); pcall(function() proc:wait(2) end) end
    ffi.C.close(m); ffi.C.close(s)
    if not ok then error(err, 0) end
  end)
end)

suite.test("cli bad arguments and piped tui fail cleanly", function()
  for _, args in ipairs({ { "blank", "--seconds", "0" }, { "idle", "61" }, { "layout" }, {} }) do
    local argv = { PRODUCT_BIN }
    for _, a in ipairs(args) do argv[#argv + 1] = a end
    local r = P.run(argv, { timeout = 3 })
    T.ok(r.code ~= 0)
    T.not_contains(r.stderr, "Traceback")
  end
end)

suite.test("installed command metadata without desktop", function()
  T.with_tempdir(function(root)
    local prefix = root .. "/installed"
    local r = P.run({ "make", "install", "PREFIX=" .. prefix }, { timeout = 30 })
    T.eq(r.code, 0, r.stderr)
    local cmd = prefix .. "/bin/tam-monitor"
    local r2 = P.run({ cmd, "list", "--json", "--no-probe" },
      { env = { PATH = os.getenv("PATH") or "/usr/bin:/bin" }, clear_env = true, timeout = 3 })
    T.eq(r2.code, 0, r2.stderr)
    local parsed = json.decode(r2.stdout)
    T.ok(json.is_array(parsed))
    T.ok(H.isfile(prefix .. "/share/doc/tam-monitor/README"))
  end)
end)

return suite
