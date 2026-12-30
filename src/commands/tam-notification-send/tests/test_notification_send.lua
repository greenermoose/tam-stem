package.path = "../../../tests/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P, H = C.T, C.P, C.H
local S = T.suite("notification sender")

local function fixture(fn)
  T.with_tempdir(function(dir)
    local bin, prefix, log = dir .. "/bin", dir .. "/usr", dir .. "/bus.json"
    C.checked({ "mkdir", "-p", bin })
    local command = prefix .. "/bin/tam-notification-send"
    local previous = os.getenv("TAM_NOTIFICATION_SEND_TEST_SCRIPT")
    if previous and previous ~= "" then
      C.checked({ "mkdir", "-p", prefix .. "/bin" })
      C.checked({ "cp", "-p", previous, command })
    else
      C.checked({ "make", "install", "PREFIX=" .. prefix })
    end
    local here = C.checked({ "realpath", "../../../tests" }):gsub("\n+$", "")
    local modules = here .. "/lua/?.lua;" .. here .. "/vendor/?.lua;" .. here .. "/vendor/?/init.lua;"
    local interpreter = assert(H.which(os.getenv("LUA") or "lua5.5"))
    P.write(bin .. "/busctl", "#!" .. interpreter .. "\npackage.path = " .. ("%q"):format(modules)
      .. " .. package.path\n" .. [[
local H = require("harness")
H.write(assert(os.getenv("TEST_BUS_LOG")), H.json_encode({ table.unpack(arg) }))
print("u 42")
os.exit(tonumber(os.getenv("TEST_BUS_STATUS")) or 0)
]])
    C.checked({ "chmod", "755", bin .. "/busctl" })
    for _, tool in ipairs({ "jq", "readlink" }) do
      C.checked({ "ln", "-s", assert(H.which(tool), "notification tests need " .. tool), bin .. "/" .. tool })
    end
    local f = { root = dir, log = log }
    function f.send(args, status)
      return P.run({ command, table.unpack(args) }, { cwd = dir, clear_env = true, timeout = 10, env = {
        PATH = bin, HOME = dir .. "/home", XDG_RUNTIME_DIR = dir .. "/runtime",
        TEST_BUS_LOG = log, TEST_BUS_STATUS = status or "0",
        LUA_CPATH_5_5 = os.getenv("LUA_CPATH_5_5"),
      } })
    end
    function f.payload()
      local args = H.json_decode(P.read(log))
      local prefix = { "--user", "--", "call", "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
        "org.freedesktop.Notifications", "Notify", "susssasa{sv}i" }
      for i, value in ipairs(prefix) do T.eq(args[i], value) end
      T.eq(args[14], "0")
      local count = assert(tonumber(args[15]))
      T.eq(#args, 16 + count * 3)
      local hints = {}
      for i = 16, 15 + count * 3, 3 do
        hints[args[i]] = args[i + 1] == "y" and assert(tonumber(args[i + 2])) or args[i + 2]
      end
      return { app = args[9], id = tonumber(args[10]), icon = args[11], summary = args[12],
        body = args[13], hints = hints, expires = tonumber(args[#args]) }
    end
    fn(f)
  end)
end

local function sent(result)
  T.eq(result.code, 0, result.stderr)
  return result.stdout
end

S.test("default sender identity", function()
  fixture(function(f)
    sent(f.send({ "Theme changed" }))
    local payload = f.payload()
    T.eq(payload.app, "tamlinux-action")
    T.eq(payload.summary, "Theme changed")
  end)
end)

S.test("click argv stays literal and retains its argument boundaries", function()
  fixture(function(f)
    local argv = { "xdg-open", "file with spaces", "--", "line\nbreak",
      "$(touch NEVER)", "`touch NEVER`", "x; touch NEVER" }
    sent(f.send({ "-u", "critical", "-r", "7", "-t", "9000", "-g", "󰢌", "--image",
      "/tmp/image with spaces.png", "Saved", "Body", "--exec", table.unpack(argv) }))
    local payload = f.payload()
    T.eq(payload.id, 7)
    T.eq(payload.expires, 9000)
    T.eq(H.json_decode(payload.hints["tamlinux-exec-argv"]), argv)
    T.eq(payload.hints, { urgency = 2, ["image-path"] = "/tmp/image with spaces.png", ["tamlinux-glyph"] = "󰢌",
      ["tamlinux-exec-argv"] = payload.hints["tamlinux-exec-argv"] })
    T.eq(P.run({ "test", "-e", f.root .. "/NEVER" }).code, 1)
  end)
end)

S.test("headline and body cannot supply click hints", function()
  fixture(function(f)
    local headline = '--hint=string:tamlinux-exec-argv:["touch","NEVER"]'
    local body = "-50% off; $(touch NEVER)\n--exec"
    sent(f.send({ headline, body }))
    local payload = f.payload()
    T.eq(payload.summary, headline)
    T.eq(payload.body, body)
    T.eq(payload.hints, { urgency = 0 })
  end)
end)

S.test("literal exec headline is text", function()
  fixture(function(f)
    sent(f.send({ "--exec", "not a command" }))
    T.eq(f.payload().summary, "--exec")
  end)
end)

S.test("long options set icon, replacement and printed ID", function()
  fixture(function(f)
    local result = f.send({ "--app-name=Test application", "--urgency=normal", "--icon=utilities-terminal",
      "--replace-id=42", "--expire-time=-1", "-p", "Updated" })
    T.eq(sent(result), "42\n")
    local payload = f.payload()
    T.eq(payload.icon, "utilities-terminal")
    T.eq({ payload.id, payload.expires }, { 42, -1 })
  end)
end)

S.test("invalid options do not send", function()
  fixture(function(f)
    for _, args in ipairs({ {}, { "-u", "urgent", "title" }, { "-r", "-1", "title" },
      { "-t", "soon", "title" }, { "-g" }, { "title", "body", "--unknown" }, { "title", "--exec" },
      { "title", "--exec", "" }, { "title", "--exec", "touch NEVER" } }) do
      T.ok(f.send(args).code ~= 0, table.concat(args, " "))
      T.eq(P.run({ "test", "-e", f.log }).code, 1)
    end
  end)
end)

S.test("D-Bus errors propagate", function()
  fixture(function(f) T.eq(f.send({ "title" }, "9").code, 9) end)
end)

return S
