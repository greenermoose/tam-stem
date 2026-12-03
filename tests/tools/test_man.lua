--- Check that installed manual pages format cleanly with groff.
local H = require("harness")

local ROOT = H.ROOT
local PAGE = os.getenv("TAM_MAN_PAGE") or "man/tam-journal.1"

local T = H.suite("test_tools_man")

T("man page formats without warnings", function()
  if not H.which("groff") then
    H.skip("groff is not installed; " .. PAGE .. " not formatted")
  end
  local r = H.run({ "groff", "-man", "-ww", "-z", PAGE })
  H.eq(r.out .. r.err, "", r.out .. r.err)
end)
