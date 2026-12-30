--- Isolated theme-engine fixture mirroring ThemeOwnership.setUp/call.
local H = require("harness")

local F = {}

F.ENGINE = H.ROOT .. "/src/desktop/theme/engine.lua"
F.ASSETS = H.ROOT .. "/src/desktop/assets"

function F.new()
  local self = {}
  self.base = H.tmpdir("theme-fixture")
  self.bin = self.base .. "/bin"
  self.config = self.base .. "/config"
  self.state = self.base .. "/state"
  H.mkdirp(self.bin)
  self.env = H.full_env({
    HOME = self.base .. "/home",
    XDG_CONFIG_HOME = self.config,
    XDG_STATE_HOME = self.state,
    XDG_CACHE_HOME = self.base .. "/cache",
    TAMLINUX_ASSETS_DIR = F.ASSETS,
    TAMLINUX_THEME_ENGINE = F.ENGINE,
    TAMLINUX_THEME_OFFLINE = "1",
    DBUS_SESSION_BUS_ADDRESS = "",
    GSETTINGS_BACKEND = "",
    PATH = self.bin .. ":" .. (os.getenv("PATH") or "/usr/bin"),
  })
  for _, name in ipairs({ "tam-theme-set-templates", "tam-theme-color",
    "tam-theme-colors-from-alacritty" }) do
    H.symlink(H.ROOT .. "/src/commands/" .. name .. "/" .. name, self.bin .. "/" .. name)
  end
  self = setmetatable(self, { __index = F })
  self:stub("tam-shell", "exit 0")
  self:stub("tam-launch-about", "exit 0")
  self:stub("tam-launch-editor", "exit 0")
  self:stub("tam-restart-terminal", "exit 0")
  self:stub("tam-restart-shell", "exit 0")
  self:stub("tam-hook", "exit 0")
  self.current = self.state .. "/tamlinux/current"
  return self
end

function F:stub(name, code)
  local p = self.bin .. "/" .. name
  os.remove(p)
  H.write(p, "#!/bin/bash\n" .. code .. "\n")
  H.chmod("755", p)
end

function F:call(action, args, opts)
  opts = opts or {}
  local argv = { os.getenv("LUA") or (arg and arg[-1]) or "lua5.5", F.ENGINE, action }
  for _, a in ipairs(args or {}) do argv[#argv + 1] = a end
  local env = H.full_env(self.env)
  if opts.env then for k, v in pairs(opts.env) do env[k] = v end end
  local r = H.run(argv, { env = env, timeout = 30 })
  if opts.success == false then
    H.ne(r.code, 0, action .. " " .. (r.out or ""))
  else
    H.eq(r.code, 0, action .. ": " .. r.err .. r.out)
  end
  return r
end

function F:doCleanups()
  -- tmpdirs are reaped by the runner; kept for parity with the Python suite.
end

return F
