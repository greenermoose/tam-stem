--- tam-file-select link and CLI contract checks (runs under tam-moon).
local H = require("harness")

local ROOT = H.ROOT
local BIN = os.getenv("TAM_FILE_SELECT_BIN")
  or (ROOT .. "/src/commands/tam-file-select/build/tam-file-select")

local T = H.suite("test_tools_file_select")

T("links libtam and libtam-portal statically", function()
  H.ok(H.run({ "test", "-x", BIN }).code == 0,
    "Binary " .. BIN .. " not found or not executable.")
  local ldd = H.run({ "ldd", BIN })
  H.eq(ldd.code, 0, ldd.err)
  H.not_contains(ldd.out, "libtam")
  local nm = H.run({ "nm", BIN })
  H.eq(nm.code, 0, nm.err)
  H.contains(nm.out, " T tam_portal_file_choose\n")
end)

T("rejects unknown options with exit code 2", function()
  for _, flag in ipairs({ "--bogus", "--help" }) do
    local r = H.run({ BIN, flag })
    H.eq(r.code, 2, flag)
    H.contains(r.err, "tam-file-select: unknown option " .. flag, flag)
  end
end)

T("rejects missing option argument", function()
  local r = H.run({ BIN, "--title" })
  H.eq(r.code, 2)
end)
