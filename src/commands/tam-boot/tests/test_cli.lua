package.path = "../../../tests/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local suite = T.suite("tam-boot CLI")
local id = "da1124bec34949f28d123f0baa0e224c"

local function fixture(...)
  return C.checked({ "./build/tam-boot", ... }, { env = {
    TAM_BOOT_LIST_FILE = "tests/fixtures/boots_list.txt",
    TAM_BOOT_JOURNAL_FILE = "tests/fixtures/journal_export_boot0.txt",
  } })
end

suite.test("help", function()
  local output = C.checked({ "./build/tam-boot", "--help" })
  T.contains(output, "tam-boot")
  T.contains(output, "list")
end)

suite.test("version aliases", function()
  for _, flag in ipairs({ "--version", "-v" }) do
    T.eq(C.checked({ "./build/tam-boot", flag }):match("^%s*(.-)%s*$"), "0.1.4")
  end
end)

suite.test("human-readable explanation", function()
  local output = fixture()
  for _, text in ipairs({ "Boot da1124be", "waiting for you (disk passphrase)", "Machine time to text login:" }) do
    T.contains(output, text)
  end
end)

suite.test("JSON explanation", function()
  local doc = H.json_decode(fixture("--json"))
  T.eq(doc.schema, 1)
  T.eq(doc.boot_id, id)
  H.almost_eq(doc.totals.firmware_s, 9.98, 2)
  H.almost_eq(doc.breakdown.passphrase_wait_s, 8.16, 1)
  T.ok(doc.breakdown.has_passphrase_wait)
end)

suite.test("human-readable list", function()
  local output = fixture("list")
  T.contains(output, "Boots in journal:")
  T.contains(output, id)
end)

suite.test("JSON list", function()
  local doc = H.json_decode(fixture("list", "--json"))
  T.eq(doc.schema, 1)
  H.greater_eq(#doc.boots, 1)
  T.eq(doc.boots[#doc.boots].boot_id, id)
end)

suite.test("passphrase messages are excluded and slow steps sorted", function()
  T.with_tempdir(function(dir)
    local path = dir .. "/journal.txt"
    local records = {}
    for _, item in ipairs({
      { 1000000, "usb 1-1: new high-speed USB device" },
      { 1500000, "amdgpu: DMUB initialized" },
      { 4000000, "Key type encrypted registered" },
      { 5000000, "clocksource: Watchdog remote CPU 11 read timed out" },
      { 11000000, "PM: Image not found (code -22)" },
      { 11800000, "BTRFS: device scanned" },
    }) do
      records[#records + 1] = ("_BOOT_ID=11111111222222223333333344444444\n_SOURCE_MONOTONIC_TIMESTAMP=%d\nMESSAGE=%s\n")
        :format(item[1], item[2])
    end
    P.write(path, table.concat(records, "\n"))
    local doc = H.json_decode(C.checked({ "./build/tam-boot", "--json" }, { env = {
      TAM_BOOT_LIST_FILE = "tests/fixtures/boots_list.txt", TAM_BOOT_JOURNAL_FILE = path,
    } }))
    T.ok(doc.breakdown.has_passphrase_wait)
    H.almost_eq(doc.breakdown.passphrase_wait_s, 7.0, 2)
    local times = {}
    for _, step in ipairs(doc.slow_steps) do
      times[#times + 1] = math.floor(step.duration_s * 100 + 0.5) / 100
      T.not_contains(step.description, "Watchdog remote CPU")
      T.eq(step.description:sub(-1), '"')
    end
    T.eq(times, { 2.5, 0.8, 0.5 })
  end)
end)

return suite
