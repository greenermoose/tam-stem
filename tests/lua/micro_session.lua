#!/usr/bin/env lua5.5
-- Staged pty driver for interactive micro sessions.
-- Usage: lua -E micro_session.lua spec.json
-- spec: {"argv": [...], "env": {...}, "timeout": seconds,
--        "steps": [{"expect_b64": ..., "send_b64": ..., "clear": true}]}
-- Prints one JSON line: {"code": ..., "output_b64": ...}.

do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$") or ""
  local dir = src:match("^(.*)/[^/]+$") or "."
  local home = os.getenv("HOME") or ""
  package.cpath = dir .. "/../../../tam-moon/build/lua55/?.so;"
    .. (home ~= "" and (home .. "/.local/lib/lua/5.5/?.so;") or "")
    .. "/usr/lib/lua/5.5/?.so"
end

local bit = require("bit")
local ffi = require("ffi")

do
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
  local r = src and ffi.C.realpath(src, nil) or nil
  local resolved = r ~= nil and ffi.string(r) or (src or ".")
  if r ~= nil then ffi.C.free(r) end
  local dir = resolved:match("^(.*)/[^/]+$") or "."
  local home = os.getenv("HOME") or ""
  package.path = dir .. "/../../../libtam/lua/?.lua;"
    .. (home ~= "" and (home .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
end

local json = require("tam.json")
local P = require("tam.posix")

pcall(ffi.cdef, "struct pollfd { int fd; short events; short revents; };")
pcall(ffi.cdef, "struct timespec { long tv_sec; long tv_nsec; };")
pcall(ffi.cdef, "struct winsize { unsigned short ws_row; unsigned short ws_col; unsigned short ws_xpixel; unsigned short ws_ypixel; };")
ffi.cdef[[
  int posix_openpt(int flags);
  int grantpt(int fd);
  int unlockpt(int fd);
  char *ptsname(int fd);
  int open(const char *pathname, int flags, ...);
  int ioctl(int fd, unsigned long request, ...);
  int dup2(int oldfd, int newfd);
  int close(int fd);
  int fork(void);
  int setsid(void);
  int execvpe(const char *file, char *const argv[], char *const envp[]);
  void _exit(int status);
  int poll(struct pollfd *fds, unsigned long nfds, int timeout);
  long read(int fd, void *buf, unsigned long count);
  long write(int fd, const void *buf, unsigned long count);
  int waitpid(int pid, int *status, int options);
  int kill(int pid, int sig);
  int clock_gettime(int clk_id, struct timespec *tp);
  int nanosleep(const struct timespec *req, struct timespec *rem);
  extern char **environ;
]]

local TIOCSWINSZ = 0x5414
local TIOCSCTTY = 0x540E
local O_NOCTTY = 0x100
local WNOHANG = 1

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64_INV = {}
for i = 1, 64 do B64_INV[B64:byte(i)] = i - 1 end

local function b64encode(data)
  local out = {}
  local len = #data
  local i = 1
  while i <= len do
    local b1 = data:byte(i) or 0
    local b2 = data:byte(i + 1) or 0
    local b3 = data:byte(i + 2) or 0
    local n = b1 * 65536 + b2 * 256 + b3
    local c1 = math.floor(n / 262144) % 64 + 1
    local c2 = math.floor(n / 4096) % 64 + 1
    local c3 = math.floor(n / 64) % 64 + 1
    local c4 = n % 64 + 1
    if i + 1 > len then
      out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. "=="
    elseif i + 2 > len then
      out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. B64:sub(c3, c3) .. "="
    else
      out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. B64:sub(c3, c3) .. B64:sub(c4, c4)
    end
    i = i + 3
  end
  return table.concat(out)
end

local function b64decode(s)
  if s == "" then return "" end
  local out = {}
  local len = #s
  for i = 1, len, 4 do
    local a, b, c, d = s:byte(i, i + 3)
    local v1, v2 = B64_INV[a], B64_INV[b]
    local v3 = (c == 61) and 0 or B64_INV[c]
    local v4 = (d == 61) and 0 or B64_INV[d]
    local n = v1 * 262144 + v2 * 4096 + v3 * 64 + v4
    local o1 = math.floor(n / 65536) % 256
    local o2 = math.floor(n / 256) % 256
    local o3 = n % 256
    if c == 61 and d == 61 then out[#out + 1] = string.char(o1)
    elseif d == 61 then out[#out + 1] = string.char(o1, o2)
    else out[#out + 1] = string.char(o1, o2, o3) end
  end
  return table.concat(out)
end

local function monotonic()
  local ts = ffi.new("struct timespec")
  ffi.C.clock_gettime(1, ts)
  return tonumber(ts.tv_sec) + tonumber(ts.tv_nsec) * 1e-9
end

local function wait_timeout(pid, timeout)
  local dl = monotonic() + timeout
  local st = ffi.new("int[1]")
  local ts = ffi.new("struct timespec")
  ts.tv_sec = 0; ts.tv_nsec = 10000000
  while true do
    local r = ffi.C.waitpid(pid, st, WNOHANG)
    if r == pid then
      local s = st[0]
      if bit.band(s, 0x7f) ~= 0 then return -bit.band(s, 0x7f) end
      return bit.band(bit.rshift(s, 8), 0xff)
    elseif r < 0 then
      return -1
    end
    if monotonic() >= dl then return nil end
    ffi.C.nanosleep(ts, nil)
  end
end

local spec = assert(json.decode(assert(P.read_file(arg[1]))))
local env = {}
local e = ffi.C.environ
if e ~= nil then
  local i = 0
  while e[i] ~= nil do
    local s = ffi.string(e[i])
    local eq = s:find("=", 1, true)
    if eq then env[s:sub(1, eq - 1)] = s:sub(eq + 1) end
    i = i + 1
  end
end
for k, v in pairs(spec.env or {}) do env[k] = tostring(v) end

local master = ffi.C.posix_openpt(bit.bor(P.O_RDWR, O_NOCTTY))
assert(master >= 0, "posix_openpt failed")
assert(ffi.C.grantpt(master) == 0)
assert(ffi.C.unlockpt(master) == 0)
local slave_name = ffi.string(ffi.C.ptsname(master))
local slave = ffi.C.open(slave_name, bit.bor(P.O_RDWR, O_NOCTTY))
assert(slave >= 0, "open slave pty failed")

local ws = ffi.new("struct winsize")
ws.ws_row = 12; ws.ws_col = 60; ws.ws_xpixel = 0; ws.ws_ypixel = 0
ffi.C.ioctl(slave, TIOCSWINSZ, ws)

local pid = ffi.C.fork()
assert(pid >= 0)
if pid == 0 then
  ffi.C.close(master)
  ffi.C.setsid()
  ffi.C.ioctl(slave, TIOCSCTTY, ffi.cast("int", 0))
  ffi.C.dup2(slave, 0)
  ffi.C.dup2(slave, 1)
  ffi.C.dup2(slave, 2)
  if slave > 2 then ffi.C.close(slave) end
  local argv = spec.argv
  local cargv = ffi.new("const char*[?]", #argv + 1)
  for i = 1, #argv do cargv[i - 1] = argv[i] end
  cargv[#argv] = nil
  local env_list = {}
  for k, v in pairs(env) do env_list[#env_list + 1] = k .. "=" .. v end
  local cenv = ffi.new("const char*[?]", #env_list + 1)
  for i = 1, #env_list do cenv[i - 1] = env_list[i] end
  cenv[#env_list] = nil
  ffi.C.execvpe(argv[1], ffi.cast("char* const*", cargv), ffi.cast("char* const*", cenv))
  ffi.C._exit(127)
end
ffi.C.close(slave)

local steps = {}
for _, s in ipairs(spec.steps or {}) do
  steps[#steps + 1] = {
    expect = b64decode(s.expect_b64 or ""),
    send = b64decode(s.send_b64 or ""),
    clear = s.clear ~= false,
  }
end

local out = ""
local deadline = monotonic() + tonumber(spec.timeout or 10)
local pfd = ffi.new("struct pollfd[1]")
pfd[0].fd = master
pfd[0].events = 1
local rbuf = ffi.new("char[65536]")
local st = ffi.new("int[1]")
local exit_code = nil

while monotonic() < deadline do
  if #steps > 0 and out:find(steps[1].expect, 1, true) then
    local step = table.remove(steps, 1)
    if step.clear then out = "" end
    if #step.send > 0 then
      ffi.C.write(master, step.send, #step.send)
    end
  else
    local w = ffi.C.waitpid(pid, st, WNOHANG)
    if w == pid then
      local s = st[0]
      exit_code = bit.band(s, 0x7f) ~= 0 and -bit.band(s, 0x7f) or bit.band(bit.rshift(s, 8), 0xff)
      break
    end
    if ffi.C.poll(pfd, 1, 100) > 0 then
      local n = tonumber(ffi.C.read(master, rbuf, 65536))
      if n <= 0 then break end
      out = out .. ffi.string(rbuf, n)
    end
  end
end

if exit_code == nil then
  local w = ffi.C.waitpid(pid, st, WNOHANG)
  if w == pid then
    local s = st[0]
    exit_code = bit.band(s, 0x7f) ~= 0 and -bit.band(s, 0x7f) or bit.band(bit.rshift(s, 8), 0xff)
  else
    ffi.C.kill(pid, 15)
    exit_code = wait_timeout(pid, 2)
    if exit_code == nil then
      ffi.C.kill(pid, 9)
      exit_code = wait_timeout(pid, 2) or -9
    end
  end
end
ffi.C.close(master)

io.stdout:write(json.encode({ code = exit_code, output_b64 = b64encode(out) }) .. "\n")
