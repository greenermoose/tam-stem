--- Fresh application consumers, custom XDG roots and preserved user choices.
local H = require("harness")

local ROOT = H.ROOT
local T = H.suite("test_application_defaults")

local function initialize(env, assets)
  local r = H.run({ os.getenv("LUAJIT") or "luajit", "-E", ROOT .. "/src/desktop/session/initialize.lua",
    assets or (ROOT .. "/src/desktop/assets") }, { env = env })
  return r
end

local S
local function setup(extra_env, xdg_state)
  local tmp = H.tmpdir("app-defaults")
  S = { root = tmp }
  local env = {
    HOME = tmp .. "/home",
    XDG_CONFIG_HOME = tmp .. "/config",
    XDG_STATE_HOME = xdg_state or (tmp .. "/state"),
  }
  if extra_env then for k, v in pairs(extra_env) do env[k] = v end end
  S.env = env
  return env
end

T("empty configuration pairs custom state theme editor and kitty socket", function()
  local env = setup()
  local r = initialize(env)
  H.eq(r.code, 0, r.err)
  local created = H.json_decode(r.out).created
  H.eq(#created, 13)
  H.ok(not H.exists(S.root .. "/config/tamlinux/hypr"))
  local config = S.root .. "/config"
  H.eq(H.read(config .. "/xdg-terminals.list"):match("^[^\n]+"), "tamlinux-tam-last.desktop")
  H.contains(H.read(config .. "/alacritty/alacritty.toml"),
    S.root .. "/state/tamlinux/current/theme/alacritty.toml")
  H.eq(H.read(config .. "/imv/config"), "[binds]\n<Escape> = quit\n")
  H.contains(H.read(config .. "/kitty/kitty.conf"), "tamlinux-kitty-{kitty_pid}")
  for _, relative in ipairs({ "alacritty/alacritty.toml", "kitty/kitty.conf",
    "ghostty/config", "fontconfig/conf.d/99-tamlinux-monospace.conf" }) do
    H.contains(H.read(config .. "/" .. relative), "JetBrains Mono", relative)
  end
  H.eq(H.read(config .. "/helix/config.toml"), 'theme = "tamlinux"\n')
  H.eq(H.readlink(config .. "/helix/themes/tamlinux.toml"),
    S.root .. "/state/tamlinux/current/theme/helix.toml")
  H.eq(H.read(S.root .. "/state/tamlinux/defaults/editor"), "helix\n")
  H.contains(H.read(config .. "/mimeapps.list"), "text/plain=Helix.desktop")
  H.contains(H.read(config .. "/mimeapps.list"), "x-scheme-handler/http=chromium.desktop")
  local bindings = H.json_decode(H.read(config .. "/micro/bindings.json"))
  H.eq(bindings.MouseLeftRelease, "MouseRelease,Copy")
  H.eq(bindings.MouseRight, "Paste")
  H.eq(H.json_decode(H.read(config .. "/micro/settings.json")).colorscheme, "tamlinux")
  H.eq(H.readlink(config .. "/micro/colorschemes/tamlinux.micro"),
    S.root .. "/state/tamlinux/current/theme/micro.micro")
  local r2 = initialize(env)
  H.eq(r2.code, 0, r2.err)
  H.eq(H.json_decode(r2.out).created, {})
end)

T("existing user bytes modes and dangling links are preserved", function()
  local env = setup()
  local target = S.root .. "/config/alacritty/alacritty.toml"
  H.mkdirp(S.root .. "/config/alacritty")
  local terminals = S.root .. "/config/xdg-terminals.list"
  H.write(terminals, "kitty.desktop\n")
  H.write(target, "personal terminal\n")
  H.chmod("640", target)
  local editor = S.root .. "/state/tamlinux/defaults/editor"
  H.mkdirp(S.root .. "/state/tamlinux/defaults")
  H.symlink("unavailable-choice", editor)
  local mime = S.root .. "/config/mimeapps.list"
  H.write(mime, "[Default Applications]\ntext/plain=personal.desktop\n")
  local imv = S.root .. "/config/imv/config"
  H.mkdirp(S.root .. "/config/imv")
  H.write(imv, "[binds]\n<Escape> = close\n")
  local micro = S.root .. "/config/micro/settings.json"
  H.mkdirp(S.root .. "/config/micro")
  H.write(micro, '{"colorscheme":"personal","softwrap":true}\n')
  local r = initialize(env)
  H.eq(r.code, 0, r.err)
  H.eq(H.read(imv), "[binds]\n<Escape> = close\n")
  H.contains(H.read(mime), "personal.desktop")
  H.eq(H.read(target), "personal terminal\n")
  H.eq(H.read(terminals), "kitty.desktop\n")
  H.eq(H.stat_mode(target), "640")
  H.eq(H.readlink(editor), "unavailable-choice")
  H.eq(H.json_decode(H.read(micro)), { colorscheme = "personal", softwrap = true })
end)

T("personal micro scheme is not selected or replaced", function()
  local env = setup()
  local scheme = S.root .. "/config/micro/colorschemes/tamlinux.micro"
  H.mkdirp(S.root .. "/config/micro/colorschemes")
  H.write(scheme, "personal scheme\n")
  local r = initialize(env)
  H.eq(r.code, 0, r.err)
  H.eq(H.read(scheme), "personal scheme\n")
  H.ok(not H.exists(S.root .. "/config/micro/settings.json"))
end)

T("redirected destination parent is refused without outside write", function()
  local env = setup()
  local config = S.root .. "/config"
  local outside = S.root .. "/other"
  H.mkdirp(config)
  H.mkdirp(outside)
  H.symlink(outside, config .. "/alacritty")
  local r = initialize(env)
  H.ne(r.code, 0)
  H.contains(r.err, "Symlink parent")
  H.eq(H.listdir(outside), {})
end)

T("imv legacy and explicit selection are not shadowed", function()
  for _, relative in ipairs({ ".config/imv/config", ".imv_config", ".imv/config" }) do
    local tmp = H.tmpdir("imv-legacy")
    local home = tmp .. "/home"
    local legacy = home .. "/" .. relative
    H.mkdirp(legacy:match("^(.*)/[^/]*$"))
    H.symlink("missing-personal-config", legacy)
    local env = { HOME = home, XDG_CONFIG_HOME = tmp .. "/xdg", XDG_STATE_HOME = tmp .. "/state" }
    local r = initialize(env)
    H.eq(r.code, 0, r.err .. " " .. relative)
    H.ok(H.islink(legacy), relative)
    H.ok(not H.exists(tmp .. "/xdg/imv/config"), relative)
  end
  local env = setup({ imv_config = "/personal/selection" })
  local r = initialize(env)
  H.eq(r.code, 0, r.err)
  H.ok(not H.exists(S.root .. "/config/imv/config"))
end)

T("relative xdg is refused before any publication", function()
  local env = setup()
  env.XDG_STATE_HOME = "relative"
  local r = initialize(env)
  H.ne(r.code, 0)
  H.ok(not H.exists(S.root .. "/config"))
end)
