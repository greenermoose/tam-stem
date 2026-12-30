--- Detached journal launcher behavior without session access.
local H = require("harness")

local ROOT = H.ROOT
local BIN = os.getenv("TAM_JOURNAL_LAUNCHER_TEST_BIN")
  or (ROOT .. "/src/commands/tam-launch-journal/build/tam-launch-journal")

local T = H.suite("test_journal")

-- check-all runs desktop tests before per-command make checks. Build this one
-- launcher when testing a fresh checkout, using the normal
-- LIBTAM_PREFIX/pkg-config dependency contract.
if os.getenv("TAM_JOURNAL_LAUNCHER_TEST_BIN") == nil and not H.isfile(BIN) then
  local args = { "make", "-C", ROOT .. "/src/commands/tam-launch-journal", "all" }
  for _, key in ipairs({ "LIBTAM_PREFIX", "LIBTAM_LIBS" }) do
    local v = os.getenv(key)
    if v then args[#args + 1] = key .. "=" .. v end
  end
  local r = H.run(args, { timeout = 60 })
  if r.code ~= 0 then
    error("Cannot build journal launcher (libtam 0.6 required):\n" .. r.out .. r.err)
  end
end

T("launcher preserves argv and editor lifetime", function()
  local temp = H.tmpdir("journal-launch-")
  local bindir = temp .. "/commands with spaces"
  H.mkdirp(bindir)
  local journal = bindir .. "/tam-journal"
  H.write(journal, "#!/bin/sh\nexit 0\n")
  H.chmod("755", journal)
  local launcher = bindir .. "/tam-launch-tui"
  H.write(launcher, "#!/usr/bin/env lua5.5\n"
    .. "local ffi = require('ffi')\n"
    .. "ffi.cdef[[ int getpid(void); int getsid(int); struct ts { long s, n; }; int nanosleep(const struct ts *, struct ts *); ]]\n"
    .. "local args = {}\n"
    .. "for i = 1, #arg do args[i] = string.format('%q', arg[i]) end\n"
    .. "local f = assert(io.open(os.getenv('CAPTURE'), 'wb'))\n"
    .. "f:write(string.format('{\"args\":[%s],\"pid\":%d,\"session\":%d}', table.concat(args, ','), tonumber(ffi.C.getpid()), tonumber(ffi.C.getsid(0))))\n"
    .. "f:close()\n"
    .. "ffi.C.nanosleep(ffi.new('struct ts', { 20, 0 }), nil)\n")
  H.chmod("755", launcher)
  local record = temp .. "/record"
  -- Exact environment (no ambient inheritance) like the Python suite.
  local env = { PATH = "/usr/bin", HOME = temp, TAMLINUX_BIN = bindir, CAPTURE = record, LUA_CPATH_5_5 = os.getenv("LUA_CPATH_5_5") }
  local started = H.now()
  local r = H.run({ BIN, "add", "--date", "2026-11-03" }, { env = env, timeout = 4 })
  H.eq(r.code, 0, r.err)
  H.less(H.now() - started, 4)
  H.wait_for(function() return H.isfile(record) end, H.now() + 4)
  H.ok(H.isfile(record))
  local data = H.json_decode(H.read(record))
  H.eq(data.args, { "--app-id=org.tamlinux.journal", journal, "add", "--date", "2026-11-03" })
  H.eq(data.pid, data.session)
  H.eq(H.run({ "kill", "-0", tostring(data.pid) }).code, 0)
  H.run({ "kill", "-TERM", tostring(data.pid) })
end)

T("missing dependency fails", function()
  -- The launcher also looks in the packaged commands' folders, whatever the
  -- environment says. Where they exist it would start a real journal.
  for _, dir in ipairs({ "/usr/bin/tamlinux", "/usr/lib/tamlinux/current/bin", "/usr/local/bin", "/usr/bin" }) do
    H.skip_unless(not H.isfile(dir .. "/tam-journal"), "tam-journal is installed on this computer")
  end
  local home = H.tmpdir("journal-home")
  local env = { HOME = home, PATH = "/usr/bin", TAMLINUX_BIN = home }
  H.eq(H.run({ BIN, "add" }, { env = env, timeout = 3 }).code, 1)
end)

T("malicious arguments fail", function()
  local home = H.tmpdir("journal-home")
  local env = { HOME = home, PATH = "/usr/bin", TAMLINUX_BIN = home }
  for _, args in ipairs({
    { "add", "--date", "2026-11-11;echo x" }, { "unknown" }, { "add", "add" },
  }) do
    local argv = { BIN }
    for _, a in ipairs(args) do argv[#argv + 1] = a end
    local r = H.run(argv, { env = env, timeout = 3 })
    H.eq(r.code, 2, table.concat(args, " "))
  end
end)
