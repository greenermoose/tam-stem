#!/usr/bin/env luajit
--- LuaJIT test runner: luajit tests/run.lua tests/test_foo.lua [...]
--- Prints "<name> ... ok|FAIL|skipped 'reason'" per test and a final
--- "OK (skipped=N)" / "FAILED (...)" summary (parsed by tests/check-all).
local script_path = debug.getinfo(1, "S").source:match("^@(.*)$")
local script_dir = script_path:match("^(.*)/[^/]*$")
local tests_dir = script_dir:match("^(.*)/[^/]*$") and script_dir or "tests"
-- script is tests/run.lua: tests_dir == <root>/tests, root == parent of tests
local root = script_dir:match("^(.*)/[^/]*$") or "."
package.path = script_dir .. "/lua/?.lua;" .. package.path

local H = require("harness")
-- Absolute repo root: relative roots break symlinks created by tests.
do
  local p = io.popen("cd " .. H.q(root) .. " && pwd")
  local abs = p:read("*l")
  p:close()
  H.ROOT = abs or root
end

local files = {}
for _, a in ipairs(arg) do
  if a ~= "-v" then files[#files + 1] = a end
end
if #files == 0 then
  io.stderr:write("usage: luajit tests/run.lua tests/test_*.lua\n")
  os.exit(2)
end

local ran, failed, skipped = 0, 0, 0
local failures = {}

for _, file in ipairs(files) do
  local chunk, load_err = loadfile(file)
  if not chunk then
    ran = ran + 1
    failed = failed + 1
    failures[#failures + 1] = file .. ": load error: " .. tostring(load_err)
    print(file .. " ... FAIL: " .. tostring(load_err))
  else
    local before = H.take_suites()
    local ok, err = pcall(chunk)
    if not ok then
      if type(err) == "table" and err.__skip then
        skipped = skipped + 1
        print(file .. " ... skipped '" .. err.reason .. "'")
      else
        ran = ran + 1
        failed = failed + 1
        failures[#failures + 1] = file .. ": " .. tostring(err)
        print(file .. " ... FAIL: " .. tostring(err))
      end
    else
      for _, suite in ipairs(H.take_suites()) do
        for _, t in ipairs(suite.tests) do
          ran = ran + 1
          local tok, terr = pcall(t.fn)
          if tok then
            print(suite.name .. "." .. t.name .. " ... ok")
          elseif type(terr) == "table" and terr.__skip then
            skipped = skipped + 1
            print(suite.name .. "." .. t.name .. " ... skipped '" .. terr.reason .. "'")
          else
            failed = failed + 1
            local msg = tostring(terr)
            failures[#failures + 1] = suite.name .. "." .. t.name .. ": " .. msg
            print(suite.name .. "." .. t.name .. " ... FAIL")
            for _, line in ipairs(H.splitlines(msg)) do print("  " .. line) end
          end
        end
      end
    end
  end
  H.cleanup_tmpdirs()
end

if failed == 0 then
  if skipped > 0 then
    print(string.format("OK (skipped=%d)", skipped))
  else
    print("OK")
  end
else
  print(string.format("FAILED (failures=%d, skipped=%d)", failed, skipped))
  print(string.format("Ran %d tests", ran))
end
os.exit(failed == 0 and 0 or 1)
