#!/usr/bin/env lua5.5
-- Start the installed desktop only from an authenticated foreground text VT.

do
  local home = os.getenv("HOME") or ""
  package.cpath = (home ~= "" and (home .. "/.local/lib/lua/5.5/?.so;") or "")
    .. "/usr/lib/lua/5.5/?.so"
end

local bit = require("bit")
local ffi = require("ffi")

do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  if src then
    ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
    local r = ffi.C.realpath(src, nil)
    local resolved = r ~= nil and ffi.string(r) or src
    if r ~= nil then ffi.C.free(r) end
    local dir = resolved:match("^(.*)/[^/]+$") or "."
    if dir:sub(-16) == "/desktop/session" then
      package.path = dir .. "/../../../../libtam/lua/?.lua;/usr/share/tamlinux/lua/?.lua"
    else
      package.path = dir .. "/../lua/?.lua;/usr/share/tamlinux/lua/?.lua"
    end
  end
end

local json = require("tam.json")
local posix = require("tam.posix")

ffi.cdef[[
struct console_termios {
    unsigned int c_iflag, c_oflag, c_cflag, c_lflag;
    unsigned char c_line;
    unsigned char c_cc[32];
    unsigned int c_ispeed, c_ospeed;
};
struct console_sigset { unsigned long val[16]; };
struct console_sfd_info {
    uint32_t ssi_signo;
    int32_t ssi_errno, ssi_code;
    uint32_t ssi_pid, ssi_uid;
    int32_t ssi_fd;
    uint32_t ssi_tid, ssi_band, ssi_overrun, ssi_trapno;
    int32_t ssi_status, ssi_int;
    uint64_t ssi_ptr, ssi_utime, ssi_stime, ssi_addr;
    uint16_t ssi_addr_lsb;
    uint16_t __pad2;
    int32_t ssi_syscall;
    uint64_t ssi_call_addr;
    uint32_t ssi_arch;
    uint8_t __pad[28];
};
struct console_sockaddr_un {
    unsigned short sun_family;
    char sun_path[108];
};
typedef void (*console_sighandler_t)(int);
int tcgetattr(int fd, struct console_termios *termios_p);
int tcsetattr(int fd, int optional_actions, const struct console_termios *termios_p);
char *ttyname(int fd);
int tcgetpgrp(int fd);
int getpgrp(void);
console_sighandler_t signal(int signum, console_sighandler_t handler);
int sigemptyset(struct console_sigset *set);
int sigaddset(struct console_sigset *set, int signum);
int sigprocmask(int how, const struct console_sigset *set, struct console_sigset *oldset);
int signalfd(int fd, const struct console_sigset *mask, int flags);
ssize_t send(int sockfd, const void *buf, size_t len, int flags);
]]

local C = ffi.C
local M = {}

M.COMPOSITORS = { "Hyprland", "tam-pane" }
M.DEFAULT_SESSION = "tam-pane"
M.SESSION_ENDPOINTS = {
  ["tam-pane"] = "tam-pane-session",
  pane = "tam-pane-session",
}
M.USAGE = table.concat({
  "Usage: tam-desktop [tam-pane]",
  "Start the installed Tamlinux desktop from a local text login or tam-balm.",
  "  tam-desktop           Start the default desktop (tam-pane)",
  "  tam-desktop tam-pane  Start the tam-pane session (alias: pane)",
}, "\n")

local AF_UNIX = 1
local SOCK_STREAM = 1
local SOCK_CLOEXEC = 524288
local MSG_NOSIGNAL = 0x4000
local EPIPE, ECONNRESET = 32, 104
local SIGPIPE = 13
local F_GETFD, F_SETFD, FD_CLOEXEC = 1, 2, 1
local IXON = 0x0400
local ISIG = 0x0001
local ECHO = 0x0008
local ECHONL = 0x0040
local TCSAFLUSH = 2
local SIGHUP, SIGINT, SIGTERM = 1, 2, 15
local SIGTSTP, SIGTTIN, SIGTTOU = 20, 21, 22
local SIG_BLOCK, SIG_SETMASK = 0, 2
local SFD_NONBLOCK, SFD_CLOEXEC = 2048, 524288
local SIG_DFL = ffi.cast("console_sighandler_t", 0)
local SIG_IGN = ffi.cast("console_sighandler_t", 1)

M.IXON, M.ISIG, M.ECHO, M.ECHONL, M.TCSAFLUSH = IXON, ISIG, ECHO, ECHONL, TCSAFLUSH
M.SIGHUP, M.SIGINT, M.SIGTERM, M.SIGTSTP, M.SIGTTIN, M.SIGTTOU = SIGHUP, SIGINT, SIGTERM, SIGTSTP, SIGTTIN, SIGTTOU

local function default_run(argv, opts)
  return posix.run(argv, opts)
end

local function default_tcgetattr(fd)
  local t = ffi.new("struct console_termios")
  if C.tcgetattr(fd, t) ~= 0 then error("tcgetattr failed: " .. posix.strerror(), 0) end
  return t
end

local function default_tcsetattr(fd, action, t)
  if C.tcsetattr(fd, action, t) ~= 0 then error("tcsetattr failed: " .. posix.strerror(), 0) end
end

local function parse_fd_env(env, name)
  local raw = env and env[name]
  if type(raw) ~= "string" or not raw:match("^%d+$") then return nil end
  local fd = tonumber(raw)
  if not fd or fd < 3 then return nil end
  return fd
end

local function set_fd_cloexec(fd, on)
  if not fd then return end
  local flags = tonumber(C.fcntl(fd, F_GETFD))
  if flags >= 0 then
    local next_flags = on and bit.bor(flags, FD_CLOEXEC) or bit.band(flags, bit.bnot(FD_CLOEXEC))
    C.fcntl(fd, F_SETFD, ffi.cast("int", next_flags))
  end
end

local function default_spawn(endpoint, env, old_mask)
  if not posix.is_file(endpoint) or C.access(endpoint, 1) ~= 0 then
    error({ kind = "FileNotFoundError", message = "cannot execute " .. endpoint }, 0)
  end
  local link_fd = parse_fd_env(env, "TAM_BALM_LINK_FD")
  local cmd = { "/usr/bin/env", "-i", "--" }
  for k, v in pairs(env) do cmd[#cmd + 1] = k .. "=" .. tostring(v) end
  cmd[#cmd + 1] = endpoint
  local cargv = ffi.new("char *[?]", #cmd + 1)
  for i, s in ipairs(cmd) do cargv[i - 1] = ffi.cast("char *", s) end
  cargv[#cmd] = nil

  local pid = C.fork()
  if pid == 0 then
    if old_mask then C.sigprocmask(SIG_SETMASK, old_mask, nil) end
    C.signal(SIGTSTP, SIG_DFL)
    C.signal(SIGTTIN, SIG_DFL)
    C.signal(SIGTTOU, SIG_DFL)
    if link_fd then set_fd_cloexec(link_fd, false) end
    local devnull = C.open("/dev/null", posix.O_RDONLY)
    if devnull >= 0 then
      C.dup2(devnull, 0)
      if devnull > 0 then C.close(devnull) end
    end
    C.execvp(cmd[1], cargv)
    C._exit(127)
  end
  if pid < 0 then error("fork failed: " .. posix.strerror(), 0) end
  if link_fd then C.close(link_fd) end

  local child = { pid = pid, returncode = nil }
  function child:poll()
    if self.returncode ~= nil then return self.returncode end
    local st = ffi.new("int[1]")
    local rc = C.waitpid(self.pid, st, posix.WNOHANG)
    if rc <= 0 then return nil end
    local sig = bit.band(st[0], 127)
    self.returncode = sig == 0 and bit.rshift(st[0], 8) or -sig
    return self.returncode
  end
  function child:terminate()
    C.kill(self.pid, SIGTERM)
  end
  function child:wait()
    if self.returncode ~= nil then return self.returncode end
    local st = ffi.new("int[1]")
    local rc
    repeat rc = C.waitpid(self.pid, st, 0) until rc >= 0 or ffi.errno() ~= posix.EINTR
    if rc > 0 then
      local sig = bit.band(st[0], 127)
      self.returncode = sig == 0 and bit.rshift(st[0], 8) or -sig
    end
    return self.returncode
  end
  return child
end

M.hooks = {
  run = default_run,
  tcgetattr = default_tcgetattr,
  tcsetattr = default_tcsetattr,
  spawn = default_spawn,
  sleep = posix.sleep,
  ttyname = function(fd)
    local p = C.ttyname(fd)
    if p == nil then error("not a tty", 0) end
    return ffi.string(p)
  end,
  isatty = function(fd) return C.isatty(fd) == 1 end,
  tcgetpgrp = function(fd) return tonumber(C.tcgetpgrp(fd)) end,
  getpgrp = function() return tonumber(C.getpgrp()) end,
  getuid = posix.getuid,
  environ = posix.environ,
}

function M.query(...)
  local argv = { ... }
  local res = M.hooks.run(argv, { timeout = 3 })
  if res.timed_out then
    error({ kind = "TimeoutExpired", message = argv[1] .. " timed out" }, 0)
  end
  if res.code ~= 0 then
    error("command failed: " .. argv[1], 0)
  end
  if #res.stdout > 65536 then
    error("unexpectedly large session status", 0)
  end
  return res.stdout
end

function M.compositor_running(uid)
  local user = tostring(uid == nil and M.hooks.getuid() or uid)
  for _, name in ipairs(M.COMPOSITORS) do
    local res = M.hooks.run({ "/usr/bin/pgrep", "-u", user, "-x", name }, { timeout = 3 })
    if res.code == 0 then return true end
    if res.code ~= 1 then error("cannot inspect compositor " .. name, 0) end
  end
  return false
end

function M.path_endpoint(name, search_path)
  if not search_path or search_path == "" then return nil end
  for entry in (search_path .. ":"):gmatch("([^:]*):") do
    if entry:sub(1, 1) == "/" then
      local cand = entry .. "/" .. name
      if posix.is_file(cand) and C.access(cand, 1) == 0 then
        return cand
      end
    end
  end
  return nil
end

function M.resolve_endpoint(base, args, search_path)
  local target
  if not args or #args == 0 then
    target = M.DEFAULT_SESSION
  elseif #args == 1 and M.SESSION_ENDPOINTS[args[1]] then
    target = args[1]
  else
    error("expected no arguments or 'tam-pane'; use --help", 0)
  end
  local name = M.SESSION_ENDPOINTS[target]
  local sp = search_path
  if sp == nil then sp = M.hooks.environ().PATH or "" end
  local found = M.path_endpoint(name, sp)
  return found or (base .. "/" .. name)
end

-- The init system when there is no systemd user manager: "openrc", "runit" or
-- nil. elogind supplies loginctl and the seat on both. Merged-usr Gentoo keeps
-- OpenRC at /usr/bin/openrc (with /sbin -> usr/bin). This is the same test as
-- tam-pane-session in tam-twig. root is a prefix for tests.
function M.direct_init(root)
  root = root or ""
  if posix.is_dir(root .. "/run/systemd/system") then return nil end
  if posix.is_file(root .. "/sbin/openrc") or posix.is_file(root .. "/usr/bin/openrc") then return "openrc" end
  if posix.is_file(root .. "/usr/bin/runit") or posix.is_dir(root .. "/etc/runit") then return "runit" end
  return nil
end

local function units_active(units)
  if not json.is_array(units) then
    error("invalid graphical session status", 0)
  end
  for _, unit in ipairs(units) do
    if type(unit) ~= "table" or unit.active == nil then
      error("missing unit active state", 0)
    end
    if unit.active ~= "inactive" and unit.active ~= "failed" then
      return true
    end
  end
  return false
end

function M.session_environment(tty, uid, foreground, command, compositor_probe)
  command = command or M.query
  compositor_probe = compositor_probe or M.compositor_running
  if uid == 0 or type(tty) ~= "string" or not tty:match("^/dev/tty[1-9]%d*$") or not foreground then
    error("run tam-desktop as your user from a foreground text console", 0)
  end
  local fields = { "Active", "Remote", "Type", "Class", "User", "VTNr", "Seat", "Id" }
  local args = { "/usr/bin/loginctl", "show-session", "self", "--no-pager" }
  for _, f in ipairs(fields) do args[#args + 1] = "--property=" .. f end
  local output = command(table.unpack(args))
  local session = {}
  for line in (output .. "\n"):gmatch("(.-)\r?\n") do
    local k, v = line:match("^([^=]+)=(.*)$")
    if k then session[k] = v end
  end
  if session.Active ~= "yes" or session.Remote ~= "no"
      or session.Type ~= "tty"
      or (session.Class ~= "user" and session.Class ~= "user-early")
      or session.User ~= tostring(uid)
      or session.VTNr ~= tty:sub(9)
      or not session.Seat or session.Seat == ""
      or not session.Id or session.Id == "" then
    error("a local, active text login on this console is required", 0)
  end
  local busy = false
  if not M.direct_init() then
    local raw_units = command(
      "/usr/bin/systemctl", "--user", "list-units", "--all", "--no-pager", "--output=json",
      "graphical-session*.target", "wayland-session*.target", "wayland-wm@*.service", "tam-pane-session.*")
    busy = units_active(json.decode(raw_units))
  end
  if busy or compositor_probe(uid) then
    error("a graphical session is active or still stopping; use its console or wait for it to exit", 0)
  end
  return {
    XDG_SESSION_ID = session.Id,
    XDG_SEAT = session.Seat,
    XDG_VTNR = session.VTNr,
    XDG_SESSION_TYPE = "tty",
  }
end

function M.desktop_busy()
  if M.direct_init() then return M.compositor_running() end
  local raw = M.query(
    "/usr/bin/systemctl", "--user", "list-units", "--all", "--no-pager", "--output=json",
    "graphical-session*.target", "wayland-session*.target", "wayland-wm@*.service", "tam-pane-session.*")
  local units = json.decode(raw)
  return units_active(units) or M.compositor_running()
end

function M.guarded_session(endpoint, env, probe)
  probe = probe or M.desktop_busy
  local original = M.hooks.tcgetattr(0)
  local guarded = ffi.new("struct console_termios")
  ffi.copy(guarded, original, ffi.sizeof(original))
  guarded.c_iflag = bit.band(guarded.c_iflag, bit.bnot(IXON))
  guarded.c_lflag = bit.band(guarded.c_lflag, bit.bnot(bit.bor(ISIG, ECHO, ECHONL)))

  local prev_ign = {}
  local mask = ffi.new("struct console_sigset")
  local old_mask = ffi.new("struct console_sigset")
  C.sigemptyset(mask)
  C.sigaddset(mask, SIGINT)
  C.sigaddset(mask, SIGTERM)
  C.sigaddset(mask, SIGHUP)
  local sfd = -1
  local mask_set = false

  local ok, result = pcall(function()
    for _, sig in ipairs({ SIGTSTP, SIGTTIN, SIGTTOU }) do
      prev_ign[sig] = C.signal(sig, SIG_IGN)
    end
    if C.sigprocmask(SIG_BLOCK, mask, old_mask) == 0 then
      mask_set = true
      sfd = C.signalfd(-1, mask, bit.bor(SFD_NONBLOCK, SFD_CLOEXEC))
    end
    M.hooks.tcsetattr(0, TCSAFLUSH, guarded)
    io.stdout:write("Tamlinux: this console is held until the desktop exits; use another console for text work.\n")
    io.stdout:flush()

    local child = M.hooks.spawn(endpoint, env, mask_set and old_mask or nil)
    local interrupted = nil
    local sinfo = ffi.new("struct console_sfd_info")

    local function read_signal()
      if sfd < 0 then return nil end
      local n = tonumber(C.read(sfd, sinfo, ffi.sizeof(sinfo)))
      if n == ffi.sizeof(sinfo) then return tonumber(sinfo.ssi_signo) end
      return nil
    end

    while true do
      local sig = read_signal()
      if sig then
        interrupted = sig
        break
      end
      if child:poll() ~= nil then break end
      M.hooks.sleep(0.01)
    end

    if interrupted then
      pcall(function() child:terminate() end)
      if not M.direct_init() then
        local stop_ok, stop_res = pcall(M.hooks.run,
          { "/usr/bin/systemctl", "--user", "stop", "tam-pane-session.target", "tam-pane-session.scope" },
          { timeout = 10 })
        if not stop_ok or (type(stop_res) == "table" and stop_res.code ~= 0) then
          io.stderr:write("tam-desktop: shutdown request failed\n")
        end
      end
      child:wait()
    end

    local announced = false
    while true do
      local pok, busy = pcall(probe)
      if pok and not busy then break end
      if not announced then
        io.stderr:write("tam-desktop: waiting for graphics to stop before releasing this console; use another text console for recovery.\n")
        io.stderr:flush()
        announced = true
      end
      M.hooks.sleep(1)
    end

    if interrupted then return 128 + interrupted end
    local rc = child.returncode or 0
    return rc >= 0 and rc or (128 - rc)
  end)

  pcall(M.hooks.tcsetattr, 0, TCSAFLUSH, original)
  if sfd >= 0 then C.close(sfd) end
  if mask_set then C.sigprocmask(SIG_SETMASK, old_mask, nil) end
  for sig, prev in pairs(prev_ign) do C.signal(sig, prev) end
  if not ok then error(result, 0) end
  return result
end

local function parse_report_fd(env)
  return parse_fd_env(env, "TAM_BALM_REPORT_FD")
end

local function set_report_cloexec(env)
  set_fd_cloexec(parse_report_fd(env), true)
  set_fd_cloexec(parse_fd_env(env, "TAM_BALM_LINK_FD"), true)
end

function M.report_error(msg, env)
  local fd = parse_report_fd(env or M.hooks.environ())
  if not fd then return false end
  local line = tostring(msg):gsub("[\r\n]+", " ") .. "\n"
  local ptr = ffi.cast("const char *", line)
  local off, len = 0, #line
  local prev = C.signal(SIGPIPE, SIG_IGN)
  local ok = true
  while off < len do
    local n = tonumber(C.write(fd, ptr + off, len - off))
    if n > 0 then
      off = off + n
    elseif n < 0 and ffi.errno() == posix.EINTR then
      -- retry
    else
      ok = false
      break
    end
  end
  C.signal(SIGPIPE, prev)
  return ok
end

function M.ask_balm(sock_path)
  if type(sock_path) ~= "string" or sock_path == "" then
    error("tam-balm socket path is empty", 0)
  end
  if #sock_path >= 108 then
    error("tam-balm socket path is too long: " .. sock_path, 0)
  end
  local fd = C.socket(AF_UNIX, bit.bor(SOCK_STREAM, SOCK_CLOEXEC), 0)
  if fd < 0 then
    error("cannot open tam-balm socket: " .. posix.strerror(), 0)
  end
  local addr = ffi.new("struct console_sockaddr_un")
  addr.sun_family = AF_UNIX
  ffi.copy(addr.sun_path, sock_path, #sock_path)
  if C.connect(fd, addr, ffi.sizeof(addr)) ~= 0 then
    local err = ffi.errno()
    C.close(fd)
    error("cannot connect to tam-balm (" .. sock_path .. "): " .. posix.strerror(err), 0)
  end

  local req = "desktop\n"
  local rptr = ffi.cast("const char *", req)
  local off = 0
  while off < #req do
    local n = tonumber(C.send(fd, rptr + off, #req - off, MSG_NOSIGNAL))
    if n > 0 then
      off = off + n
    elseif n < 0 and ffi.errno() == posix.EINTR then
      -- retry
    else
      local err = ffi.errno()
      C.close(fd)
      if err == EPIPE or err == ECONNRESET then
        error("tam-balm closed the connection without answering", 0)
      end
      error("cannot send request to tam-balm: " .. posix.strerror(err), 0)
    end
  end

  local buf = ffi.new("char[4096]")
  local chunks = {}
  local total = 0
  while total < 4096 do
    local n = tonumber(C.read(fd, buf, 4096 - total))
    if n > 0 then
      local s = ffi.string(buf, n)
      chunks[#chunks + 1] = s
      total = total + n
      if s:find("\n", 1, true) then break end
    elseif n == 0 then
      break
    elseif ffi.errno() == posix.EINTR then
      -- retry
    else
      local err = ffi.errno()
      C.close(fd)
      if err == ECONNRESET then
        error("tam-balm closed the connection without answering", 0)
      end
      error("cannot read reply from tam-balm: " .. posix.strerror(err), 0)
    end
  end
  C.close(fd)

  if total == 0 then
    error("tam-balm closed the connection without answering", 0)
  end
  local raw = table.concat(chunks)
  local line = (raw:match("^(.-)\r?\n") or raw):gsub("\r$", "")
  if line == "ok" then return 0 end
  local reason = line:match("^error%s+(.+)$")
  if reason then error(reason, 0) end
  if line == "error" then error("tam-balm refused to start the desktop", 0) end
  if line == "" then error("tam-balm sent an empty reply", 0) end
  error("unexpected reply from tam-balm: " .. line, 0)
end

local function stdin_is_vt()
  if not M.hooks.isatty(0) then return false end
  local ok, tty = pcall(M.hooks.ttyname, 0)
  return ok and type(tty) == "string" and tty:match("^/dev/tty[1-9]%d*$") ~= nil
end

function M.main(argv)
  if #argv < 1 then error("installed desktop endpoint is missing", 0) end
  local rest = {}
  for i = 2, #argv do rest[#rest + 1] = argv[i] end
  if #rest == 1 and (rest[1] == "--help" or rest[1] == "-h") then
    print(M.USAGE)
    return 0
  end
  local endpoint = M.resolve_endpoint(argv[1], rest)
  local cur_env = M.hooks.environ()
  set_report_cloexec(cur_env)
  local balm_sock = cur_env.TAM_BALM_SOCKET
  if balm_sock and balm_sock ~= "" and not stdin_is_vt() then
    return M.ask_balm(balm_sock)
  end
  local tty = M.hooks.ttyname(0)
  if not (M.hooks.isatty(1) and M.hooks.ttyname(1) == tty and M.hooks.isatty(2) and M.hooks.ttyname(2) == tty) then
    error("run tam-desktop directly in the text console, without redirection", 0)
  end
  local ident = M.session_environment(tty, M.hooks.getuid(), M.hooks.tcgetpgrp(0) == M.hooks.getpgrp())
  if not posix.is_file(endpoint) or C.access(endpoint, 1) ~= 0 then
    error("install the Tamlinux desktop generation before starting graphics", 0)
  end
  local env = {}
  for k, v in pairs(cur_env) do env[k] = v end
  for _, key in ipairs({
    "DISPLAY", "WAYLAND_DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE", "SWAYSOCK",
    "TAM_PANE_SOCKET", "TAM_BALM_SOCKET", "TAM_BALM_REPORT_FD",
  }) do
    env[key] = nil
  end
  for k, v in pairs(ident) do env[k] = v end
  return M.guarded_session(endpoint, env)
end

if not pcall(debug.getlocal, 4, 1) then
  local ok, code = pcall(M.main, arg)
  if not ok then
    local msg = type(code) == "table" and code.message or tostring(code)
    M.report_error(msg)
    io.stderr:write("tam-desktop: " .. msg .. "\n")
    os.exit(1)
  end
  os.exit(code or 0)
end

return M
