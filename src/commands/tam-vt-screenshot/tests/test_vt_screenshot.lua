package.path = "../../../tests/lua/?.lua;" .. package.path
local C = require("command_test")
local T, P = C.T, C.P
local S = T.suite("VT screenshot")

local function fixture(fn)
    T.with_tempdir(function(root)
        local bin, dev = root .. "/bin", root .. "/dev"
        C.checked({ "mkdir", "-p", bin, dev })
        P.write(root .. "/fb0", "fake-fb")
        P.write(bin .. "/tam-fb-png", [[#!/usr/bin/env lua5.5
io.write("PNG_BYTES_FROM_", table.concat(arg, " "))
]])
        P.write(bin .. "/stat", [[#!/usr/bin/env lua5.5
local path = assert(arg[3])
if path:match("/tty1$") then print("0") else print("1001") end
]])
        C.checked({ "chmod", "+x", bin .. "/tam-fb-png", bin .. "/stat" })
        local env = {
            PATH = bin .. ":" .. os.getenv("PATH"),
            TAMLINUX_VT_ACTIVE_PATH = root .. "/active",
            TAMLINUX_VT_DEV_DIR = dev,
            TAMLINUX_VT_FB_DEVICE = root .. "/fb0",
            TAMLINUX_VT_PASSWD_FILE = root .. "/passwd",
            TAMLINUX_VT_TEST_AS_CURRENT_USER = "1",
        }
        fn(root, env, function()
            return P.run({ "/usr/bin/bash", "./tam-vt-screenshot" },
                { env = env, clear_env = true, timeout = 5 })
        end)
    end)
end

S.test("saves a private PNG for the active VT owner", function()
    fixture(function(root, env, capture)
        local home = root .. "/home/alice"
        C.checked({ "mkdir", "-p", home })
        P.write(env.TAMLINUX_VT_DEV_DIR .. "/tty2", "")
        P.write(env.TAMLINUX_VT_ACTIVE_PATH, "tty2\n")
        P.write(env.TAMLINUX_VT_PASSWD_FILE, "alice:x:1001:1001:Alice:" .. home .. ":/bin/bash\n")
        local result = capture()
        T.eq(result.code, 0, result.stderr)
        T.contains(result.stdout, "Saved ")
        T.contains(result.stdout, " for alice")
        local files = C.checked({ "find", home .. "/Pictures", "-name", "vt-*-tty2.png", "-type", "f", "-print" })
        local path = files:match("^([^\n]+)\n$")
        T.ok(path, "expected exactly one screenshot")
        T.contains(P.read(path), "PNG_BYTES_FROM_")
        T.eq(C.checked({ "stat", "-c", "%a", path }), "600\n")
    end)
end)

S.test("root-owned VT falls back to a normal user when UID 1000 is absent", function()
    fixture(function(root, env, capture)
        -- Passwd entries must begin with /home/. This path still resolves
        -- inside the temporary fixture and never writes to a real home.
        local home = "/home/.." .. root .. "/home/bob"
        C.checked({ "mkdir", "-p", home })
        P.write(env.TAMLINUX_VT_DEV_DIR .. "/tty1", "")
        P.write(env.TAMLINUX_VT_ACTIVE_PATH, "tty1\n")
        P.write(env.TAMLINUX_VT_PASSWD_FILE,
            "root:x:0:0:root:/root:/bin/bash\nbob:x:1001:1001:Bob:" .. home .. ":/bin/bash\n")
        local result = capture()
        T.eq(result.code, 0, result.stderr)
        T.contains(result.stdout, " for bob")
    end)
end)

S.test("rejects an invalid active VT name", function()
    fixture(function(_, env, capture)
        P.write(env.TAMLINUX_VT_ACTIVE_PATH, "../tty1\n")
        local result = capture()
        T.ok(result.code ~= 0)
        T.contains(result.stderr, "invalid active VT")
    end)
end)

S.test("tam-fb-png encodes raw BGRX pixels to a valid PNG", function()
    T.with_tempdir(function(root)
        local raw = root .. "/fb.raw"
        -- 2x2 BGRX pixels (4 bytes each = 16 bytes)
        P.write(raw, "\255\0\0\0\0\255\0\0\0\0\255\0\255\255\255\0")
        local res = P.run({ "./build/tam-fb-png", "--raw", "2x2:32", raw }, { timeout = 5 })
        T.eq(res.code, 0, res.stderr)
        T.eq(res.stdout:sub(1, 8), "\137PNG\r\n\26\n", "expected PNG signature")
        T.ok(#res.stdout > 24, "expected non-empty PNG payload")
    end)
end)

S.test("rejects invalid geometry and short reads", function()
    local bin = "./build/tam-fb-png"
    for _, spec in ipairs({ "0x2:32", "16385x1:16", "1x1:32x" }) do
        T.eq(P.run({ bin, "--raw", spec, "/dev/null" }).code, 2)
    end
    T.eq(P.run({ bin, "--raw", "1x1:24", "/dev/null" }).code, 1)
end)

return S
