-- Real recovery processes/deadlines with link-time fake VT/session/DRM actions.
local HOME = os.getenv("HOME") or ""
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local ffi = require("ffi")
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local json = require("tam.json")
local posix = require("tam.posix")
local suite = T.suite("tam-monitor native_preview")

ffi.cdef[[
struct sockaddr_un {
    unsigned short sun_family;
    char sun_path[108];
};
int socket(int domain, int type, int protocol);
int bind(int sockfd, const struct sockaddr_un *addr, unsigned int addrlen);
int listen(int sockfd, int backlog);
int connect(int sockfd, const struct sockaddr_un *addr, unsigned int addrlen);
ssize_t send(int sockfd, const void *buf, size_t len, int flags);
ssize_t recv(int sockfd, void *buf, size_t len, int flags);
int getpgid(int pid);
int getsid(int pid);
]]

local AF_UNIX, SOCK_SEQPACKET = 1, 5
local SIGCONT, SIGSTOP, SIGTERM, SIGINT, SIGKILL = 18, 19, 15, 2, 9
local BIN = posix.realpath("./build/tam-monitor-preview-fixture")

local function unix_addr(path)
  local addr = ffi.new("struct sockaddr_un")
  addr.sun_family = AF_UNIX
  ffi.copy(addr.sun_path, path)
  return addr
end

local function with_fixture(fn)
  T.with_tempdir(function(tmp)
    local log = tmp .. "/actions"
    H.write(log, "")
    local procs = {}

    local function make_env(flags)
      local env = H.ambient_env()
      env.TAM_MONITOR_FIXTURE_LOG = log
      env.TAM_MONITOR_RUNTIME_DIR = tmp
      for k, v in pairs(flags or {}) do
        if k == "SHELL" or k == "TAM_MONITOR_SHELL" then
          env[k] = tostring(v)
        else
          env["TAM_MONITOR_FIXTURE_" .. k] = tostring(v)
        end
      end
      return env
    end

    local function spawn_mon(argv, flags)
      local h = P.spawn(argv, { env = make_env(flags), clear_env = true })
      procs[#procs + 1] = h
      return h
    end

    local function start(seconds, flags)
      return spawn_mon({ BIN, "preview", "--card", "1", "--keep", "DP-1",
        "--seconds", tostring(seconds or 1), "--json" }, flags)
    end

    local function actions()
      local out = {}
      for _, line in ipairs(H.splitlines(H.read(log))) do
        local a, pid = line:match("^(%S+)%s+(%S+)$")
        if a then out[#out + 1] = { a, tonumber(pid) } end
      end
      return out
    end

    local function action_names()
      local out = {}
      for _, pair in ipairs(actions()) do out[#out + 1] = pair[1] end
      return out
    end

    local function await_action(name)
      local deadline = P.now() + 3
      while P.now() < deadline do
        for _, pair in ipairs(actions()) do
          if pair[1] == name then return pair[2] end
        end
        P.sleep(0.01)
      end
      error("Missing " .. name .. ": " .. table.concat(action_names(), ", "), 2)
    end

    local function wait_finish(h, timeout)
      local deadline = P.now() + (timeout or 5)
      while h:poll() == nil and P.now() < deadline do P.sleep(0.01) end
      return h:finish()
    end

    local function finish(h, success, timeout)
      if success == nil then success = true end
      local res = wait_finish(h, timeout or 5)
      T.eq(res.code, success and 0 or 1, res.stderr)
      local data = json.decode(res.stdout)
      T.eq(data.ok, success)
      return data
    end

    local function has(list, item)
      for _, v in ipairs(list) do if v == item then return true end end
      return false
    end

    local function index_of(list, item)
      for i, v in ipairs(list) do if v == item then return i end end
      return nil
    end

    local function tail(list, n)
      local out = {}
      for i = math.max(1, #list - n + 1), #list do out[#out + 1] = list[i] end
      return out
    end

    local ok, err = pcall(fn, {
      tmp = tmp, log = log, make_env = make_env, spawn = spawn_mon, start = start,
      actions = actions, action_names = action_names, await_action = await_action,
      wait_finish = wait_finish, finish = finish, has = has, index_of = index_of, tail = tail,
    })
    for _, h in ipairs(procs) do
      if h:poll() == nil then
        ffi.C.kill(h.pid, SIGCONT)
        ffi.C.kill(h.pid, SIGTERM)
        wait_finish(h, 4)
      end
    end
    if not ok then error(err, 0) end
  end)
end

suite.test("console mapping failure never applies even with card", function()
  with_fixture(function(f)
    local env = f.make_env({ MAP_FAIL = "1" })
    for _, target in ipairs({ "DP-1", "card1-DP-1" }) do
      for _, mode in ipairs({ "keep", "blank" }) do
        local argv = mode == "keep"
          and { BIN, "keep", target, "--card", "1", "--seconds", "1", "--json" }
          or { BIN, "blank", "--monitor", target, "--card", "1", "--seconds", "1", "--json" }
        local p = P.run(argv, { env = env, clear_env = true, timeout = 5 })
        T.ok(p.code ~= 0, p.stdout)
        T.ok(not f.has(f.action_names(), "apply"))
      end
    end
  end)
end)

suite.test("silent client does not postpone deadline", function()
  with_fixture(function(f)
    local t0 = P.now()
    local p = f.spawn({ BIN, "keep", "DP-1", "--seconds", "1", "--json" })
    f.await_action("apply")
    local fd = ffi.C.socket(AF_UNIX, SOCK_SEQPACKET, 0)
    assert(fd >= 0)
    local addr = unix_addr(f.tmp .. "/vt2.sock")
    local ok, err = pcall(function()
      assert(ffi.C.connect(fd, addr, ffi.sizeof(addr)) == 0, posix.strerror())
      f.finish(p)
    end)
    ffi.C.close(fd)
    if not ok then error(err, 0) end
    H.less(P.now() - t0, 1.8)
    T.ok(f.has(f.action_names(), "restore"))
  end)
end)

suite.test("listener failure prevents apply and shell", function()
  with_fixture(function(f)
    local spath = f.tmp .. "/vt2.sock"
    local fd = ffi.C.socket(AF_UNIX, SOCK_SEQPACKET, 0)
    assert(fd >= 0)
    local addr = unix_addr(spath)
    local ok, err = pcall(function()
      assert(ffi.C.bind(fd, addr, ffi.sizeof(addr)) == 0, posix.strerror())
      assert(ffi.C.listen(fd, 1) == 0, posix.strerror())
      local p = P.run({ BIN, "keep", "DP-1", "--shell", "--json" },
        { env = f.make_env({ SHELL = "/bin/false" }), clear_env = true, timeout = 5 })
      T.ok(p.code ~= 0, p.stdout)
      T.ok(H.exists(spath))
      T.ok(not f.has(f.action_names(), "apply"))
    end)
    ffi.C.close(fd)
    if not ok then error(err, 0) end
  end)
end)

suite.test("deadline restores before release", function()
  with_fixture(function(f)
    local p = f.start()
    local worker = f.await_action("apply")
    T.ok(worker ~= p.pid)
    T.eq(tonumber(ffi.C.getpgid(worker)), worker)
    T.eq(tonumber(ffi.C.getsid(worker)), tonumber(ffi.C.getsid(p.pid)))
    f.finish(p)
    T.eq(f.action_names(), { "acquire", "capture", "apply", "restore", "free", "release" })
  end)
end)

suite.test("owner sigkill recovers independently", function()
  with_fixture(function(f)
    local p = f.start()
    f.await_action("apply")
    ffi.C.kill(p.pid, SIGKILL)
    f.wait_finish(p, 4)
    f.await_action("release")
    T.ok(f.has(f.action_names(), "restore"))
  end)
end)

suite.test("stopped owner cannot postpone recovery", function()
  with_fixture(function(f)
    local p = f.start()
    f.await_action("apply")
    ffi.C.kill(p.pid, SIGSTOP)
    f.await_action("release")
    ffi.C.kill(p.pid, SIGCONT)
    f.finish(p)
    T.ok(f.has(f.action_names(), "restore"))
  end)
end)

suite.test("guard sigkill is reported as failure", function()
  with_fixture(function(f)
    local p = f.start(3)
    ffi.C.kill(f.await_action("apply"), SIGKILL)
    f.finish(p, false)
    T.ok(not f.has(f.action_names(), "restore"))
  end)
end)

suite.test("stopped guard is resumed for recovery", function()
  with_fixture(function(f)
    local p = f.start()
    local worker = f.await_action("apply")
    ffi.C.kill(worker, SIGSTOP)
    local res = f.wait_finish(p, 15)
    T.eq(res.code, 0, res.stderr)
    T.eq(json.decode(res.stdout).ok, true)
    T.ok(f.has(f.action_names(), "restore"))
  end)
end)

suite.test("guard term restores", function()
  with_fixture(function(f)
    local p = f.start(3)
    ffi.C.kill(f.await_action("apply"), SIGTERM)
    f.finish(p)
    T.ok(f.has(f.action_names(), "restore"))
  end)
end)

suite.test("ui interrupt restores", function()
  with_fixture(function(f)
    local p = f.start(3)
    f.await_action("apply")
    ffi.C.kill(p.pid, SIGINT)
    f.finish(p)
    T.ok(f.has(f.action_names(), "restore"))
  end)
end)

suite.test("failed commit is compensated", function()
  with_fixture(function(f)
    f.finish(f.start(1, { COMMIT_FAIL = 1 }), false)
    T.eq(f.action_names(), { "acquire", "capture", "apply", "restore", "free", "release" })
  end)
end)

suite.test("denied acquisition never writes", function()
  with_fixture(function(f)
    f.finish(f.start(1, { DENIED = 1 }), false)
    T.eq(f.action_names(), { "acquire" })
  end)
end)

suite.test("failed capture releases without write", function()
  with_fixture(function(f)
    f.finish(f.start(1, { CAPTURE_FAIL = 1 }), false)
    T.eq(f.action_names(), { "acquire", "capture", "release" })
  end)
end)

suite.test("expiry during capture prevents apply", function()
  with_fixture(function(f)
    f.finish(f.start(1, { SLOW_CAPTURE = 1 }), false)
    T.ok(not f.has(f.action_names(), "apply"))
  end)
end)

suite.test("expiry during atomic preparation prevents apply", function()
  with_fixture(function(f)
    f.finish(f.start(1, { SLOW_TEST = 1 }), false)
    T.ok(not f.has(f.action_names(), "apply"))
  end)
end)

suite.test("failed restore is reported", function()
  with_fixture(function(f)
    f.finish(f.start(1, { RESTORE_FAIL = 1 }), false)
    T.ok(f.has(f.action_names(), "release"))
  end)
end)

suite.test("vt handoff restores then releases", function()
  with_fixture(function(f)
    f.finish(f.start(1, { PAUSE = 1 }))
    T.eq(f.tail(f.action_names(), 3), { "restore", "free", "release" })
  end)
end)

suite.test("hotplug ends selection with recovery", function()
  with_fixture(function(f)
    f.finish(f.start(1, { HOTPLUG = 1 }), false)
    T.eq(f.tail(f.action_names(), 3), { "restore", "free", "release" })
  end)
end)

suite.test("hotplug without surviving output reports loss and releases", function()
  with_fixture(function(f)
    local data = f.finish(f.start(1, { HOTPLUG = 1, NO_OUTPUT = 1 }), false)
    T.eq(data.code, 11)
    T.eq(f.tail(f.action_names(), 3), { "restore", "free", "release" })
  end)
end)

suite.test("hotplug failed restore releases", function()
  with_fixture(function(f)
    local data = f.finish(f.start(1, { HOTPLUG = 1, RESTORE_FAIL = 1 }), false)
    T.eq(data.code, 11)
    T.eq(f.tail(f.action_names(), 3), { "restore", "free", "release" })
  end)
end)

suite.test("revoke does not replay stale state", function()
  with_fixture(function(f)
    f.finish(f.start(1, { REVOKE = 1 }), false)
    T.eq(f.tail(f.action_names(), 2), { "free", "release" })
    T.ok(not f.has(f.action_names(), "restore"))
  end)
end)

suite.test("keep shell individual wake blank and restore", function()
  with_fixture(function(f)
    local script = f.tmp .. "/session.sh"
    H.write(script, "#!/bin/sh\nset -e\n"
      .. ('"%s" wake --monitor HDMI-A-1 --json\n'):format(BIN)
      .. ('"%s" blank --monitor HDMI-A-1 --json\n'):format(BIN)
      .. ('"%s" keep HDMI-A-1 --json\n'):format(BIN)
      .. ('"%s" wake --all --json\n'):format(BIN))
    H.chmod("755", script)
    H.chmod("700", f.tmp)
    local p = f.spawn({ BIN, "keep", "DP-1", "--shell" }, { VERBOSE = "1", TAM_MONITOR_SHELL = script })
    local res = f.wait_finish(p, 5)
    T.eq(res.code, 0, res.stderr)
    local acts = f.action_names()
    for _, need in ipairs({ "verify_cfb", "keep:DP-1", "wake:HDMI-A-1", "blank:HDMI-A-1", "keep:HDMI-A-1", "vt_wake" }) do
      T.ok(f.has(acts, need), need)
    end
    T.eq(f.tail(acts, 3), { "restore", "free", "release" })
    local consoles = {}
    for _, a in ipairs(acts) do if a:sub(1, 8) == "console:" then consoles[#consoles + 1] = a end end
    T.eq(consoles[1], "console:2560x1440")
    T.eq(acts[f.index_of(acts, "keep:DP-1") + 1], "console:2560x1440")
    T.eq(acts[f.index_of(acts, "keep:HDMI-A-1") + 1], "console:1920x1080")
    T.eq(acts[#acts - 3], "console:1920x1080")
  end)
end)

suite.test("keep fits console and restores it before kms", function()
  with_fixture(function(f)
    local p = P.run({ BIN, "keep", "DP-1", "--seconds", "1" },
      { env = f.make_env({ VERBOSE = "1" }), clear_env = true, timeout = 5 })
    T.eq(p.code, 0, p.stderr)
    T.not_contains(p.stderr, "keeps its size")
    local acts = f.action_names()
    local idx = f.index_of(acts, "keep:DP-1")
    local slice = {}
    for i = idx, #acts do slice[#slice + 1] = acts[i] end
    T.eq(slice, { "keep:DP-1", "console:2560x1440", "console:1920x1080", "restore", "free", "release" })
  end)
end)

suite.test("keep on the smaller monitor leaves the area", function()
  with_fixture(function(f)
    local p = P.run({ BIN, "keep", "HDMI-A-1", "--seconds", "1", "--json" },
      { env = f.make_env({ VERBOSE = "1" }), clear_env = true, timeout = 5 })
    T.eq(p.code, 0, p.stderr)
    local consoles = {}
    for _, a in ipairs(f.action_names()) do if a:sub(1, 8) == "console:" then consoles[#consoles + 1] = a end end
    T.eq(consoles, { "console:1920x1080", "console:1920x1080" })
  end)
end)

suite.test("keep without framebuffer access still keeps", function()
  with_fixture(function(f)
    local p = P.run({ BIN, "keep", "DP-1", "--seconds", "1" },
      { env = f.make_env({ VERBOSE = "1", FB_READONLY = "1" }), clear_env = true, timeout = 5 })
    T.eq(p.code, 0, p.stderr)
    T.contains(p.stderr, "the console keeps its size")
    local acts = f.action_names()
    T.ok(f.has(acts, "keep:DP-1"))
    for _, a in ipairs(acts) do T.ok(a:sub(1, 8) ~= "console:") end
    T.eq(f.tail(acts, 3), { "restore", "free", "release" })
    local p2 = P.run({ BIN, "keep", "DP-1", "--seconds", "1", "--json" },
      { env = f.make_env({ VERBOSE = "1", FB_READONLY = "1" }), clear_env = true, timeout = 5 })
    T.eq(p2.stderr, "")
    T.eq(json.decode(p2.stdout).ok, true)
  end)
end)

suite.test("preview never fits the console", function()
  with_fixture(function(f)
    f.finish(f.start(1, { VERBOSE = 1 }))
    for _, a in ipairs(f.action_names()) do T.ok(a:sub(1, 8) ~= "console:") end
  end)
end)

suite.test("supervisor toggle uses current detached state", function()
  with_fixture(function(f)
    local shell = f.tmp .. "/shell.sh"
    -- The session lasts until the test has sent its four messages.
    local done = f.tmp .. "/done"
    H.write(shell, ('#!/bin/sh\nread -r _ <"%s"\n'):format(done))
    T.eq(P.run({ "mkfifo", done }).code, 0)
    H.chmod("755", shell)
    local p = f.spawn({ BIN, "keep", "DP-1", "--shell", "--json" }, { VERBOSE = "1", TAM_MONITOR_SHELL = shell })
    f.await_action("keep:DP-1")
    local spath = f.tmp .. "/vt2.sock"
    local buf = ffi.new("char[512]")
    for _ = 1, 4 do
      local fd = ffi.C.socket(AF_UNIX, SOCK_SEQPACKET, 0)
      assert(fd >= 0)
      local addr = unix_addr(spath)
      local ok, err = pcall(function()
        assert(ffi.C.connect(fd, addr, ffi.sizeof(addr)) == 0, posix.strerror())
        local msg = "TOGGLE HDMI-A-1"
        assert(ffi.C.send(fd, msg, #msg, 0) == #msg)
        local n = tonumber(ffi.C.recv(fd, buf, 512, 0))
        T.ok(n > 0)
      end)
      ffi.C.close(fd)
      if not ok then error(err, 0) end
    end
    H.write(done, "\n")
    f.finish(p)
    local ops = {}
    for _, a in ipairs(f.action_names()) do
      if a == "wake:HDMI-A-1" or a == "blank:HDMI-A-1" then ops[#ops + 1] = a end
    end
    T.eq(ops, { "wake:HDMI-A-1", "blank:HDMI-A-1", "wake:HDMI-A-1", "blank:HDMI-A-1" })
  end)
end)

suite.test("uncertain interactive error ends session and restores", function()
  with_fixture(function(f)
    local shell = f.tmp .. "/shell.sh"
    H.write(shell, ('#!/bin/sh\n"%s" blank --monitor HDMI-A-1 --json >/dev/null\nexec sleep 20\n'):format(BIN))
    H.chmod("755", shell)
    local p = f.spawn({ BIN, "keep", "DP-1", "--shell", "--json" },
      { VERBOSE = "1", INTERACTIVE_UNCERTAIN = "1", TAM_MONITOR_SHELL = shell })
    f.finish(p, false)
    local acts = f.action_names()
    H.less(f.index_of(acts, "blank:HDMI-A-1"), f.index_of(acts, "restore"))
  end)
end)

suite.test("supervisor rejects wrong cards before mutation", function()
  with_fixture(function(f)
    local shell = f.tmp .. "/shell.sh"
    H.write(shell, "#!/bin/sh\nset -e\n"
      .. ('if "%s" keep HDMI-A-1 --card 63 --json >/dev/null; then exit 1; fi\n'):format(BIN)
      .. ('if "%s" blank --monitor HDMI-A-1 --monitor card2-DP-1 --json >/dev/null; then exit 1; fi\n'):format(BIN)
      .. ('if "%s" wake --monitor card2-HDMI-A-1 --json >/dev/null; then exit 1; fi\n'):format(BIN)
      .. ('"%s" wake --monitor HDMI-A-1 --json >/dev/null\n'):format(BIN))
    H.chmod("755", shell)
    local p = f.spawn({ BIN, "keep", "DP-1", "--shell", "--json" }, { VERBOSE = "1", TAM_MONITOR_SHELL = shell })
    f.finish(p)
    local acts = f.action_names()
    local applies = 0
    for _, a in ipairs(acts) do if a == "apply" then applies = applies + 1 end end
    T.eq(applies, 1)
    T.ok(f.has(acts, "wake:HDMI-A-1"))
  end)
end)

suite.test("keep cfb mismatch prevents write", function()
  with_fixture(function(f)
    H.chmod("700", f.tmp)
    local p = f.spawn({ BIN, "keep", "DP-1", "--seconds", "1", "--json" }, { CFB_FAIL = "1" })
    f.finish(p, false)
    local acts = f.action_names()
    T.ok(not f.has(acts, "apply"))
    T.eq(acts, { "acquire", "capture", "free", "release" })
  end)
end)

suite.test("targeted blank monitors restores on deadline", function()
  with_fixture(function(f)
    H.chmod("700", f.tmp)
    local p = f.spawn({ BIN, "blank", "--monitor", "HDMI-A-1", "--seconds", "1", "--json" }, { VERBOSE = "1" })
    f.finish(p, true)
    T.eq(f.action_names(), {
      "acquire", "capture", "verify_cfb", "apply", "blank:HDMI-A-1",
      "console:2560x1440", "console:1920x1080", "restore", "free", "release",
    })
  end)
end)

-- What a worker that was killed leaves behind: a socket no one listens on.
local function leave_socket(f)
  H.chmod("700", f.tmp)
  local fd = ffi.C.socket(AF_UNIX, SOCK_SEQPACKET, 0)
  assert(fd >= 0)
  local addr = unix_addr(f.tmp .. "/vt2.sock")
  assert(ffi.C.bind(fd, addr, ffi.sizeof(addr)) == 0, posix.strerror())
  assert(ffi.C.listen(fd, 1) == 0, posix.strerror())
  ffi.C.close(fd)
end

suite.test("a killed worker's socket does not stop the next session", function()
  with_fixture(function(f)
    leave_socket(f)
    f.finish(f.spawn({ BIN, "keep", "DP-1", "--seconds", "1", "--json" }))
    T.ok(f.has(f.action_names(), "apply"))
    T.ok(not H.exists(f.tmp .. "/vt2.sock"))
  end)
end)

suite.test("blank ignores a killed worker's socket", function()
  with_fixture(function(f)
    leave_socket(f)
    local p = f.spawn({ BIN, "blank", "--monitor", "HDMI-A-1", "--json" }, { VERBOSE = "1" })
    f.await_action("blank:HDMI-A-1")
    ffi.C.kill(p.pid, SIGINT)
    f.wait_finish(p, 5)
    T.ok(f.has(f.action_names(), "restore"))
  end)
end)

suite.test("a file in the socket's place is kept", function()
  with_fixture(function(f)
    H.chmod("700", f.tmp)
    H.write(f.tmp .. "/vt2.sock", "mine")
    f.finish(f.spawn({ BIN, "keep", "DP-1", "--seconds", "1", "--json" }), false)
    T.eq(H.read(f.tmp .. "/vt2.sock"), "mine")
    T.ok(not f.has(f.action_names(), "apply"))
  end)
end)

return suite
