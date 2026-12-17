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
    T.eq(C.checked({ bin, option }):match("^%s*(.-)%s*$"), "0.1.3")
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

return S
