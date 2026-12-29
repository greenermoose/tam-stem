local H = require("harness")
local test = H.suite("test_c_size")

test("C sources and headers stay below 1000 lines", function()
  local files = H.run({ "git", "-C", H.ROOT, "ls-files", "-z", "*.c", "*.h" })
  H.eq(files.code, 0, files.err)
  local oversized = {}
  for path in files.out:gmatch("[^%z]+") do
    local lines = 0
    for _ in io.lines(H.ROOT .. "/" .. path) do lines = lines + 1 end
    if lines >= 1000 then oversized[#oversized + 1] = path .. " (" .. lines .. ")" end
  end
  H.eq(#oversized, 0, table.concat(oversized, ", "))
end)
