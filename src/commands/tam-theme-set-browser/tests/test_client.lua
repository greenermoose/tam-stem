-- Exercise client ordering with temporary stand-ins, never real privilege.
-- Ported from test_client.py.

local ffi = require("ffi")
local test = require("tam_test")

local function script_dir()
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  ffi.cdef[[ char *realpath(const char *path, char *resolved_path); void free(void *ptr); ]]
  local r = ffi.C.realpath(src, nil)
  local resolved = r ~= nil and ffi.string(r) or src
  if r ~= nil then ffi.C.free(r) end
  return resolved:match("^(.*)/[^/]+$") or "."
end

local TESTS_DIR = script_dir()
local CMD_DIR = TESTS_DIR:match("^(.*)/[^/]+$")
local HOME = os.getenv("HOME") or ""
package.path = CMD_DIR .. "/../../../../libtam/lua/?.lua;"
  .. (HOME ~= "" and (HOME .. "/.local/share/tamlinux/lua/?.lua;") or "")
  .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local P = require("tam.posix")
local SOURCE = CMD_DIR .. "/tam-theme-set-browser"

local function sh_quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function with_fx(fn)
  local root = assert(P.mkdtemp("browser-client-"))
  local bin_dir = root .. "/bin"; P.makedirs(bin_dir)
  local policy = root .. "/policy"
  assert(P.write_file(policy, '#!/bin/sh\nprintf "%s\\n" "$*" >> "$POLICY_LOG"\nexit "${CHECK_STATUS:-0}"\n'))
  P.chmod(policy, tonumber("755", 8))

  for _, pair in ipairs({
    { "chromium", "exit 0" },
    { "tam-pkexec", 'printf "%s\\n" "$*" >> "$PRIVILEGE_LOG"' },
  }) do
    local p = bin_dir .. "/" .. pair[1]
    assert(P.write_file(p, "#!/bin/sh\n" .. pair[2] .. "\n"))
    P.chmod(p, tonumber("755", 8))
  end

  assert(P.write_file(root .. "/refresh.lua",
    'local f = assert(io.open(os.getenv("REFRESH_LOG"), "wb")); f:write("refreshed"); f:close()\n'))

  local source = assert(P.read_file(SOURCE))
  local assignment = "adapter=/usr/lib/tamlinux/browser-policy-exec"
  local replaced, count = source:gsub(assignment:gsub("%-", "%%-"), "adapter=" .. sh_quote(policy))
  assert(count == 1, "expected 1 assignment occurrence, got " .. tostring(count))
  local client = root .. "/client"
  assert(P.write_file(client, replaced))
  P.chmod(client, tonumber("755", 8))

  local fx = {
    root = root,
    policy = policy,
    client = client,
    policy_log = root .. "/policy.log",
    privilege_log = root .. "/privilege.log",
    refresh_log = root .. "/refresh.log",
    env = {
      HOME = root .. "/home",
      XDG_STATE_HOME = root .. "/state",
      PATH = bin_dir .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
      POLICY_LOG = root .. "/policy.log",
      PRIVILEGE_LOG = root .. "/privilege.log",
      REFRESH_LOG = root .. "/refresh.log",
    },
  }

  local ok, err = pcall(fn, fx)
  P.rmtree(root)
  if not ok then error(err, 0) end
end

local suite = test.suite("tam-theme-set-browser-client")

suite.test("failed preflight does not request privilege or refresh", function()
  with_fx(function(fx)
    local env = {}
    for k, v in pairs(fx.env) do env[k] = v end
    env.CHECK_STATUS = "1"
    local r = P.run({ fx.client }, { env = env })
    assert(r.code ~= 0, "expected non-zero exit")
    assert(r.stderr:find("Browser policy preflight failed", 1, true), r.stderr)
    assert(P.read_file(fx.policy_log) == "--check\n")
    assert(not P.exists(fx.privilege_log))
    assert(not P.exists(fx.refresh_log))
  end)
end)

suite.test("successful preflight proceeds to privileged adapter and refresh", function()
  with_fx(function(fx)
    local r = P.run({ fx.client }, { env = fx.env })
    assert(r.code == 0, r.stderr)
    assert(P.read_file(fx.policy_log) == "--check\n")
    assert(P.read_file(fx.privilege_log) == fx.policy .. " 1c2027\n")
    assert(P.read_file(fx.refresh_log) == "refreshed")
  end)
end)

return suite
