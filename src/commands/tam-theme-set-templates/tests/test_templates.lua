-- tam-theme-set-templates: token filling, user-template precedence, shipped
-- files and shell.<section>.toml overrides. Expected text was produced by the
-- Bash version this LuaJIT port replaced.
package.path = "../../../tests/vendor/?/init.lua;../../../tests/vendor/?.lua;" .. package.path
local T = require("tam_test")
local P = require("tam_test.process")
local suite = T.suite("tam-theme-set-templates")

local here = P.run({ "realpath", "." }).stdout:gsub("\n$", "")
local SCRIPT = here .. "/tam-theme-set-templates"
local COLOR_DIR = here .. "/../tam-theme-color"

local COLORS = [[
background = "#0b0c16"
foreground = "#ddf7ff"
accent = "#82fb9c"
red = "#50f872"
border = "rgba(26a269ee) rgba(2ec27eee) 45deg"
grad_dec = "rgb(300,12,5) rgba(1,2,3,0.5) -12.5deg"
grad_0x = "0xff112233 accent 90deg"
]]

local EDGE_TEMPLATE = [[
a {{ mix background accent 0.3 }} b {{mix_strip background accent 30%}} c {{ mix_rgb foreground red 150 }}
d {{ mix nosuch accent 10% }} e {{ mix border accent 10% }} f {{{ mix background red 5% }}
g {{ hypr_gradient border accent }} h {{ hypr_gradient grad_dec }} i {{ hypr_gradient accent }} t {{ hypr_gradient missing }}
j {{ gradient_start grad_dec }} k {{ gradient_start grad_0x }} l {{ gradient_start missing #abcdef }} m {{ gradient_start missing }}
n {{ shell_gradient grad_0x }} o {{ shell_gradient missing two words }} p {{   shell_gradient   grad_dec   }}
q {{ mix_other background accent 5% }} r {{ unknown }}
end {{ red }}]]

local EDGE_EXPECTED = [[
a #2f543e b 2f543e c 80,248,114
d {{ mix nosuch accent 10% }} e {{ mix border accent 10% }} f {#0e181b
g { colors = { "rgba(26a269ee)", "rgba(2ec27eee)" }, angle = 45 } h { colors = { "rgb(300,12,5)", "rgba(1,2,3,0.5)" }, angle = -12.5 } i "#82fb9c" t "missing"
j #ff0c05 k #112233 l #abcdef m missing
n 0xff112233 #82fb9c 90deg o two words p rgb(300,12,5) rgba(1,2,3,0.5) -12.5deg
q {{ mix_other background accent 5% }} r {{ unknown }}
end #50f872]]

local function write(path, text)
  assert(P.run({ "mkdir", "-p", (path:match("^(.*)/[^/]*$")) }).code == 0)
  P.write(path, text)
end

local function run(dir, with_stage)
  local env = { PATH = COLOR_DIR .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
    TAMLINUX_ASSETS_DIR = dir .. "/assets", XDG_CONFIG_HOME = dir .. "/config",
    HOME = dir .. "/home", LUA_CPATH_5_5 = os.getenv("LUA_CPATH_5_5") }
  if with_stage ~= false then env.TAMLINUX_THEME_STAGE = dir .. "/stage" end
  return P.run({ SCRIPT }, { env = env, clear_env = true, timeout = 20 })
end

suite.test("fills tokens, mixes colours and resolves gradients", function()
  T.with_tempdir(function(dir)
    write(dir .. "/stage/colors.toml", COLORS)
    write(dir .. "/config/tamlinux/themed/edge.tpl", EDGE_TEMPLATE)
    local r = run(dir)
    T.eq(r.code, 0, r.stderr)
    T.eq(P.read(dir .. "/stage/edge"), EDGE_EXPECTED)
  end)
end)

suite.test("user templates win and shipped files are kept", function()
  T.with_tempdir(function(dir)
    write(dir .. "/stage/colors.toml", COLORS)
    write(dir .. "/stage/plain", "shipped\n")
    write(dir .. "/assets/templates/kitty.conf.tpl", "builtin {{ background }}\n")
    write(dir .. "/assets/templates/plain.tpl", "builtin {{ red_strip }}\n")
    write(dir .. "/assets/templates/extra.tpl", "{{ red_strip }} {{ red_rgb }}\n")
    write(dir .. "/config/tamlinux/themed/kitty.conf.tpl",
      "user {{ background }} {{ background_strip }} {{ background_rgb }}\n")
    T.eq(run(dir).code, 0)
    T.eq(P.read(dir .. "/stage/kitty.conf"), "user #0b0c16 0b0c16 11,12,22\n")
    T.eq(P.read(dir .. "/stage/plain"), "shipped\n")
    T.eq(P.read(dir .. "/stage/extra"), "50f872 80,248,114\n")
  end)
end)

suite.test("shell section overrides replace, drop duplicates and append", function()
  T.with_tempdir(function(dir)
    write(dir .. "/stage/shell.toml", "[bar]\nheight = 3\n\n[lock]\nold = 1\n[lock] # again\ndup = 2\n[font]\nsize = 9")
    write(dir .. "/stage/shell.lock.toml", "[lock]\nnew = 5\n  [lock]  # hdr\nkeep = \"[x]\"\n")
    write(dir .. "/stage/shell.extra-one.toml", "a = 1\n")
    write(dir .. "/stage/shell.bad.name.toml", "bad = 1\n")
    local r = run(dir)
    T.eq(r.code, 0, r.stderr)
    T.eq(P.read(dir .. "/stage/shell.toml"),
      "[bar]\nheight = 3\n\n[lock]\nnew = 5\nkeep = \"[x]\"\n[font]\nsize = 9\n\n[extra-one]\na = 1\n")
  end)
end)

suite.test("an override without shell.toml and a missing stage", function()
  T.with_tempdir(function(dir)
    write(dir .. "/stage/shell.font.toml", "[font]\nfamily = \"X\"\n")
    T.eq(run(dir).code, 0)
    T.eq(P.run({ "test", "-e", dir .. "/stage/shell.toml" }).code, 1)
    local r = run(dir, false)
    T.eq(r.code, 1)
    T.contains(r.stderr, "TAMLINUX_THEME_STAGE")
  end)
end)

return suite
