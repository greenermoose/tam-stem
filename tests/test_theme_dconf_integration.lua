--- Opt-in theme recovery proof using a private D-Bus and dconf profile.
local H = require("harness")

local ROOT = H.ROOT
local ENGINE = ROOT .. "/src/desktop/theme/engine.py"
local ADAPTER = ROOT .. "/src/commands/tam-theme-set-gnome/tam-theme-set-gnome"

local T = H.suite("test_theme_dconf_integration")

H.skip_unless(os.getenv("TAMLINUX_DCONF_PROOF") == "1", "opt-in private D-Bus proof")

T("actual gnome adapter and dconf restore", function()
  for _, command in ipairs({ "dbus-run-session", "dconf", "gsettings" }) do
    if not H.which(command) then H.skip(command .. " is unavailable") end
  end
  local tmp = H.tmpdir("tamlinux-dconf-proof")
  for _, name in ipairs({ "home", "config", "state", "cache", "data", "run", "bin" }) do
    local dir = tmp .. "/" .. name
    H.mkdirp(dir)
    H.chmod("700", dir)
  end
  local profile = tmp .. "/dconf-profile"
  H.write(profile, "user-db:tamlinux_proof\n")
  local resolver = tmp .. "/bin/tam-theme-color"
  H.write(resolver, "#!/bin/sh\nprintf \"dark\\n\"\n")
  H.chmod("755", resolver)
  local env = H.full_env({
    HOME = tmp .. "/home", XDG_CONFIG_HOME = tmp .. "/config",
    XDG_STATE_HOME = tmp .. "/state", XDG_RUNTIME_DIR = tmp .. "/run",
    XDG_CACHE_HOME = tmp .. "/cache", XDG_DATA_HOME = tmp .. "/data",
    DCONF_PROFILE = profile, GSETTINGS_BACKEND = "dconf",
    PATH = tmp .. "/bin:/bin:/usr/bin",
    TAMLINUX_THEME_ENGINE_PATH = ENGINE, TAM_THEME_ADAPTER = ADAPTER,
  })
  env.DBUS_SESSION_BUS_ADDRESS = nil
  env.DBUS_STARTER_ADDRESS = nil
  env.DBUS_STARTER_BUS_TYPE = nil
  env.GSETTINGS_SCHEMA_DIR = nil
  env.GIO_EXTRA_MODULES = nil
  env.PYTHONOPTIMIZE = nil
  local r = H.run({ "dbus-run-session", "--", "python3", "-I",
    ROOT .. "/tests/lua/dconf_proof_worker.py" }, { env = env, timeout = 45 })
  H.eq(r.code, 0, r.out .. r.err)
  H.contains(r.out, "isolated dconf and file recovery passed")
end)
