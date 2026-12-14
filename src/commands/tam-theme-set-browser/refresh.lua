#!/usr/bin/env luajit
-- Refresh existing default browser profiles without starting a closed browser.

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
    local home = os.getenv("HOME") or ""
    -- Installed: <prefix>/share/tamlinux/browser-refresh.lua   -> ./lua/?.lua
    -- Checkout:  src/commands/tam-theme-set-browser/refresh.lua -> ../../../../libtam/lua/?.lua
    package.path = dir .. "/lua/?.lua;" .. dir .. "/../../../../libtam/lua/?.lua;"
      .. (home ~= "" and (home .. "/.local/share/tamlinux/lua/?.lua;") or "")
      .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
  end
end

local P = require("tam.posix")

pcall(ffi.cdef, "struct timespec { long tv_sec; long tv_nsec; };")
ffi.cdef[[
  int gethostname(char *name, unsigned long len);
  unsigned int getuid(void);
  int fork(void);
  int setsid(void);
  int open(const char *pathname, int flags, ...);
  int dup2(int oldfd, int newfd);
  int close(int fd);
  int execvp(const char *file, char *const argv[]);
  void _exit(int status);
  int waitpid(int pid, int *status, int options);
  int kill(int pid, int sig);
  int clock_gettime(int clk_id, struct timespec *tp);
  int nanosleep(const struct timespec *req, struct timespec *rem);
]]

local WNOHANG = 1
local SIGTERM = 15
local SIGKILL = 9
local S_IFSOCK = tonumber("140000", 8)
local CLOCK_MONOTONIC = 1

local PROFILES = {
  chromium = "chromium",
  ["google-chrome-stable"] = "google-chrome",
  ["google-chrome"] = "google-chrome",
  ["microsoft-edge-stable"] = "microsoft-edge",
  brave = "BraveSoftware/Brave-Browser",
  ["brave-origin"] = "BraveSoftware/Brave-Browser",
}

local M = { PROFILES = PROFILES }

local function hostname()
  local buf = ffi.new("char[256]")
  if ffi.C.gethostname(buf, 255) ~= 0 then return "" end
  buf[255] = 0
  return ffi.string(buf)
end

local function monotonic()
  local ts = ffi.new("struct timespec")
  ffi.C.clock_gettime(CLOCK_MONOTONIC, ts)
  return tonumber(ts.tv_sec) + tonumber(ts.tv_nsec) * 1e-9
end

local function sleep_ms(ms)
  local ts = ffi.new("struct timespec")
  ts.tv_sec = math.floor(ms / 1000)
  ts.tv_nsec = (ms % 1000) * 1000000
  ffi.C.nanosleep(ts, nil)
end

function M.running_profile(profile)
  local lock = profile .. "/SingletonLock"
  local target = P.readlink(lock)
  if not target then return false end
  local host, pid_s = target:match("^(.*)%-([^%-]+)$")
  if not host or not pid_s then return false end
  if host ~= hostname() or not pid_s:match("^[0-9]+$") then return false end
  local pid = tonumber(pid_s)
  if not pid or pid <= 1 then return false end
  local uid = tonumber(ffi.C.getuid())
  local lst = P.lstat(lock)
  if not lst or lst.uid ~= uid then return false end
  local pst = P.stat("/proc/" .. pid_s)
  if not pst or pst.uid ~= uid then return false end
  local est = P.stat(profile .. "/SingletonSocket")
  if not est then return false end
  return bit.band(est.mode, P.S_IFMT) == S_IFSOCK and est.uid == uid
end

local function wait_timeout(pid, timeout)
  local deadline = monotonic() + timeout
  local status = ffi.new("int[1]")
  while true do
    local r = ffi.C.waitpid(pid, status, WNOHANG)
    if r == pid then
      local st = status[0]
      if bit.band(st, 0x7f) ~= 0 then return -bit.band(st, 0x7f) end
      return bit.band(bit.rshift(st, 8), 0xff)
    elseif r < 0 then
      return -1
    end
    if monotonic() >= deadline then return nil end
    sleep_ms(10)
  end
end

function M.refresh(command, profile, timeout)
  timeout = timeout or 5
  if not M.running_profile(profile) then
    return "not-running"
  end
  local pid = ffi.C.fork()
  if pid < 0 then error("fork failed") end
  if pid == 0 then
    ffi.C.setsid()
    local devnull = ffi.C.open("/dev/null", P.O_RDWR)
    if devnull >= 0 then
      ffi.C.dup2(devnull, 1)
      ffi.C.dup2(devnull, 2)
      if devnull > 2 then ffi.C.close(devnull) end
    end
    local argv = ffi.new("const char*[4]", { tostring(command), "--refresh-platform-policy", "--no-startup-window", nil })
    ffi.C.execvp(tostring(command), ffi.cast("char* const*", argv))
    ffi.C._exit(127)
  end
  local code = wait_timeout(pid, timeout)
  if code ~= nil then
    return code == 0 and "refreshed" or "failed"
  end
  ffi.C.kill(-pid, SIGTERM)
  if wait_timeout(pid, 1) == nil then
    ffi.C.kill(-pid, SIGKILL)
    wait_timeout(pid, 1)
  end
  return "timeout"
end

function M.main(argv)
  local config = os.getenv("XDG_CONFIG_HOME")
  if not config or config == "" then
    config = (os.getenv("HOME") or "") .. "/.config"
  end
  local failed = false
  for _, command in ipairs(argv) do
    if not PROFILES[command] then
      error("Unsupported browser refresh command")
    end
    local result = M.refresh(command, config .. "/" .. PROFILES[command])
    if result == "timeout" or result == "failed" then
      io.stderr:write(string.format("Browser policy stored; %s policy refresh %s.\n", command, result))
      failed = true
    end
  end
  return failed and 1 or 0
end

if (... == "__tam_browser_refresh_module__") then
  return M
end

os.exit(M.main(arg))
