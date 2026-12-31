-- Verify NB28 live theme switching outputs and reload dispatch.
local H = require("harness")
local P = require("tam.posix")
local T = require("tam_test")

local STEM = H.ROOT
local TPL_CMD = STEM .. "/src/commands/tam-theme-set-templates/tam-theme-set-templates"
local RESTART_TERM = STEM .. "/src/commands/tam-restart-terminal/tam-restart-terminal"
local THEMES_DIR = STEM .. "/src/desktop/assets/themes"
local TPL_DIR = STEM .. "/src/desktop/assets/templates"

local S = H.suite("theme_live_switch")

S.test("tam-theme-set-templates generates atom.ini and tam-last.ini for tokyo-night", function()
  local root = H.tmpdir("tam-nb28-tpl-")
  local stage = root .. "/stage"
  assert(P.makedirs(stage))
  assert(P.write_file(stage .. "/colors.toml",
    assert(P.read_file(THEMES_DIR .. "/tokyo-night/colors.toml"))))

  local env = {
    PATH = os.getenv("PATH"),
    HOME = root,
    XDG_CONFIG_HOME = root .. "/config",
    XDG_STATE_HOME = root .. "/state",
    TAMLINUX_THEME_STAGE = stage,
    TAMLINUX_ASSETS_DIR = STEM .. "/src/desktop/assets",
    TAMLINUX_TEMPLATES_DIR = TPL_DIR,
  }
  local res = P.run({ TPL_CMD }, { env = env, capture = true })
  T.eq(res.code, 0, "templates exited " .. tostring(res.code) .. ": " .. tostring(res.stderr))

  local atom_ini = P.read_file(stage .. "/atom.ini")
  T.ok(atom_ini ~= nil, "atom.ini must be generated in theme stage")
  T.ok(not atom_ini:find("{{", 1, true), "atom.ini has unresolved template token")
  T.ok(atom_ini:find("%[palette%]") ~= nil, "atom.ini must define [palette]")
  T.ok(atom_ini:find("bg = #1a1b26", 1, true) ~= nil, "atom.ini bg should match tokyo-night background")
  T.ok(atom_ini:find("accent = #7aa2f7", 1, true) ~= nil, "atom.ini accent should match tokyo-night accent")

  local last_ini = P.read_file(stage .. "/tam-last.ini")
  T.ok(last_ini ~= nil, "tam-last.ini must be generated in theme stage")
  T.ok(not last_ini:find("{{", 1, true), "tam-last.ini has unresolved template token")
  T.ok(last_ini:find("%[colors%]") ~= nil, "tam-last.ini must define [colors]")
  T.ok(last_ini:find("background = #1a1b26", 1, true) ~= nil, "tam-last.ini background should match")
  T.ok(last_ini:find("foreground = #a9b1d6", 1, true) ~= nil, "tam-last.ini foreground should match")
end)

S.test("tam-restart-terminal signals running tam-last with USR1", function()
  local root = H.tmpdir("tam-nb28-term-")
  local bin = root .. "/bin"
  assert(P.makedirs(bin))
  local log = root .. "/pkill.log"
  local fake_pkill = bin .. "/pkill"
  assert(P.write_file(fake_pkill, "#!/bin/bash\nprintf '%s\\n' \"$*\" >> " .. log .. "\n"))
  P.chmod(fake_pkill, 493) -- 0755

  local res = P.run({ RESTART_TERM }, {
    env = {
      PATH = bin .. ":" .. os.getenv("PATH"),
      HOME = root,
      XDG_CONFIG_HOME = root .. "/config",
    },
    capture = true,
  })
  T.eq(res.code, 0)
  local logged = P.read_file(log) or ""
  T.ok(logged:find("USR1", 1, true) ~= nil and logged:find("tam%-last") ~= nil,
    "expected tam-restart-terminal to send USR1 to tam-last, got: " .. logged)
end)
