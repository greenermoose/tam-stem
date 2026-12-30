--- Console identity, duplicate-session refusal and PATH-first dispatch.
local ffi = require("ffi")
local bit = require("bit")
local H = require("harness")

local ROOT = H.ROOT
local SOURCE = ROOT .. "/src/desktop/session"
local console = assert(loadfile(SOURCE .. "/console.lua"))()
local LUA = os.getenv("LUA") or "lua5.5"

ffi.cdef[[
int tcd_openpty(int *m, int *s, char *name, const void *t, const void *w) __asm__("openpty");
int tcd_ioctl(int fd, unsigned long req, ...) __asm__("ioctl");
int tcd_bind(int sockfd, const void *addr, unsigned int addrlen) __asm__("bind");
int tcd_listen(int sockfd, int backlog) __asm__("listen");
int tcd_accept(int sockfd, void *addr, unsigned int *addrlen) __asm__("accept");
]]

local TIOCSCTTY = 0x540e
local SIGSEGV = 11

local T = H.suite("test_console_desktop")

local function with_hooks(overrides, fn)
  local saved = {}
  for k, v in pairs(overrides) do
    saved[k] = console.hooks[k]
    console.hooks[k] = v
  end
  local ok, res = pcall(fn)
  for k, v in pairs(saved) do console.hooks[k] = v end
  if not ok then error(res, 0) end
  return res
end

local function session(changes)
  local values = { Active = "yes", Remote = "no", Type = "tty", Class = "user",
    User = "1000", VTNr = "1", Seat = "seat0", Id = "7" }
  if changes then for k, v in pairs(changes) do values[k] = v end end
  local lines = {}
  for _, k in ipairs({ "Active", "Remote", "Type", "Class", "User", "VTNr", "Seat", "Id" }) do
    lines[#lines + 1] = k .. "=" .. values[k]
  end
  return table.concat(lines, "\n")
end

local function check(args)
  args = args or {}
  local outputs = { args.session or session(), args.units or "[]" }
  local idx = 0
  local function fake_cmd()
    idx = idx + 1
    return outputs[idx]
  end
  local fg = args.foreground
  if fg == nil then fg = true end
  local ok, res = pcall(console.session_environment,
    args.tty or "/dev/tty1",
    args.uid == nil and 1000 or args.uid,
    fg,
    fake_cmd,
    function() return args.compositor_running or false end)
  if ok then return { ok = true, env = res } end
  return { ok = false, message = tostring(res) }
end

for _, init in ipairs({ "openrc", "runit" }) do
T(init .. " checks the active elogind seat and existing compositors", function()
  local previous = console.direct_init
  console.direct_init = function() return init end
  local active = check({ units = "unexpected systemctl" })
  local remote = check({ session = session({ Remote = "yes" }) })
  local busy = check({ compositor_running = true })
  console.direct_init = previous
  H.eq(active.ok, true)
  H.eq(remote.ok, false)
  H.eq(busy.ok, false)
end)
end

T("direct_init detects OpenRC at /sbin/openrc and merged-usr /usr/bin/openrc", function()
  local function fixture(dirs, files)
    local root = H.tmpdir("direct-init ")
    for _, dir in ipairs(dirs or {}) do H.mkdirp(root .. dir) end
    for _, file in ipairs(files or {}) do
      H.mkdirp(root .. file:match("^(.*)/"))
      H.write(root .. file, "")
      H.chmod("755", root .. file)
    end
    return root
  end
  H.eq(console.direct_init(fixture({}, { "/sbin/openrc" })), "openrc")
  H.eq(console.direct_init(fixture({}, { "/usr/bin/openrc" })), "openrc")
  H.eq(console.direct_init(fixture({ "/etc/runit" }, { "/usr/bin/openrc", "/usr/bin/runit" })), "openrc")
  H.eq(console.direct_init(fixture({ "/run/systemd/system" }, { "/usr/bin/openrc" })), nil)
  H.eq(console.direct_init(fixture({ "/etc/runit" }, {})), "runit")
  H.eq(console.direct_init(fixture({}, {})), nil)
end)

T("foreground text login supplies actual identity", function()
  local r = check()
  H.eq(r.ok, true, r.message)
  H.eq(r.env, { XDG_SESSION_ID = "7", XDG_SEAT = "seat0",
    XDG_VTNR = "1", XDG_SESSION_TYPE = "tty" })
  r = check({ session = session({ VTNr = "3" }), tty = "/dev/tty3" })
  H.eq(r.ok, true, r.message)
  H.eq(r.env.XDG_VTNR, "3")
end)

T("remote graphical foreign inactive and wrong vt sessions are refused", function()
  for _, changes in ipairs({ { Remote = "yes" }, { Type = "wayland" },
    { User = "1001" }, { Active = "no" }, { VTNr = "2" }, { Seat = "" },
    { Id = "" }, { Class = "greeter" } }) do
    local r = check({ session = session(changes) })
    H.eq(r.ok, false, H.fmt(changes))
  end
end)

T("ssh root and background invocations are refused before bus queries", function()
  for i, c in ipairs({ { tty = "/dev/pts/0" }, { uid = 0 }, { foreground = false } }) do
    local r = check(c)
    H.eq(r.ok, false, "case " .. i)
  end
end)

T("active and stopping sessions are refused without waiting", function()
  for _, state in ipairs({ "active", "activating", "deactivating", "reloading" }) do
    local r = check({ units = H.json_encode({ { active = state } }) })
    H.eq(r.ok, false, state)
  end
  local r = check({ compositor_running = true })
  H.eq(r.ok, false)
  r = check({ units = '[{"active":"inactive"},{"active":"failed"}]' })
  H.eq(r.ok, true, r.message)
end)

T("compositor running and desktop busy inspect both compositors", function()
  local seqs = { { 0 }, { 1, 0 }, { 1, 1 } }
  local expected = { true, true, false }
  local recorded = {}
  for idx, seq in ipairs(seqs) do
    local pos, calls = 0, {}
    local res = with_hooks({
      run = function(argv)
        calls[#calls + 1] = argv
        pos = pos + 1
        return { code = seq[pos], stdout = "", stderr = "" }
      end,
    }, function() return console.compositor_running(1000) end)
    H.eq(res, expected[idx])
    recorded[idx] = calls
  end
  H.eq(recorded[1][1], { "/usr/bin/pgrep", "-u", "1000", "-x", "Hyprland" })
  H.eq(recorded[2][2], { "/usr/bin/pgrep", "-u", "1000", "-x", "tam-pane" })

  local ok_err = pcall(with_hooks, {
    run = function() return { code = 2, stdout = "", stderr = "" } end,
  }, function() return console.compositor_running(1000) end)
  H.eq(ok_err, false)

  local busy_results = {}
  local probe_seq = { true, false }
  local p_idx = 0
  local orig_query, orig_comp = console.query, console.compositor_running
  console.query = function() return '[{"active":"inactive"}]' end
  console.compositor_running = function() p_idx = p_idx + 1; return probe_seq[p_idx] end
  busy_results[1] = console.desktop_busy()
  busy_results[2] = console.desktop_busy()
  console.query, console.compositor_running = orig_query, orig_comp
  H.eq(busy_results, { true, false })
end)

T("unknown bus state is not permission to start", function()
  for _, units in ipairs({ "invalid", "{}", "[{}]" }) do
    local r = check({ units = units })
    H.eq(r.ok, false, units)
  end
  local ok, err = pcall(console.session_environment, "/dev/tty1", 1000, true, function()
    error({ kind = "TimeoutExpired", message = "loginctl timed out" }, 0)
  end)
  H.eq(ok, false)
  H.eq(type(err) == "table" and err.kind, "TimeoutExpired")
end)

T("dispatch clears stale graphics and selects target session", function()
  local tmp = H.tmpdir("console home ")
  local pane = tmp .. "/tam-pane-session"
  H.write(pane, "")
  H.chmod("755", pane)
  local identity = check().env
  local empty_path = H.tmpdir("console path ")

  local orig_se, orig_gs = console.session_environment, console.guarded_session
  local captured = {}
  console.session_environment = function() return identity end
  console.guarded_session = function(path, env)
    captured = { path = path, env = env }
    return 23
  end
  local ok, err = pcall(with_hooks, {
    ttyname = function() return "/dev/tty1" end,
    isatty = function() return true end,
    tcgetpgrp = function() return 100 end,
    getpgrp = function() return 100 end,
    environ = function()
      return {
        PATH = empty_path,
        WAYLAND_DISPLAY = "stale",
        TAM_PANE_SOCKET = "/tmp/stale.sock",
        TAM_BALM_SOCKET = "/tmp/stale-balm.sock",
        TAM_BALM_REPORT_FD = "99",
        TAM_PANE_BIN = "/home/user/.local/bin/tam-pane",
        XDG_SESSION_ID = "stale",
      }
    end,
  }, function()
    for _, extra in ipairs({ {}, { "tam-pane" }, { "pane" } }) do
      local argv = { tmp }
      for _, a in ipairs(extra) do argv[#argv + 1] = a end
      local code = console.main(argv)
      H.eq(code, 23)
      H.eq(captured.path, pane)
      H.eq(captured.env.TAM_PANE_BIN, "/home/user/.local/bin/tam-pane")
      H.eq(captured.env.XDG_SESSION_ID, "7")
      H.eq(captured.env.WAYLAND_DISPLAY, nil)
      H.eq(captured.env.TAM_PANE_SOCKET, nil)
      H.eq(captured.env.TAM_BALM_SOCKET, nil)
      H.eq(captured.env.TAM_BALM_REPORT_FD, nil)
    end
    for _, extra in ipairs({ { "hyprland" }, { "sway" }, { "pane", "extra" } }) do
      local argv = { tmp }
      for _, a in ipairs(extra) do argv[#argv + 1] = a end
      local bad_ok = pcall(console.main, argv)
      H.eq(bad_ok, false)
    end
  end)
  console.session_environment, console.guarded_session = orig_se, orig_gs
  if not ok then error(err, 0) end
end)

T("a session launcher on PATH wins over the installed one", function()
  local installed = H.tmpdir("console installed ")
  H.write(installed .. "/tam-pane-session", "")
  H.chmod("755", installed .. "/tam-pane-session")
  local plain = H.tmpdir("console plain ")
  H.write(plain .. "/tam-pane-session", "")
  H.chmod("644", plain .. "/tam-pane-session")
  local dev = H.tmpdir("console dev ")
  H.write(dev .. "/tam-pane-session", "")
  H.chmod("755", dev .. "/tam-pane-session")
  local cwd = H.tmpdir("console cwd ")
  H.write(cwd .. "/tam-pane-session", "")
  H.chmod("755", cwd .. "/tam-pane-session")

  H.eq(console.resolve_endpoint(installed, {}, table.concat({ "", ".", "bin", plain, dev }, ":")), dev .. "/tam-pane-session")
  H.eq(console.resolve_endpoint(installed, { "pane" }, dev), dev .. "/tam-pane-session")
  H.eq(console.resolve_endpoint(installed, {}, table.concat({ ".", plain }, ":")), installed .. "/tam-pane-session")
  H.eq(console.resolve_endpoint(installed, {}, ""), installed .. "/tam-pane-session")
end)

T("help does not require a tty or start anything", function()
  local r = H.run({ LUA, "-E", SOURCE .. "/console.lua", "/missing", "--help" },
    { timeout = 10 })
  H.eq(r.code, 0)
  H.contains(r.out, "Usage: tam-desktop [tam-pane]")
  H.contains(r.out, "tam-balm")
  H.contains(r.out, "Start the default desktop (tam-pane)")
  H.contains(r.out, "tam-desktop tam-pane")
  H.not_contains(r.out, "tam-desktop hyprland")
end)

T("console is held through desktop exit and unknown cleanup", function()
  local root = H.tmpdir("console guard ")
  local endpoint = root .. "/desktop"
  H.write(endpoint, "#!/usr/bin/env lua5.5\n"
    .. "local ffi = require('ffi')\n"
    .. "ffi.cdef[[ struct ts { long s, n; }; int nanosleep(const struct ts *, struct ts *); ]]\n"
    .. ("local root = %q\n"):format(root)
    .. "io.open(root .. '/ready', 'wb'):close()\n"
    .. "for _ = 1, 500 do\n"
    .. "  local f = io.open(root .. '/exit', 'rb')\n"
    .. "  if f then f:close(); break end\n"
    .. "  ffi.C.nanosleep(ffi.new('struct ts', { 0, 20000000 }), nil)\n"
    .. "end\n"
    .. "os.exit(23)\n")
  H.chmod("755", endpoint)

  local runner = root .. "/runner.lua"
  H.write(runner, ("local console = assert(loadfile(%q))()\n"):format(SOURCE .. "/console.lua")
    .. ("local root = %q\n"):format(root)
    .. "local function probe()\n"
    .. "  io.open(root .. '/cleanup', 'wb'):close()\n"
    .. "  local f = io.open(root .. '/stopped', 'rb')\n"
    .. "  if not f then error('bus unavailable', 0) end\n"
    .. "  f:close()\n"
    .. "  return false\n"
    .. "end\n"
    .. ("os.exit(console.guarded_session(%q, require('tam.posix').environ(), probe))\n"):format(endpoint))

  local m, s = ffi.new("int[1]"), ffi.new("int[1]")
  assert(ffi.C.tcd_openpty(m, s, nil, nil, nil) == 0, "openpty failed")
  local master, slave = m[0], s[0]
  local original = console.hooks.tcgetattr(slave)

  local pid = ffi.C.fork()
  if pid == 0 then
    ffi.C.setsid()
    ffi.C.dup2(slave, 0)
    ffi.C.tcd_ioctl(0, TIOCSCTTY, ffi.cast("int", 0))
    local dn = ffi.C.open("/dev/null", 1)
    if dn >= 0 then ffi.C.dup2(dn, 1); ffi.C.dup2(dn, 2); ffi.C.close(dn) end
    ffi.C.close(master)
    if slave > 2 then ffi.C.close(slave) end
    local argv = ffi.new("char *[4]")
    argv[0] = ffi.cast("char *", LUA)
    argv[1] = ffi.cast("char *", "-E")
    argv[2] = ffi.cast("char *", runner)
    argv[3] = nil
    ffi.C.execvp(LUA, argv)
    ffi.C._exit(127)
  end
  assert(pid > 0, "fork failed")

  local function poll_child()
    local st = ffi.new("int[1]")
    local rc = ffi.C.waitpid(pid, st, 1)
    if rc <= 0 then return nil end
    local sig = bit.band(st[0], 127)
    return sig == 0 and bit.rshift(st[0], 8) or -sig
  end

  local ok, err = pcall(function()
    local function wait_file(name)
      local deadline = H.now() + 5
      while not H.isfile(root .. "/" .. name) do
        H.eq(poll_child(), nil, "guard exited before " .. name)
        H.ok(H.now() < deadline, "timeout waiting for " .. name)
        H.sleep(0.02)
      end
    end
    wait_file("ready")
    local mode = console.hooks.tcgetattr(slave)
    H.eq(bit.band(mode.c_lflag, bit.bor(console.ISIG, console.ECHO)), 0)
    local payload = "\26\3echo SHOULD_NOT_REACH_SHELL\npartial"
    ffi.C.write(master, payload, #payload)
    ffi.C.kill(pid, console.SIGTSTP)
    H.sleep(0.1)
    H.eq(poll_child(), nil)
    H.not_contains(H.read("/proc/" .. pid .. "/status"), "State:\tT")
    H.write(root .. "/exit", "")
    wait_file("cleanup")
    H.eq(poll_child(), nil)
    H.eq(bit.band(console.hooks.tcgetattr(slave).c_lflag, console.ISIG), 0)
    H.write(root .. "/stopped", "")
    local deadline = H.now() + 5
    local code = nil
    while code == nil and H.now() < deadline do
      code = poll_child()
      if code == nil then H.sleep(0.02) end
    end
    H.eq(code, 23)
    local after = console.hooks.tcgetattr(slave)
    local function termios_bytes(t)
      local b = ffi.new("struct console_termios[1]", { t })
      return ffi.string(ffi.cast("const char *", b), ffi.sizeof(t))
    end
    H.eq(termios_bytes(after), termios_bytes(original))
    ffi.C.fcntl(slave, 4, ffi.cast("int", 2048)) -- O_NONBLOCK
    local buf = ffi.new("char[4096]")
    local n = tonumber(ffi.C.read(slave, buf, 4096))
    H.ok(n < 0 and ffi.errno() == 11, "queued input reached the shell")
  end)

  H.write(root .. "/exit", "")
  H.write(root .. "/stopped", "")
  if poll_child() == nil then
    ffi.C.kill(pid, 9)
    local st = ffi.new("int[1]")
    ffi.C.waitpid(pid, st, 0)
  end
  ffi.C.close(master)
  ffi.C.close(slave)
  if not ok then error(err, 0) end
end)

T("failed exec restores console and signal handlers", function()
  local m, s = ffi.new("int[1]"), ffi.new("int[1]")
  assert(ffi.C.tcd_openpty(m, s, nil, nil, nil) == 0)
  local original = console.hooks.tcgetattr(s[0])
  local last_set = nil
  local function termios_bytes(t)
    local b = ffi.new("struct console_termios[1]", { t })
    return ffi.string(ffi.cast("const char *", b), ffi.sizeof(t))
  end
  local ok, err = pcall(with_hooks, {
    tcgetattr = function() return original end,
    tcsetattr = function(fd, act, t) last_set = { fd = fd, act = act, bytes = termios_bytes(t) } end,
    spawn = function() error({ kind = "FileNotFoundError", message = "missing" }, 0) end,
  }, function()
    console.guarded_session("/missing", {})
  end)
  ffi.C.close(m[0]); ffi.C.close(s[0])
  H.eq(ok, false)
  H.eq(type(err) == "table" and err.kind, "FileNotFoundError")
  H.eq(last_set.fd, 0)
  H.eq(last_set.act, console.TCSAFLUSH)
  H.eq(last_set.bytes, termios_bytes(original))
end)

T("external termination stops graphics before releasing console", function()
  local m, s = ffi.new("int[1]"), ffi.new("int[1]")
  assert(ffi.C.tcd_openpty(m, s, nil, nil, nil) == 0)
  local original = console.hooks.tcgetattr(s[0])
  local terminated = false
  local stop_argv = nil
  local sent = false
  local child = {
    returncode = -console.SIGTERM,
    poll = function()
      if not sent then
        sent = true
        ffi.C.kill(ffi.C.getpid(), console.SIGTERM)
      end
      return nil
    end,
    terminate = function() terminated = true end,
    wait = function(self) return self.returncode end,
  }
  local probes = 0
  local probe = function()
    probes = probes + 1
    return probes == 1
  end
  local code = with_hooks({
    tcgetattr = function() return original end,
    tcsetattr = function() end,
    spawn = function() return child end,
    run = function(argv) stop_argv = argv; return { code = 0, stdout = "", stderr = "" } end,
    sleep = function() end,
  }, function()
    return console.guarded_session("/desktop", {}, probe)
  end)
  ffi.C.close(m[0]); ffi.C.close(s[0])
  H.eq(code, 143)
  H.eq(terminated, true)
  H.eq(stop_argv, { "/usr/bin/systemctl", "--user", "stop", "tam-pane-session.target", "tam-pane-session.scope" })
  H.eq(probes, 2)
end)

T("normal exit startup failure and crash wait for graphics to stop", function()
  local m, s = ffi.new("int[1]"), ffi.new("int[1]")
  assert(ffi.C.tcd_openpty(m, s, nil, nil, nil) == 0)
  local original = console.hooks.tcgetattr(s[0])
  for _, pair in ipairs({ { 0, 0 }, { 1, 1 }, { -SIGSEGV, 128 + SIGSEGV } }) do
    local child = {
      returncode = pair[1],
      poll = function(self) return self.returncode end,
      wait = function(self) return self.returncode end,
    }
    local probes = 0
    local code = with_hooks({
      tcgetattr = function() return original end,
      tcsetattr = function() end,
      spawn = function() return child end,
      sleep = function() end,
    }, function()
      return console.guarded_session("/desktop", {}, function()
        probes = probes + 1
        return probes == 1
      end)
    end)
    H.eq(code, pair[2])
    H.eq(probes, 2)
  end
  ffi.C.close(m[0]); ffi.C.close(s[0])
end)

T("public help needs no native providers or installed session tree", function()
  local r = H.run({ "/bin/sh", SOURCE .. "/desktop", "--help" },
    { env = { PATH = "/nonexistent" }, timeout = 10 })
  H.eq(r.code, 0, r.err)
  H.contains(r.out, "Usage: tam-desktop [tam-pane]")
  H.contains(r.out, "tam-balm")
  H.contains(r.out, "Start the default desktop (tam-pane)")
  H.contains(r.out, "tam-desktop tam-pane")
  H.not_contains(r.out, "tam-desktop hyprland")
end)

local function with_balm_server(mode, reply, fn)
  local dir = H.tmpdir("balm-sock-")
  local sock_path = dir .. "/balm.sock"
  local req_path = dir .. "/request"
  local lfd = ffi.C.socket(1, 1, 0) -- AF_UNIX, SOCK_STREAM
  assert(lfd >= 0, "socket failed")
  local addr = ffi.new("struct console_sockaddr_un")
  addr.sun_family = 1
  ffi.copy(addr.sun_path, sock_path, #sock_path)
  assert(ffi.C.tcd_bind(lfd, addr, ffi.sizeof(addr)) == 0, "bind failed")
  assert(ffi.C.tcd_listen(lfd, 4) == 0, "listen failed")

  local pid = ffi.C.fork()
  if pid == 0 then
    local cfd = ffi.C.tcd_accept(lfd, nil, nil)
    if cfd >= 0 then
      if mode ~= "early_close" then
        local buf = ffi.new("char[256]")
        local n = tonumber(ffi.C.read(cfd, buf, 256))
        if n and n > 0 then
          local f = io.open(req_path, "wb")
          if f then f:write(ffi.string(buf, n)); f:close() end
        end
        if reply and #reply > 0 then
          ffi.C.write(cfd, reply, #reply)
        end
      end
      ffi.C.close(cfd)
    end
    ffi.C.close(lfd)
    ffi.C._exit(0)
  end
  assert(pid > 0, "fork failed")
  ffi.C.close(lfd)

  local ok, res = pcall(fn, sock_path, req_path)
  local st = ffi.new("int[1]")
  ffi.C.waitpid(pid, st, 0)
  if not ok then error(res, 0) end
  return res
end

T("tam-desktop asks tam-balm over TAM_BALM_SOCKET when not on a VT", function()
  local tmp = H.tmpdir("balm-dispatch-")
  with_balm_server("reply", "ok\n", function(sock_path, req_path)
    local code = with_hooks({
      isatty = function() return true end,
      ttyname = function() return "/dev/pts/3" end,
      environ = function() return { PATH = tmp, TAM_BALM_SOCKET = sock_path } end,
    }, function()
      return console.main({ tmp })
    end)
    H.eq(code, 0)
    H.eq(H.read(req_path), "desktop\n")
  end)

  with_balm_server("reply", "error desktop is already running\n", function(sock_path, req_path)
    H.raises_like(function()
      with_hooks({
        isatty = function() return true end,
        ttyname = function() return "/dev/pts/3" end,
        environ = function() return { PATH = tmp, TAM_BALM_SOCKET = sock_path } end,
      }, function()
        console.main({ tmp })
      end)
    end, "desktop is already running")
    H.eq(H.read(req_path), "desktop\n")
  end)
end)

T("ask_balm handles nothing, empty line, early close, and missing socket", function()
  with_balm_server("reply", "", function(sock_path)
    H.raises_like(function() console.ask_balm(sock_path) end, "closed the connection without answering")
  end)

  with_balm_server("reply", "\n", function(sock_path)
    H.raises_like(function() console.ask_balm(sock_path) end, "empty reply")
  end)

  with_balm_server("early_close", nil, function(sock_path)
    H.raises_like(function() console.ask_balm(sock_path) end, "closed the connection without answering")
  end)

  local gone = H.tmpdir("balm-gone-") .. "/missing.sock"
  H.raises_like(function() console.ask_balm(gone) end, "cannot connect to tam%-balm")
end)

T("errors are written to TAM_BALM_REPORT_FD as well as stderr", function()
  local p = ffi.new("int[2]")
  assert(ffi.C.pipe(p) == 0, "pipe failed")
  local rfd, wfd = p[0], p[1]
  local dir = H.tmpdir("balm-report-")
  local err_path = dir .. "/stderr"

  local pid = ffi.C.fork()
  if pid == 0 then
    ffi.C.close(rfd)
    local dn = ffi.C.open("/dev/null", 0)
    if dn >= 0 then ffi.C.dup2(dn, 0); if dn > 0 then ffi.C.close(dn) end end
    local ef = ffi.C.open(err_path, 577, ffi.cast("int", tonumber("644", 8))) -- O_WRONLY|O_CREAT|O_TRUNC
    if ef >= 0 then ffi.C.dup2(ef, 2); if ef > 2 then ffi.C.close(ef) end end
    ffi.C.setenv("TAM_BALM_REPORT_FD", tostring(wfd), 1)
    ffi.C.unsetenv("TAM_BALM_SOCKET")
    local argv = ffi.new("char *[6]")
    argv[0] = ffi.cast("char *", LUA)
    argv[1] = ffi.cast("char *", "-E")
    argv[2] = ffi.cast("char *", SOURCE .. "/console.lua")
    argv[3] = ffi.cast("char *", "/missing")
    argv[4] = ffi.cast("char *", "bogus-session")
    argv[5] = nil
    ffi.C.execvp(LUA, argv)
    ffi.C._exit(127)
  end
  assert(pid > 0, "fork failed")
  ffi.C.close(wfd)

  local chunks = {}
  local buf = ffi.new("char[512]")
  while true do
    local n = tonumber(ffi.C.read(rfd, buf, 512))
    if n and n > 0 then chunks[#chunks + 1] = ffi.string(buf, n)
    else break end
  end
  ffi.C.close(rfd)
  local st = ffi.new("int[1]")
  ffi.C.waitpid(pid, st, 0)
  local code = bit.band(st[0], 127) == 0 and bit.rshift(st[0], 8) or -1
  H.eq(code, 1)
  local report = table.concat(chunks)
  local stderr = H.read(err_path)
  H.contains(report, "expected no arguments or 'tam-pane'")
  H.contains(stderr, "tam-desktop: expected no arguments or 'tam-pane'")
end)
