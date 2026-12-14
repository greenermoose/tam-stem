-- Exercise browser profile refresh without starting closed browsers.
-- Ported from test_refresh.py.

local ffi = require("ffi")
local test = require("tam_test")

local function script_dir()
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  ffi.cdef[[
    char *realpath(const char *path, char *resolved_path);
    void free(void *ptr);
    int gethostname(char *name, unsigned long len);
    int getpid(void);
    struct sockaddr_un { unsigned short sun_family; char sun_path[108]; };
    int socket(int domain, int type, int protocol);
    int bind(int sockfd, const struct sockaddr_un *addr, unsigned int addrlen);
    int close(int fd);
  ]]
  local r = ffi.C.realpath(src, nil)
  local resolved = r ~= nil and ffi.string(r) or src
  if r ~= nil then ffi.C.free(r) end
  return resolved:match("^(.*)/[^/]+$") or "."
end

local TESTS_DIR = script_dir()
local CMD_DIR = TESTS_DIR:match("^(.*)/[^/]+$")
local HOME = os.getenv("HOME") or ""
package.path = CMD_DIR .. "/../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local P = require("tam.posix")

local REFRESH_PATH = CMD_DIR .. "/refresh.lua"
local function load_refresh()
  local src = assert(P.read_file(REFRESH_PATH))
  src = src:gsub("^#![^\n]*\n", "\n")
  local chunk, err = loadstring(src, "@" .. REFRESH_PATH)
  assert(chunk, err)
  return chunk("__tam_browser_refresh_module__")
end

local m = load_refresh()

local function hostname()
  local buf = ffi.new("char[256]")
  assert(ffi.C.gethostname(buf, 255) == 0)
  buf[255] = 0
  return ffi.string(buf)
end

local function monotonic()
  local ts = ffi.new("struct timespec")
  ffi.C.clock_gettime(1, ts)
  return tonumber(ts.tv_sec) + tonumber(ts.tv_nsec) * 1e-9
end

local function with_fx(fn)
  local root = assert(P.mkdtemp("browser-refresh-"))
  local profile = root .. "/profile"; P.makedirs(profile)
  local command = root .. "/browser"
  local log = root .. "/invoked"
  assert(P.write_file(command, '#!/bin/sh\nprintf "%s\\n" "$@" > ' .. log .. "\n"))
  P.chmod(command, tonumber("755", 8))

  local sock_fd = nil
  local fx = {
    root = root,
    profile = profile,
    command = command,
    log = log,
    lock = profile .. "/SingletonLock",
  }

  function fx.live_profile()
    assert(P.symlink(hostname() .. "-" .. tostring(ffi.C.getpid()), fx.lock))
    sock_fd = ffi.C.socket(1, 1, 0) -- AF_UNIX, SOCK_STREAM
    assert(sock_fd >= 0)
    local addr = ffi.new("struct sockaddr_un")
    addr.sun_family = 1
    local sock_path = profile .. "/SingletonSocket"
    assert(#sock_path < 107)
    ffi.copy(addr.sun_path, sock_path)
    assert(ffi.C.bind(sock_fd, addr, ffi.sizeof(addr)) == 0, "bind failed: " .. P.strerror())
  end

  local ok, err = pcall(fn, fx)
  if sock_fd and sock_fd >= 0 then ffi.C.close(sock_fd) end
  P.rmtree(root)
  if not ok then error(err, 0) end
end

local suite = test.suite("tam-theme-set-browser-refresh")

suite.test("closed browser is never started", function()
  with_fx(function(fx)
    assert(m.refresh(fx.command, fx.profile) == "not-running")
    assert(not P.exists(fx.log))
  end)
end)

suite.test("existing default profile receives refresh arguments", function()
  with_fx(function(fx)
    fx.live_profile()
    assert(m.refresh(fx.command, fx.profile) == "refreshed")
    assert(P.read_file(fx.log) == "--refresh-platform-policy\n--no-startup-window\n")
  end)
end)

suite.test("stale or remote lock is not a running profile", function()
  with_fx(function(fx)
    fx.live_profile()
    for _, val in ipairs({ "remote-host-2", hostname() .. "-999999999", hostname() .. "-0" }) do
      P.unlink(fx.lock)
      assert(P.symlink(val, fx.lock))
      assert(m.refresh(fx.command, fx.profile) == "not-running")
    end
    assert(not P.exists(fx.log))
  end)
end)

suite.test("hung invocation is bounded and existing process survives", function()
  with_fx(function(fx)
    fx.live_profile()
    assert(P.write_file(fx.command, "#!/bin/sh\nexec sleep 60\n"))
    P.chmod(fx.command, tonumber("755", 8))
    local start = monotonic()
    assert(m.refresh(fx.command, fx.profile, 0.1) == "timeout")
    assert(monotonic() - start < 3)
    assert(m.running_profile(fx.profile))
  end)
end)

suite.test("missing socket does not start a browser", function()
  with_fx(function(fx)
    assert(P.symlink(hostname() .. "-" .. tostring(ffi.C.getpid()), fx.lock))
    assert(m.refresh(fx.command, fx.profile) == "not-running")
    assert(not P.exists(fx.log))
  end)
end)

return suite
