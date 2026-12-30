#!/usr/bin/env lua5.5
-- Single-request Chromium native messaging endpoints. GPL-3.0-or-later.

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
    local home = os.getenv("HOME") or ""
    -- Installed: <prefix>/share/tamlinux/browser/native_host.lua -> ../lua/?.lua
    -- Checkout:  src/desktop/browser/native_host.lua             -> ../../../../libtam/lua/?.lua
    package.path = dir .. "/../lua/?.lua;" .. dir .. "/../../../../libtam/lua/?.lua;"
      .. (home ~= "" and (home .. "/.local/share/tamlinux/lua/?.lua;") or "")
      .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
  end
end

local json = require("tam.json")
local P = require("tam.posix")

pcall(ffi.cdef, "struct pollfd { int fd; short events; short revents; };")
pcall(ffi.cdef, "struct timespec { long tv_sec; long tv_nsec; };")
ffi.cdef[[
  int poll(struct pollfd *fds, unsigned long nfds, int timeout);
  int clock_gettime(int clk_id, struct timespec *tp);
  long read(int fd, void *buf, unsigned long count);
  long write(int fd, const void *buf, unsigned long count);
  int open(const char *pathname, int flags, ...);
  int dup2(int oldfd, int newfd);
  int close(int fd);
  int fork(void);
  int setsid(void);
  int execvp(const char *file, char *const argv[]);
  void _exit(int status);
]]

local POLLIN = 1
local CLOCK_MONOTONIC = 1

local ORIGINS = {
  copy = "chrome-extension://bgpiichlckmfanooecilcjemknkcpngb/",
  download = "chrome-extension://dedjgknigfeelejglamclffonmophnfl/",
}
local MAX_MESSAGE = 65536
local MAX_URL = 16384

local M = {
  ORIGINS = ORIGINS,
  MAX_MESSAGE = MAX_MESSAGE,
  MAX_URL = MAX_URL,
}

local function monotonic()
  local ts = ffi.new("struct timespec")
  ffi.C.clock_gettime(CLOCK_MONOTONIC, ts)
  return tonumber(ts.tv_sec) + tonumber(ts.tv_nsec) * 1e-9
end

local function read_exact(fd, size, deadline)
  local chunks = {}
  local got = 0
  local pfd = ffi.new("struct pollfd[1]")
  pfd[0].fd = fd
  pfd[0].events = POLLIN
  local buf = ffi.new("unsigned char[8192]")
  while got < size do
    local remaining = deadline - monotonic()
    if remaining <= 0 then error("Native request deadline expired") end
    local ms = math.max(1, math.floor(remaining * 1000))
    local rc = ffi.C.poll(pfd, 1, ms)
    if rc <= 0 then error("Native request deadline expired") end
    local want = math.min(8192, size - got)
    local n = tonumber(ffi.C.read(fd, buf, want))
    if n <= 0 then error("Truncated native request") end
    chunks[#chunks + 1] = ffi.string(buf, n)
    got = got + n
  end
  return table.concat(chunks)
end

function M.request(fd)
  fd = fd or 0
  local deadline = monotonic() + 5
  local hdr = read_exact(fd, 4, deadline)
  local b1, b2, b3, b4 = hdr:byte(1, 4)
  local size = b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
  if size <= 0 or size > MAX_MESSAGE then
    error("Native request exceeds bounds")
  end
  local raw = read_exact(fd, size, deadline)
  local value, err = json.decode(raw)
  if type(value) ~= "table" then error("Expected a URL request: " .. tostring(err)) end
  local count = 0
  for _ in pairs(value) do count = count + 1 end
  if count ~= 1 or value.url == nil then
    error("Expected a URL request")
  end
  local url = value.url
  if type(url) ~= "string" or url == "" or #url > MAX_URL then
    error("URL exceeds bounds")
  end
  for i = 1, #url do
    local b = url:byte(i)
    if b < 32 or b == 127 then
      error("URL contains control characters")
    end
  end
  return url
end

local function script_dir()
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  local r = src and ffi.C.realpath(src, nil) or nil
  local resolved = r ~= nil and ffi.string(r) or (src or ".")
  if r ~= nil then ffi.C.free(r) end
  return resolved:match("^(.*)/[^/]+$") or "."
end

function M.run_tool(argv, opts)
  return P.run(argv, { stdin = opts and opts.input or "", timeout = opts and opts.timeout or 8 })
end

function M.spawn_detached(argv)
  local pid = ffi.C.fork()
  if pid < 0 then error("fork failed") end
  if pid == 0 then
    ffi.C.setsid()
    local devnull = ffi.C.open("/dev/null", P.O_RDWR)
    if devnull >= 0 then
      ffi.C.dup2(devnull, 0)
      ffi.C.dup2(devnull, 1)
      ffi.C.dup2(devnull, 2)
      if devnull > 2 then ffi.C.close(devnull) end
    end
    local cargv = ffi.new("const char*[?]", #argv + 1)
    for i = 1, #argv do cargv[i - 1] = argv[i] end
    cargv[#argv] = nil
    ffi.C.execvp(argv[1], ffi.cast("char* const*", cargv))
    ffi.C._exit(127)
  end
  return pid
end

local function parse_http_url(url)
  local scheme, rest = url:match("^([A-Za-z][A-Za-z0-9+.-]*)://(.*)$")
  if not scheme then return nil end
  scheme = scheme:lower()
  if scheme ~= "http" and scheme ~= "https" then return nil end
  local authority = rest:match("^([^/?#]*)") or ""
  if authority == "" then return nil end
  if authority:find("@", 1, true) then return nil end
  local host
  if authority:sub(1, 1) == "[" then
    host = authority:match("^%[([^%]]+)%]")
  else
    host = authority:match("^([^:]+)")
  end
  if not host or host == "" then return nil end
  return scheme, host
end

function M.handle(action, url)
  if action == "copy" then
    local res = M.run_tool({ "tam-copy", "--type", "text/plain" }, { input = url, timeout = 8 })
    if res and res.code == 0 then
      pcall(M.run_tool, { "tam-notification-send", "-g", "󰅍", "URL copied to clipboard" }, { timeout = 8 })
    end
    return { copied = (res ~= nil and res.code == 0) }
  end
  local scheme, host = parse_http_url(url)
  if not scheme or not host then
    error("Download requires an HTTP(S) URL without credentials")
  end
  local worker = script_dir() .. "/download-worker"
  M.spawn_detached({ "bash", worker, "--download", url })
  return { accepted = true }
end

local function write_all(fd, data)
  local off = 0
  local total = #data
  local ptr = ffi.cast("const char*", data)
  while off < total do
    local n = tonumber(ffi.C.write(fd, ptr + off, total - off))
    if n <= 0 then error("write failed") end
    off = off + n
  end
end

local function main(argv)
  local action = argv[1] or ""
  if not ORIGINS[action] or #argv < 2 or argv[2] ~= ORIGINS[action] then
    io.stderr:write("Refused native messaging origin\n")
    os.exit(1)
  end
  local ok, reply = pcall(function()
    return M.handle(action, M.request(0))
  end)
  if not ok then
    io.stderr:write("native-host: " .. tostring(reply) .. "\n")
    reply = action == "copy" and { copied = false } or { accepted = false }
  end
  local payload = json.encode(reply, { compact = true })
  local n = #payload
  local hdr = string.char(
    bit.band(n, 0xff),
    bit.band(bit.rshift(n, 8), 0xff),
    bit.band(bit.rshift(n, 16), 0xff),
    bit.band(bit.rshift(n, 24), 0xff)
  )
  write_all(1, hdr .. payload)
end

if (... == "__tam_native_host_module__") then
  return M
end

main(arg)
