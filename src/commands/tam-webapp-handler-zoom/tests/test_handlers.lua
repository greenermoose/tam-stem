package.path = "../../../tests/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local S = T.suite("Zoom webapp handler")
local base = "https://app.zoom.us/wc/"

local function staged(fn)
  T.with_tempdir(function(prefix)
    C.checked({ "make", "install", "PREFIX=" .. prefix })
    local bin = prefix .. "/bin"
    local recorder = bin .. "/tam-launch-webapp"
    -- Resolve the current LuaJIT from the test interpreter, before narrowing PATH.
    local lua = H.which(os.getenv("LUA") or "lua5.5")
    T.ok(lua, "LuaJIT path missing")
    local helper_dir = C.checked({ "realpath", "../../../tests/lua" }):gsub("\n+$", "")
    local vendor = C.checked({ "realpath", "../../../tests/vendor" }):gsub("\n+$", "")
    local source = ("%q"):format(helper_dir .. "/?.lua;" .. vendor .. "/?.lua;" .. vendor .. "/?/init.lua;")
    P.write(recorder, "#!" .. lua .. "\npackage.path = " .. source .. ' .. package.path\n'
      .. 'print(require("harness").json_encode(arg and { table.unpack(arg) } or {}))\n')
    C.checked({ "chmod", "755", recorder })
    C.checked({ "ln", "-s", assert(H.which("sed")), bin .. "/sed" })
    fn(function(...)
      return H.json_decode(C.checked({ bin .. "/tam-webapp-handler-zoom", ... },
        { clear_env = true, env = { PATH = bin, LC_ALL = "C", LUA_CPATH_5_5 = os.getenv("LUA_CPATH_5_5") }, timeout = 10 }))
    end, prefix)
  end)
end

S.test("supported protocols and parameter order", function()
  staged(function(launch)
    for _, scheme in ipairs({ "zoommtg", "zoomus" }) do
      local url = scheme .. "://zoom.us/join?"
      T.eq(launch(url .. "confno=123456&pwd=a%2Bb&uname=Guest"), { base .. "join/123456?pwd=a%2Bb" })
      T.eq(launch(url .. "pwd=secret&confno=123456"), { base .. "join/123456?pwd=secret" })
      T.eq(launch(url .. "confno=123456"), { base .. "join/123456" })
    end
  end)
end)

S.test("missing or unrecognized protocols use the home page", function()
  staged(function(launch)
    for _, args in ipairs({ {}, { "https://zoom.us/join?confno=123" }, { "zoommtg://zoom.us/join" },
      { "zoomus://zoom.us/join?confno=&pwd=secret" } }) do
      T.eq(launch(table.unpack(args)), { base .. "home" })
    end
  end)
end)

S.test("protocol data stays a single literal argument", function()
  staged(function(launch, prefix)
    local sentinel = prefix .. "/must-not-exist"
    local payload = '$(touch ' .. sentinel .. '); "quoted" *'
    T.eq(launch("zoommtg://zoom.us/join?confno=123&pwd=" .. payload), { base .. "join/123?pwd=" .. payload })
    T.eq(P.run({ "test", "-e", sentinel }).code, 1)
  end)
end)

return S
