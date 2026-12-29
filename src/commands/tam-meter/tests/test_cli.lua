package.path = "../../../tests/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local S = T.suite("tam-meter CLI")
local bin = "./build/tam-meter"
local fixture = "tests/fixtures"
local reading = { "reading", "--settle", "0", "--minutes", "0.01", "--interval", "0.2", "--json" }

local function document(args, root)
  root = root or fixture
  local raw = C.checked({ bin, table.unpack(args) }, { env = {
    TAM_METER_SYSFS_ROOT = root .. "/sysfs", TAM_METER_PROC_ROOT = root .. "/procfs",
  } })
  return H.json_decode(raw), raw
end

local function system(dir, sysfs_class, fixtures)
  for name, fields in pairs(fixtures) do
    local path = dir .. "/sysfs/class/" .. sysfs_class .. "/" .. name
    C.checked({ "mkdir", "-p", path })
    for key, value in pairs(fields) do P.write(path .. "/" .. key, tostring(value) .. "\n") end
  end
  C.checked({ "mkdir", "-p", dir .. "/procfs" })
  P.write(dir .. "/procfs/stat", "cpu  100 0 50 800 10 0 0 0 0 0\nintr 1\nctxt 2\n")
  P.write(dir .. "/procfs/meminfo", "MemAvailable: 42000000 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n")
end

S.test("help lists the available commands", function()
  local output = C.checked({ bin, "--help" })
  for _, text in ipairs({ "tam-meter", "reading", "now", "top" }) do T.contains(output, text) end
end)

S.test("both version flags", function()
  for _, option in ipairs({ "--version", "-v" }) do
    T.eq(C.checked({ bin, option }):match("^%s*(.-)%s*$"), "0.1.4")
  end
end)

S.test("unknown command fails", function()
  local result = P.run({ bin, "bogus" })
  T.eq(result.code, 1)
  T.contains(result.stderr, "unknown command")
end)

S.test("current reading as JSON", function()
  local doc = document({ "now", "--json" })
  T.eq(doc.schema, 1)
  T.eq(doc.power_w, 4.12)
  T.eq(doc.temp_c, 38.5)
  H.not_nil(doc.cpu_busy_percent)
end)

S.test("quick sampled reading as JSON", function()
  local doc = document(reading)
  T.eq(doc.schema, 1)
  T.eq(doc.boot_id, "da1124be")
  H.almost_eq(doc.power.mean_w, 4.12, 2)
  H.not_nil(doc.busiest_processes)
end)

S.test("coretemp reading without a power sensor", function()
  T.with_tempdir(function(dir)
    system(dir, "hwmon", { hwmon0 = { name = "coretemp", temp1_input = 42000 } })
    local doc, raw = document(reading, dir)
    T.match(raw, '"power"%s*:%s*null')
    T.eq(doc.temperature.mean_c, 42)
  end)
end)

S.test("battery discharge reports power", function()
  T.with_tempdir(function(dir)
    system(dir, "power_supply", { BAT0 = { status = "Discharging", power_now = 6500000 } })
    T.eq(document({ "now", "--json" }, dir).power_w, 6.5)
  end)
end)

S.test("a reading ends with its window, not an interval later", function()
  local started = P.now()
  document({ "reading", "--settle", "0", "--minutes", "0.01", "--interval", "5", "--json" })
  H.less(P.now() - started, 4)
end)

S.test("live rates use the time that passed when a key ends the wait", function()
  local ffi = require("ffi")
  require("tam_test.pty") -- declares openpty, read and fcntl
  ffi.cdef[[long meter_test_write(int, const void *, unsigned long) __asm__("write");]]
  T.with_tempdir(function(dir)
    system(dir, "hwmon", {})
    local master, slave = ffi.new("int[1]"), ffi.new("int[1]")
    local size = ffi.new("struct tam_test_winsize", { 24, 100 })
    assert(ffi.C.tam_test_openpty(master, slave, nil, nil, size) == 0)
    assert(ffi.C.tam_test_pty_fcntl(master[0], 4, ffi.cast("int", 2048)) == 0)
    local h = P.spawn({ bin, "top", "--interval", "60" }, {
      terminal = { master = master[0], slave = slave[0] },
      env = { TAM_METER_SYSFS_ROOT = dir .. "/sysfs", TAM_METER_PROC_ROOT = dir .. "/procfs" },
    })
    ffi.C.close(slave[0])
    local seen, buffer = "", ffi.new("char[4096]")
    -- The rate in the frame that follows what has been seen.
    local function next_rate()
      local from, deadline = #seen + 1, P.now() + 5
      while P.now() < deadline do
        local n = tonumber(ffi.C.tam_test_pty_read(master[0], buffer, 4096))
        if n > 0 then seen = seen .. ffi.string(buffer, n) else P.sleep(0.01) end
        local rate = seen:match("Wakeups: \27%[1m(%d+)", from)
        if rate and seen:find("\27[J", from, true) then return tonumber(rate) end
      end
      error("no frame")
    end
    local ok, err = pcall(function()
      next_rate()
      P.sleep(0.3)
      P.write(dir .. "/procfs/stat", "cpu  100 0 50 800 10 0 0 0 0 0\nintr 60001\nctxt 2\n")
      ffi.C.meter_test_write(master[0], "+", 1)
      -- 60000 over well under a minute; over the interval it was 1008.
      H.greater_eq(next_rate(), 6000)
    end)
    ffi.C.meter_test_write(master[0], "q", 1)
    P.sleep(0.3)
    if h:poll() == nil then ffi.C.kill(h.pid, 15) end
    h:finish()
    ffi.C.close(master[0])
    if not ok then error(err, 0) end
  end)
end)

return S
