--- Exercise GNOME theme adapter failures without touching the user session.
local H = require("harness")

local ROOT = H.ROOT
local ADAPTER = ROOT .. "/src/commands/tam-theme-set-gnome/tam-theme-set-gnome"

local T = H.suite("test_gnome_theme")

local S
local function setup()
  local tmp = H.tmpdir("gnome-theme")
  S = {
    root = tmp,
    bin = tmp .. "/bin",
    log = tmp .. "/calls",
  }
  H.mkdirp(S.bin)
  S.env = H.full_env({
    HOME = tmp,
    XDG_STATE_HOME = tmp .. "/state",
    DBUS_SESSION_BUS_ADDRESS = "unix:path=/unused",
    TEST_LOG = S.log,
    PATH = S.bin .. ":" .. (os.getenv("PATH") or "/usr/bin"),
  })
  local function stub(name, body)
    H.write(S.bin .. "/" .. name, "#!/bin/sh\n" .. body .. "\n")
    H.chmod("755", S.bin .. "/" .. name)
  end
  S.stub = stub
  stub("tam-theme-color", 'if [ "${FAIL_COLOR:-}" = 1 ]; then exit 9; fi\nprintf "%s\\n" "${MODE:-dark}"')
  stub("gsettings", 'printf "%s\\n" "$*" >> "$TEST_LOG"\n'
    .. 'if [ "${FAIL_SETTING:-}" = "${3:-}" ]; then exit 5; fi')
end

local function run_adapter(extra)
  local env = H.full_env(S.env)
  if extra then for k, v in pairs(extra) do env[k] = v end end
  return H.run({ ADAPTER }, { env = env })
end

local function calls()
  if not H.isfile(S.log) then return {} end
  return H.splitlines(H.read(S.log))
end

T("failed setting stops following writes and returns failure", function()
  setup()
  for _, c in ipairs({ { "color-scheme", 1 }, { "gtk-theme", 2 } }) do
    os.remove(S.log)
    local r = run_adapter({ FAIL_SETTING = c[1] })
    H.ne(r.code, 0, c[1])
    H.eq(#calls(), c[2], c[1])
  end
end)

T("failed mode lookup stops before writes", function()
  setup()
  local r = run_adapter({ FAIL_COLOR = "1" })
  H.ne(r.code, 0)
  H.eq(calls(), {})
end)

T("light and dark write expected values", function()
  setup()
  for _, c in ipairs({
    { "light", "prefer-light", "Adwaita" },
    { "dark", "prefer-dark", "Adwaita-dark" },
  }) do
    os.remove(S.log)
    local r = run_adapter({ MODE = c[1] })
    H.eq(r.code, 0, r.err)
    local got = calls()
    H.eq(#got, 3, c[1])
    local function tail(line, want, what)
      H.eq(line:sub(-#want), want, (what or c[1]) .. ": " .. line)
    end
    tail(got[1], "color-scheme " .. c[2])
    tail(got[2], "gtk-theme " .. c[3])
    tail(got[3], "icon-theme Yaru-blue")
  end
end)

T("no session defers without changes", function()
  setup()
  local r = run_adapter({ DBUS_SESSION_BUS_ADDRESS = "" })
  H.eq(r.code, 0, r.err)
  H.eq(calls(), {})
end)
