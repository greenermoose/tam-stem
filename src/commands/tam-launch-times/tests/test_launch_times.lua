-- SPDX-License-Identifier: GPL-3.0-or-later
package.path = "../../../tests/lua/?.lua;../../../../libtam/lua/?.lua;"
  .. (os.getenv("HOME") or "") .. "/.local/share/tamlinux/lua/?.lua;"
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P = C.T, C.P
local suite = T.suite("tam-launch-times")

local function run(dir, ...)
  return P.run({ "./tam-launch-times", ... }, { env = { XDG_STATE_HOME = dir, TZ = "UTC" }, timeout = 5 })
end

suite.test("lists the slowest first, with the median of the last ten", function()
  T.with_tempdir(function(dir)
    T.eq(run(dir).code, 0)
    T.contains(run(dir).stdout, "No launches were measured yet")
    P.run({ "mkdir", dir .. "/tamlinux" })
    local lines = { "bad line", "900000\tchromium\tchromium\tchromium\tChromium\t0" }
    for i = 1, 10 do
      lines[#lines + 1] = ("%d\tchromium\tchromium\tchromium\tChromium\t%d"):format(8000 + i * 100, i * 60)
    end
    lines[#lines + 1] = "120\ttam-math\ttam-math\torg.tamlinux.math\tCalculator\t60"
    P.write(dir .. "/tamlinux/launch-times", table.concat(lines, "\n") .. "\n")
    T.eq(run(dir).stdout, table.concat({
      "PROGRAM      USUAL      LAST  LAUNCHES",
      "chromium    8.55 s    9.00 s        10",
      "tam-math    0.12 s    0.12 s         1", "" }, "\n"))
    local one = run(dir, "org.tamlinux.math")
    T.eq(one.stdout, "Calculator (tam-math), usually 0.12 s\n  1970-01-01 00:01  0.12 s\n")
    T.eq(run(dir, "nothing").code, 1)
    T.eq(run(dir, "--nothing").code, 2)
    T.contains(run(dir, "--help").stdout, "launch_message_after_ms")
  end)
end)

return suite
