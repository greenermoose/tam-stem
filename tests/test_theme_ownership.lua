--- Exercise owned writers with real templates and isolated XDG state.
local H = require("harness")
local P = require("pydriver")
local FX = require("theme_fixture")

local ROOT = H.ROOT
local ENGINE = ROOT .. "/src/desktop/theme/engine.py"
local ASSETS = ROOT .. "/src/desktop/assets"

local T = H.suite("test_theme_ownership")

T("ipc health rejects the shadowed qml palette", function()
  local out = P.eval([==[
import runpy
ns = runpy.run_path("tests/check-live")
valid = ns["valid_theme_state"]
import json
palette = {"foreground": "#a9b1d6", "background": "#1a1b26",
           "accent": "#7aa2f7", "muted": "#414868"}
results = [valid(json.dumps(palette)),
           valid(json.dumps(dict.fromkeys(palette, "undefined")))]
for value in ("{}", "[]", "null", "broken JSON"):
    results.append(valid(value))
emit(results)
]==], { cwd = ROOT })
  H.eq(out, { true, false, false, false, false, false })
end)

local function new_fixture()
  return FX.new()
end

T("all bundled themes generate without inherited tools", function()
  local fx = new_fixture()
  local themes = {}
  for _, name in ipairs(H.listdir(ASSETS .. "/themes")) do themes[#themes + 1] = name end
  for _, theme in ipairs(themes) do
    fx:call("set", { theme })
    H.eq(H.read(fx.current .. "/theme.name"), theme .. "\n", theme)
    H.ok(H.isdir(fx.current .. "/theme"), theme)
    H.ok(not H.islink(fx.current .. "/theme"), theme)
    local payload = H.run({ ROOT .. "/src/commands/tam-theme-payload/tam-theme-payload" },
      { env = fx.env, timeout = 30 })
    H.eq(payload.code, 0, theme .. ": " .. payload.err)
    H.contains(payload.out, '"palette"', theme)
    H.not_contains(H.read(fx.current .. "/theme/shell.toml"), "{{", theme)
  end
  fx:call("set", { "Tokyo Night" })
  H.eq(fx:call("current").out, "Tokyo Night\n")
end)

local function payload_of(fx)
  local r = H.run({ ROOT .. "/src/commands/tam-theme-payload/tam-theme-payload" },
    { env = fx.env, timeout = 30 })
  H.eq(r.code, 0, r.err)
  return H.json_decode(r.out)
end

T("tamarack variants generate and switch from shared tokens", function()
  local fx = new_fixture()
  for _, c in ipairs({
    { "tamarack-dark", "#0f1410", "#18201a" },
    { "tamarack-light", "#dfd8c7", "#d2c9b6" },
    { "tamarack-dark", "#0f1410", "#18201a" },
  }) do
    local name, background, surface = c[1], c[2], c[3]
    fx:call("set", { name })
    local out = payload_of(fx)
    local palette, style = out.palette, out.style
    H.eq(style.fontFamily, "Atkinson Hyperlegible", name)
    H.eq(palette.background, background, name)
    H.eq(out.surfaces["bar.background"], surface, name)
    H.eq(out.surfaces["tooltip.background"], background, name)
    H.eq(out.surfaces["image-picker.scrim"], background, name)
    H.eq(out.surfaces["menu.selected-background"], surface, name)
    local border = name:find("dark", 1, true) and "#86b86a" or "#295326"
    H.contains(H.read(fx.current .. "/theme/hyprland.lua"),
      'active_border_color = "' .. border .. '"', name)
    H.eq(palette.accentText, background, name)
    H.contains(H.read(fx.current .. "/theme/foot.ini"):gsub("^%s+", ""), background:sub(2), name)
    local foot = H.ini_decode(H.read(fx.current .. "/theme/foot.ini"))
    H.eq(foot["colors-dark"].background, background:sub(2), name)
    H.eq(foot["colors-light"].background, background:sub(2), name)
    H.contains(H.read(fx.current .. "/theme/btop.theme"),
      'theme[selected_fg]="' .. background .. '"', name)
  end
end)

local function check_contrast(fg, bg, floor, ctx)
  floor = floor or 4.5
  local lok = H.luminance(H.hex_rgb(fg))
  local lok2 = H.luminance(H.hex_rgb(bg))
  local lo, hi = lok, lok2
  if lo > hi then lo, hi = hi, lo end
  H.greater_eq((hi + 0.05) / (lo + 0.05), floor, (ctx or "") .. " " .. fg .. " on " .. bg)
end

T("tamarack generated surface and terminal pairs have contrast", function()
  local fx = new_fixture()
  for _, variant in ipairs({ "tamarack-dark", "tamarack-light" }) do
    fx:call("set", { variant })
    local theme = fx.current .. "/theme"
    local out = payload_of(fx)
    local surfaces = out.surfaces
    local gtk4 = H.read(theme .. "/gtk4.css")
    local gtk3 = H.read(theme .. "/gtk3.css")
    H.contains(gtk3, "color: " .. out.palette.foreground .. ";", variant)
    H.contains(gtk3, "background-color: " .. out.palette.background .. ";", variant)
    H.contains(gtk4, "--window-fg-color: " .. out.palette.foreground .. ";", variant)
    H.contains(gtk4, "--window-bg-color: " .. out.palette.background .. ";", variant)
    for _, role in ipairs({ "view", "headerbar", "sidebar", "secondary-sidebar",
      "card", "dialog", "popover", "thumbnail" }) do
      H.contains(gtk4, "--" .. role .. "-fg-color: " .. out.palette.foreground .. ";", variant)
      H.contains(gtk4, "--" .. role .. "-bg-color: " .. surfaces["bar.background"] .. ";", variant)
      check_contrast(out.palette.foreground, surfaces["bar.background"], 4.5, variant .. "/" .. role)
    end
    H.contains(gtk4, "--accent-bg-color: " .. out.palette.accent .. ";", variant)
    H.contains(gtk4, "--accent-fg-color: " .. out.palette.accentText .. ";", variant)
    check_contrast(out.palette.accentText, out.palette.accent, 4.5, variant)
    H.contains(gtk4, "--error-color: " .. out.palette.urgent .. ";", variant)
    H.contains(gtk4, "--destructive-bg-color: " .. out.palette.urgent .. ";", variant)
    H.contains(gtk4, "--destructive-fg-color: " .. out.palette.background .. ";", variant)
    check_contrast(out.palette.urgent, out.palette.background, 4.5, variant)
    for _, section in ipairs({ "bar", "popups", "tooltip", "notifications", "menu", "polkit" }) do
      check_contrast(surfaces[section .. ".text"], surfaces[section .. ".background"], 4.5,
        variant .. "/" .. section)
    end
    check_contrast(surfaces["menu.selected-text"], surfaces["menu.selected-background"], 4.5, variant)
    check_contrast(surfaces["polkit.text-error"], surfaces["polkit.background"], 4.5, variant)
    local alacritty = H.toml_decode(H.read(theme .. "/alacritty.toml")).colors
    check_contrast(alacritty.primary.foreground, alacritty.primary.background, 4.5, variant)
    check_contrast(alacritty.selection.text, alacritty.selection.background, 4.5, variant)
    for _, name in ipairs({ "matches", "focused_match" }) do
      check_contrast(alacritty.search[name].foreground,
        alacritty.search[name].background, 4.5, variant)
    end
    local foot = H.read(theme .. "/foot.ini")
    local btop = H.read(theme .. "/btop.theme")
    local colors = H.toml_decode(H.read(theme .. "/colors.toml"))
    H.contains(foot, "selection-foreground=" .. colors.selection_foreground:sub(2), variant)
    H.contains(foot, "selection-background=" .. colors.selection_background:sub(2), variant)
    H.contains(btop, 'theme[selected_fg]="' .. colors.selection_foreground .. '"', variant)
    H.contains(btop, 'theme[selected_bg]="' .. colors.selection .. '"', variant)
    check_contrast(colors.selection_foreground, colors.selection_background, 4.5, variant)
    local btop_colors = {}
    for _, line in ipairs(H.splitlines(btop)) do
      local role, val = line:match('^theme%[([%w_]+)%]="(#%x%x%x%x%x%x)"$')
      if role then btop_colors[role] = val end
    end
    for _, role in ipairs({ "main_fg", "title", "hi_fg", "inactive_fg", "graph_text", "proc_misc" }) do
      check_contrast(btop_colors[role], btop_colors.main_bg, 4.5, variant .. "/" .. role)
    end
    for _, role in ipairs({ "cpu_box", "mem_box", "net_box", "proc_box", "div_line",
      "temp_start", "temp_mid", "temp_end", "cpu_start", "cpu_mid", "cpu_end",
      "free_start", "free_mid", "free_end", "cached_start", "cached_mid", "cached_end",
      "available_start", "available_mid", "available_end", "used_start", "used_mid", "used_end",
      "download_start", "download_mid", "download_end", "upload_start", "upload_mid", "upload_end",
      "process_start", "process_mid", "process_end" }) do
      check_contrast(btop_colors[role], btop_colors.main_bg, 3.0, variant .. "/" .. role)
    end
    local micro = H.read(theme .. "/micro.micro")
    local pairs = {}
    for _, line in ipairs(H.splitlines(micro)) do
      local inner = line:match('^color%-link%s+%S+%s+"(.-)"$')
      if inner then
        local fg, bg = inner:gsub("^bold ", ""):match("^(#%x%x%x%x%x%x),(#%x%x%x%x%x%x)$")
        if fg then pairs[#pairs + 1] = { fg, bg } end
      end
    end
    H.eq(#pairs, 22, variant .. "\n" .. micro)
    H.match(micro, "color%-link selection \"" .. colors.selection_foreground:gsub("%-", "%%-")
      .. ",#%x%x%x%x%x%x\"", variant)
    for _, p in ipairs(pairs) do check_contrast(p[1], p[2], 4.5, variant) end
    local vscode = H.json_decode(H.read(theme .. "/vscode-theme.json")).colors
    H.eq(vscode["editor.selectionBackground"], colors.selection_background, variant)
    check_contrast(vscode["editor.selectionForeground"], vscode["editor.selectionBackground"], 4.5, variant)
    H.eq(vscode["terminal.selectionBackground"], colors.selection_background, variant)
    check_contrast(vscode["terminal.selectionForeground"], vscode["terminal.selectionBackground"], 4.5, variant)
    check_contrast(vscode["button.secondaryForeground"], vscode["button.secondaryBackground"], 4.5, variant)
    for _, fg in ipairs({ "statusBar.foreground", "statusBarItem.prominentForeground",
      "statusBarItem.remoteForeground", "statusBarItem.errorForeground",
      "statusBarItem.warningForeground", "commandCenter.activeForeground",
      "extensionButton.foreground", "extensionButton.prominentForeground" }) do
      local bgs = {
        ["statusBar.foreground"] = { "statusBarItem.activeBackground", "statusBarItem.compactHoverBackground" },
        ["statusBarItem.prominentForeground"] = { "statusBarItem.prominentBackground", "statusBarItem.prominentHoverBackground" },
        ["statusBarItem.remoteForeground"] = { "statusBarItem.remoteBackground", "statusBarItem.remoteHoverBackground" },
        ["statusBarItem.errorForeground"] = { "statusBarItem.errorBackground", "statusBarItem.errorHoverBackground" },
        ["statusBarItem.warningForeground"] = { "statusBarItem.warningBackground", "statusBarItem.warningHoverBackground" },
        ["commandCenter.activeForeground"] = { "commandCenter.activeBackground" },
        ["extensionButton.foreground"] = { "extensionButton.background", "extensionButton.hoverBackground" },
        ["extensionButton.prominentForeground"] = { "extensionButton.prominentBackground", "extensionButton.prominentHoverBackground" },
      }
      for _, bg in ipairs(bgs[fg]) do
        check_contrast(vscode[fg], vscode[bg], 4.5, variant .. " " .. fg)
      end
    end
  end
end)

T("tamarack respects personal shell section", function()
  local fx = new_fixture()
  local user = fx.config .. "/tamlinux/themes/tamarack-dark"
  H.mkdirp(user)
  H.write(user .. "/shell.menu.toml", '[menu]\nbackground = "#123456"\nbackground-alpha = 0.7\n')
  fx:call("set", { "tamarack-dark" })
  local result = H.read(fx.current .. "/theme/shell.toml")
  H.contains(result, 'background = "#123456"')
  H.contains(result, "background-alpha = 0.7")
end)

T("tamarack keeps personal gtk4 theme output", function()
  local fx = new_fixture()
  local user = fx.config .. "/tamlinux/themes/tamarack-dark"
  H.mkdirp(user)
  local personal = ":root { --window-fg-color: #123456; }\n"
  H.write(user .. "/gtk4.css", personal)
  H.write(user .. "/gtk3.css", personal)
  fx:call("set", { "tamarack-dark" })
  H.eq(H.read(fx.current .. "/theme/gtk4.css"), personal)
  H.eq(H.read(fx.current .. "/theme/gtk3.css"), personal)
end)

T("tamarack picker previews are generated from palette", function()
  local fx = new_fixture()
  local recorder = fx.base .. "/picker-arguments"
  fx:stub("tam-menu-images", 'printf "%s\\n" "$@" > "' .. recorder .. '"')
  fx:call("set", { "tamarack-dark" })
  fx:call("switcher")
  local args = H.read(recorder)
  H.contains(args, "theme-picker")
  local previews = H.find(fx.base .. "/cache/tamlinux/theme-picker", "tamarack-*.png")
  H.eq(#previews, 2)
  for _, p in ipairs(previews) do
    H.eq(H.read(p):sub(1, 8), "\x89PNG\r\n\x1a\n")
  end
end)

T("fresh initialize generates owned state without application adapters", function()
  local fx = new_fixture()
  fx:stub("tam-theme-set-foot", "exit 17")
  fx:call("initialize", nil, { env = { TAMLINUX_THEME_OFFLINE = "" } })
  H.eq(H.read(fx.current .. "/theme.name"), "tokyo-night\n")
  H.ok(H.islink(fx.current .. "/background"))
  H.ok(not H.exists(fx.config))
  local before = H.read(fx.current .. "/theme/colors.toml")
  fx:call("initialize")
  H.eq(H.read(fx.current .. "/theme/colors.toml"), before)
end)

T("initialize preserves existing selected name and dangling theme link", function()
  local fx = new_fixture()
  H.mkdirp(fx.current)
  H.symlink("user-generation-currently-unavailable", fx.current .. "/theme")
  H.write(fx.current .. "/theme.name", "personal selection")
  fx:call("initialize")
  H.eq(H.readlink(fx.current .. "/theme"), "user-generation-currently-unavailable")
  H.eq(H.read(fx.current .. "/theme.name"), "personal selection")
end)

T("atomic exchange retains writes to open old files", function()
  local fx = new_fixture()
  local out = P.eval(([==[
import importlib.util
from pathlib import Path
spec = importlib.util.spec_from_file_location("theme_engine_test", "SRC/theme/engine.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
module.STATE = Path("STATEDIR")
active = Path("CUR/theme")
active.mkdir(parents=True)
original = active / "personal.txt"
original.write_text("before")
stage = Path("STAGE_DIR")
stage.mkdir()
(stage / "personal.txt").write_text("new")
with original.open("a") as writer:
    retained = module.publish_theme_directory(stage, active)
    writer.write(" after")
emit({"active": (active / "personal.txt").read_text(),
      "retained": (retained / "personal.txt").read_text()})
]==]):gsub("SRC", ROOT .. "/src/desktop"):gsub("STATEDIR", fx.state .. "/tamlinux"):gsub("CUR", fx.current)
    :gsub("STAGE_DIR", fx.base .. "/new-theme"), { cwd = ROOT })
  H.eq(out, { active = "new", retained = "before after" })
end)

T("initialize migrates owned theme link and preserves selection", function()
  local fx = new_fixture()
  local legacy = fx.state .. "/tamlinux/theme-generations/legacy"
  H.mkdirp(legacy)
  H.write(legacy .. "/colors.toml", 'background = "#112233"\n')
  H.mkdirp(fx.current)
  H.symlink(legacy, fx.current .. "/theme")
  H.write(fx.current .. "/theme.name", "personal\n")
  fx:call("initialize")
  H.ok(not H.islink(fx.current .. "/theme"))
  H.eq(H.read(fx.current .. "/theme/colors.toml"), H.read(legacy .. "/colors.toml"))
  H.eq(H.read(fx.current .. "/theme.name"), "personal\n")
  local found = false
  for _, m in ipairs(H.find(fx.state .. "/tamlinux/settings-recovery", "manifest.json")) do
    local doc = H.json_decode(H.read(m))
    for _, f in ipairs(doc.files or {}) do
      if f.symlink == legacy then found = true end
    end
  end
  H.ok(found, "migration journal")
end)

T("switch migrates legacy link without losing background", function()
  local fx = new_fixture()
  local legacy = fx.state .. "/tamlinux/theme-generations/legacy"
  H.mkdirp(legacy .. "/backgrounds")
  local image = legacy .. "/backgrounds/personal.png"
  H.write(image, "personal artwork")
  H.mkdirp(fx.current)
  H.symlink(legacy, fx.current .. "/theme")
  H.write(fx.current .. "/theme.name", "personal\n")
  H.symlink(image, fx.current .. "/background")
  fx:call("set", { "tamarack-dark" })
  H.ok(H.isdir(fx.current .. "/theme"))
  H.ok(not H.islink(fx.current .. "/theme"))
  H.eq(H.read(fx.current .. "/background"), "personal artwork")
  H.eq(H.read(image), "personal artwork")
end)

T("active directory background survives switch and failure", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local image = H.listdir(fx.current .. "/theme/backgrounds")[1]
  image = fx.current .. "/theme/backgrounds/" .. image
  local original = H.read(image)
  local background = fx.current .. "/background"
  os.remove(background)
  H.symlink(image, background)
  fx:stub("tam-theme-set-foot", "exit 7")
  fx:call("set", { "tamarack-dark" }, { success = false, env = { TAMLINUX_THEME_OFFLINE = "" } })
  H.eq(H.read(background), original)
  H.eq(H.read(fx.current .. "/theme.name"), "tokyo-night\n")
  fx:call("set", { "tamarack-dark" })
  H.eq(H.read(background), original)
  H.ok(not H.islink(fx.current .. "/theme"))
  local retired_ok = false
  for _, m in ipairs(H.find(fx.state .. "/tamlinux/settings-recovery", "manifest.json")) do
    local j = H.json_decode(H.read(m))
    if j.retiredTheme then
      for _, p in ipairs(H.find(j.retiredTheme .. "/backgrounds", "*")) do
        if H.isfile(p) and H.read(p) == original then retired_ok = true end
      end
    end
  end
  H.ok(retired_ok, "retired background archived")
end)

T("invalid input cannot mutate selection", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local before = H.read(fx.current .. "/theme/colors.toml")
  for _, value in ipairs({ "../escape", "--foo", "missing", "a\nname" }) do
    fx:call("set", { value }, { success = false })
    H.eq(H.read(fx.current .. "/theme/colors.toml"), before, value)
  end
end)

T("invalid or failed generation preserves working theme", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local before = H.read(fx.current .. "/theme/colors.toml")
  local user = fx.config .. "/tamlinux/themes/broken"
  H.mkdirp(user)
  H.write(user .. "/colors.toml", 'background = "not a color"\n')
  fx:call("set", { "broken" }, { success = false })
  fx:stub("tam-theme-set-templates", "exit 7")
  fx:call("set", { "nord" }, { success = false })
  H.eq(H.read(fx.current .. "/theme/colors.toml"), before)
end)

T("apply failure restores links names and application bytes", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local before = H.read(fx.current .. "/theme/colors.toml")
  local settings = fx.config .. "/Code/User/settings.json"
  H.mkdirp(fx.config .. "/Code/User")
  H.write(settings, "original settings")
  fx:stub("tam-theme-set-foot",
    'printf changed > "$XDG_CONFIG_HOME/Code/User/settings.json"; exit 7')
  fx:call("set", { "nord" }, { success = false, env = { TAMLINUX_THEME_OFFLINE = "" } })
  H.eq(H.read(settings), "original settings")
  H.eq(H.read(fx.current .. "/theme/colors.toml"), before)
  H.eq(H.read(fx.current .. "/theme.name"), "tokyo-night\n")
  local journals = {}
  for _, m in ipairs(H.find(fx.state .. "/tamlinux/settings-recovery", "manifest.json")) do
    local doc = H.json_decode(H.read(m))
    if doc.status == "restored-after-failure" then journals[#journals + 1] = { m, doc } end
  end
  H.eq(#journals, 1)
  local dir = journals[1][1]:match("^(.*)/[^/]*$")
  local entry = nil
  for _, row in ipairs(journals[1][2].files) do
    if row.path == settings then entry = row end
  end
  H.not_nil(entry, "journal entry")
  H.eq(H.read(dir .. "/" .. entry.afterFailure.saved), "changed")
end)

T("apply failure archives new symlink before removing it", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local settings = fx.config .. "/Code/User/settings.json"
  fx:stub("tam-theme-set-foot",
    'mkdir -p "$XDG_CONFIG_HOME/Code/User"; '
    .. 'ln -s /unavailable/later-settings "$XDG_CONFIG_HOME/Code/User/settings.json"; exit 7')
  fx:call("set", { "nord" }, { success = false, env = { TAMLINUX_THEME_OFFLINE = "" } })
  H.ok(not H.exists(settings))
  H.ok(not H.islink(settings))
  local dir, entry = nil, nil
  for _, m in ipairs(H.find(fx.state .. "/tamlinux/settings-recovery", "manifest.json")) do
    local doc = H.json_decode(H.read(m))
    if doc.status == "restored-after-failure" then
      dir = m:match("^(.*)/[^/]*$")
      for _, row in ipairs(doc.files) do
        if row.path == settings then entry = row end
      end
    end
  end
  H.not_nil(entry, "journal entry")
  local saved = dir .. "/" .. entry.afterFailure.saved
  H.ok(H.islink(saved))
  H.eq(H.readlink(saved), "/unavailable/later-settings")
end)

T("failed archive does not remove later writes", function()
  local fx = new_fixture()
  local settings = fx.config .. "/Code/User/settings.json"
  H.mkdirp(fx.config .. "/Code/User")
  H.write(settings, "original")
  local out = P.eval(([==[
import importlib.util
from pathlib import Path
from unittest.mock import patch
spec = importlib.util.spec_from_file_location("theme_engine_recovery", "SRC/theme/engine.py")
engine = importlib.util.module_from_spec(spec)
spec.loader.exec_module(engine)
settings = Path("SETTINGS")
with patch.object(engine, "STATE", Path("STATEDIR")):
    journal = engine.Journal("archive-proof", [settings])
    settings.write_text("later change")
    with patch.object(engine.shutil, "copy2", side_effect=OSError("archive failed")):
        try:
            journal.restore()
            emit({"raised": None})
        except OSError as error:
            emit({"raised": "OSError", "message": str(error)})
]==]):gsub("SRC", ROOT .. "/src/desktop"):gsub("SETTINGS", settings):gsub("STATEDIR", fx.state .. "/tamlinux"),
    { cwd = ROOT })
  H.eq(out.raised, "OSError")
  H.contains(out.message, "archive failed")
  H.eq(H.read(settings), "later change")
end)

T("failed apply archives changed symlink target and reports incomplete", function()
  local fx = new_fixture()
  local target = fx.base .. "/personal-settings"
  H.write(target, "original")
  local settings = fx.config .. "/Code/User/settings.json"
  H.mkdirp(fx.config .. "/Code/User")
  H.symlink(target, settings)
  local out = P.eval(([==[
import importlib.util
from pathlib import Path
from unittest.mock import patch
spec = importlib.util.spec_from_file_location("theme_engine_symlink_proof", "SRC/theme/engine.py")
engine = importlib.util.module_from_spec(spec)
spec.loader.exec_module(engine)
settings = Path("SETTINGS")
target = Path("TARGET")
with patch.object(engine, "STATE", Path("STATEDIR")):
    try:
        with engine.transaction("symlink-proof", [settings]) as journal:
            settings.write_text("later edit")
            raise ValueError("adapter failed")
        emit({"raised": None})
    except ValueError as error:
        emit({"raised": "ValueError", "message": str(error),
              "manifest": (journal.directory / "manifest.json").read_text(),
              "journal": str(journal.directory)})
]==]):gsub("SRC", ROOT .. "/src/desktop"):gsub("SETTINGS", settings):gsub("TARGET", target)
    :gsub("STATEDIR", fx.state .. "/tamlinux"), { cwd = ROOT })
  H.eq(out.raised, "ValueError")
  H.match(out.message, "operation failed: adapter failed; recovery incomplete: symlink target changed")
  H.eq(H.readlink(settings), target)
  H.eq(H.read(target), "later edit")
  local doc = H.json_decode(out.manifest)
  H.eq(doc.status, "restoring-after-failure")
  H.eq(H.read(out.journal .. "/" .. doc.files[1].saved), "original")
  H.eq(H.read(out.journal .. "/" .. doc.files[1].afterFailure.targetSaved), "later edit")
  H.eq(H.read(out.journal .. "/" .. doc.files[1].originalTargetAfterFailure.saved), "later edit")
end)

T("failed apply preserves replaced link and later target edit", function()
  local fx = new_fixture()
  local target = fx.base .. "/personal-settings"
  H.write(target, "original")
  local settings = fx.config .. "/Code/User/settings.json"
  H.mkdirp(fx.config .. "/Code/User")
  local r = H.run({ "python3", "-c",
    "import os; print(os.path.relpath('" .. target .. "', '" .. fx.config .. "/Code/User'))" })
  H.eq(r.code, 0, r.err)
  local relative = r.out:gsub("%s+$", "")
  H.symlink(relative, settings)
  local out = P.eval(([==[
import importlib.util
from pathlib import Path
from unittest.mock import patch
spec = importlib.util.spec_from_file_location("theme_engine_replaced_link_proof", "SRC/theme/engine.py")
engine = importlib.util.module_from_spec(spec)
spec.loader.exec_module(engine)
settings = Path("SETTINGS")
target = Path("TARGET")
with patch.object(engine, "STATE", Path("STATEDIR")):
    try:
        with engine.transaction("replaced-link-proof", [settings]) as journal:
            settings.unlink()
            settings.write_text("adapter replacement")
            target.write_text("later target edit")
            raise ValueError("adapter failed")
        emit({"raised": None})
    except ValueError as error:
        emit({"raised": "ValueError", "message": str(error),
              "manifest": (journal.directory / "manifest.json").read_text(),
              "journal": str(journal.directory)})
]==]):gsub("SRC", ROOT .. "/src/desktop"):gsub("SETTINGS", settings):gsub("TARGET", target)
    :gsub("STATEDIR", fx.state .. "/tamlinux"), { cwd = ROOT })
  H.eq(out.raised, "ValueError")
  H.match(out.message, "recovery incomplete: symlink target changed")
  H.eq(H.readlink(settings), relative)
  H.eq(H.read(target), "later target edit")
  local entry = H.json_decode(out.manifest).files[1]
  H.eq(H.read(out.journal .. "/" .. entry.afterFailure.saved), "adapter replacement")
end)

local function fake_dconf(fx)
  local path = fx.bin .. "/dconf"
  H.write(path, "#!" .. P.python() .. "\n" .. [==[
import json, os, sys
from pathlib import Path
path = Path(os.environ['TEST_DCONF'])
state = json.loads(path.read_text())
op, key, *value = sys.argv[1:]
if op == 'read':
    if os.environ.get('TEST_DCONF_FAIL'): sys.exit(4)
    print(state.get(key, ''))
elif op == 'write':
    state[key] = value[0]
    path.write_text(json.dumps(state))
elif op == 'reset':
    if os.environ.get('TEST_DCONF_FAIL_RESET'): sys.exit(6)
    state.pop(key, None)
    path.write_text(json.dumps(state))
else:
    sys.exit(2)
]==])
  H.chmod("755", path)
  local state = fx.base .. "/fake-dconf.json"
  local initial = { ["/org/gnome/desktop/interface/gtk-theme"] = "'Personal'",
    ["/org/gnome/desktop/interface/icon-theme"] = "'Icons'" }
  H.write(state, H.json_encode(initial))
  return state, initial
end

local function gnome_env(fx, state, extra)
  local env = { TAMLINUX_THEME_OFFLINE = "", DBUS_SESSION_BUS_ADDRESS = "test",
    TEST_DCONF = state }
  if extra then for k, v in pairs(extra) do env[k] = v end end
  return env
end

local function restoring_journals(fx, status)
  local out = {}
  for _, m in ipairs(H.find(fx.state .. "/tamlinux/settings-recovery", "manifest.json")) do
    local doc = H.json_decode(H.read(m))
    if doc.status == status then out[#out + 1] = { m, doc } end
  end
  return out
end

T("failed theme apply restores and archives gnome values", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local state, initial = fake_dconf(fx)
  fx:stub("tam-theme-set-foot", "exit 0")
  fx:stub("tam-theme-set-tmux", "exit 0")
  fx:stub("tam-theme-set-gnome",
    "dconf write /org/gnome/desktop/interface/color-scheme \"'prefer-dark'\"\n"
    .. "dconf write /org/gnome/desktop/interface/gtk-theme \"'Adwaita-dark'\"")
  fx:stub("tam-theme-set-browser", "exit 7")
  fx:call("set", { "nord" }, { success = false, env = gnome_env(fx, state) })
  H.eq(H.json_decode(H.read(state)), initial)
  H.eq(H.read(fx.current .. "/theme.name"), "tokyo-night\n")
  local journals = restoring_journals(fx, "restored-after-failure")
  H.eq(#journals, 1)
  local doc = journals[1][2]
  local key = "/org/gnome/desktop/interface/color-scheme"
  H.is_nil(doc.gtkBefore[key])
  H.eq(doc.gtkAfterFailure[key], "'prefer-dark'")
  H.eq(doc.gtkAfterFailure["/org/gnome/desktop/interface/gtk-theme"], "'Adwaita-dark'")
end)

T("dconf snapshot failure does not publish theme", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local state, initial = fake_dconf(fx)
  fx:call("set", { "nord" }, { success = false,
    env = gnome_env(fx, state, { TEST_DCONF_FAIL = "1" }) })
  H.eq(H.read(fx.current .. "/theme.name"), "tokyo-night\n")
  H.eq(H.json_decode(H.read(state)), initial)
end)

T("unknown gsettings backend does not publish theme", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local state, initial = fake_dconf(fx)
  local r = fx:call("set", { "nord" }, { success = false,
    env = gnome_env(fx, state, { GSETTINGS_BACKEND = "memory" }) })
  H.contains(r.err, "cannot preserve GNOME settings")
  H.eq(H.read(fx.current .. "/theme.name"), "tokyo-night\n")
  H.eq(H.json_decode(H.read(state)), initial)
end)

T("gnome adapter failure reverts partial settings", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local state, initial = fake_dconf(fx)
  fx:stub("tam-theme-set-foot", "exit 0")
  fx:stub("tam-theme-set-tmux", "exit 0")
  fx:stub("tam-theme-set-gnome",
    "dconf write /org/gnome/desktop/interface/color-scheme \"'prefer-dark'\"\nexit 7")
  local r = fx:call("set", { "nord" }, { success = false, env = gnome_env(fx, state) })
  H.contains(r.err, "tam-theme-set-gnome")
  H.eq(H.json_decode(H.read(state)), initial)
  H.eq(H.read(fx.current .. "/theme.name"), "tokyo-night\n")
end)

T("failed gnome restore reports original error and journal", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local state = fake_dconf(fx)
  fx:stub("tam-theme-set-foot", "exit 0")
  fx:stub("tam-theme-set-tmux", "exit 0")
  fx:stub("tam-theme-set-gnome",
    "dconf write /org/gnome/desktop/interface/color-scheme \"'prefer-dark'\"\nexit 7")
  local r = fx:call("set", { "nord" }, { success = false,
    env = gnome_env(fx, state, { TEST_DCONF_FAIL_RESET = "1" }) })
  H.contains(r.err, "tam-theme-set-gnome")
  H.contains(r.err, "recovery incomplete")
  local journals = restoring_journals(fx, "restoring-after-failure")
  H.eq(#journals, 1)
  H.contains(r.err, journals[1][1]:match("^(.*)/[^/]*$"))
  H.eq(H.json_decode(H.read(journals[1][1])).gtkAfterFailure
    ["/org/gnome/desktop/interface/color-scheme"], "'prefer-dark'")
end)

T("local palette overlays and shell section templates", function()
  local fx = new_fixture()
  local user = fx.config .. "/tamlinux/themes/tokyo-night"
  H.mkdirp(user)
  H.write(user .. "/shell.bar.toml", "[bar]\nbackground = \"#123456\"\n")
  fx:call("set", { "tokyo-night" })
  H.contains(H.read(fx.current .. "/theme/shell.toml"), "#123456")
end)

T("repo theme cannot publish executable configs or external links", function()
  local fx = new_fixture()
  local user = fx.config .. "/tamlinux/themes/extra"
  H.mkdirp(user .. "/.git")
  H.run({ "cp", ASSETS .. "/themes/tokyo-night/colors.toml", user .. "/colors.toml" })
  for _, file in ipairs({ "hyprland.lua", "neovim.lua", "alacritty.toml", "kitty.conf", "vscode.json" }) do
    H.write(user .. "/" .. file, "run arbitrary code")
  end
  H.symlink("/etc/passwd", user .. "/escape.txt")
  fx:call("set", { "extra" })
  H.ne(H.read(fx.current .. "/theme/hyprland.lua"), "run arbitrary code")
  H.ne(H.read(fx.current .. "/theme/kitty.conf"), "run arbitrary code")
  H.ok(not H.exists(fx.current .. "/theme/escape.txt"))
  H.ok(not H.exists(fx.current .. "/theme/vscode.json"))
end)

T("background set next refresh and failed set", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local image = fx.base .. "/image with spaces.png"
  H.write(image, "image")
  fx:call("bg-set", { image })
  H.eq(H.readlink(fx.current .. "/background"), image)
  fx:call("refresh")
  H.eq(H.readlink(fx.current .. "/background"), image)
  fx:call("bg-set", { fx.base .. "/missing.png" }, { success = false })
  H.eq(H.readlink(fx.current .. "/background"), image)
  fx:call("bg-next")
  H.ne(H.readlink(fx.current .. "/background"), image)
end)

T("refresh retires bundled background and journals original", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  -- Any name works: the file is created here, then bg-set and refreshed.
  local old = fx.current .. "/theme/backgrounds/6-oma.jpg"
  H.write(old, "retained original image")
  fx:call("bg-set", { old })
  fx:call("refresh")
  H.ne(H.readlink(fx.current .. "/background"), old)
  H.ok(H.isfile(fx.current .. "/background"))
  local saved_ok = false
  for _, p in ipairs(H.find(fx.state .. "/tamlinux/theme-generations", "6-oma.jpg")) do
    if H.read(p) == "retained original image" then saved_ok = true end
  end
  H.ok(saved_ok, "retired background bytes")
  local journaled = false
  for _, m in ipairs(H.find(fx.state .. "/tamlinux/settings-recovery", "manifest.json")) do
    local doc = H.json_decode(H.read(m))
    for _, f in ipairs(doc.files or {}) do
      if f.symlink == old then journaled = true end
    end
  end
  H.ok(journaled, "symlink journal")
end)

T("switch preserves dangling personal background link", function()
  local fx = new_fixture()
  H.mkdirp(fx.current)
  H.symlink("/unavailable/personal.png", fx.current .. "/background")
  fx:call("set", { "tamarack-dark" })
  H.eq(H.readlink(fx.current .. "/background"), "/unavailable/personal.png")
end)

T("switch preserves independent personal background", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local personal = fx.base .. "/personal.png"
  H.write(personal, "personal image")
  fx:call("bg-set", { personal })
  fx:call("set", { "tamarack-dark" })
  H.eq(H.readlink(fx.current .. "/background"), personal)
  H.eq(H.read(personal), "personal image")
end)

T("tamarack background follows personal palette override", function()
  local fx = new_fixture()
  fx:call("set", { "tamarack-dark" })
  local colors = H.read(fx.current .. "/theme/colors.toml"):gsub("#0f1410", "#142418")
  local user = fx.config .. "/tamlinux/themes/tamarack-dark"
  H.mkdirp(user)
  H.write(user .. "/colors.toml", colors)
  fx:call("set", { "tamarack-dark" })
  local png = fx.current .. "/theme/backgrounds/tamarack.png"
  local out = P.eval(([==[
import struct, zlib
from pathlib import Path
data = Path("PNGPATH").read_bytes()
size = struct.unpack("!I", data[33:37])[0]
emit({"idat": zlib.decompress(data[41:41 + size]).hex()})
]==]):gsub("PNGPATH", png), {})
  H.eq(out.idat, "00142418")
  H.eq(H.read(user .. "/colors.toml"), colors)
end)

T("tamarack generates small solid default background", function()
  local fx = new_fixture()
  fx:call("set", { "tamarack-dark" })
  local background = fx.current .. "/background"
  H.ok(H.isfile(background))
  local data = H.read(background)
  H.eq(data:sub(1, 8), "\x89PNG\r\n\x1a\n")
  H.less(#data, 256)
  local png = background
  local out = P.eval(([==[
import struct, zlib
from pathlib import Path
data = Path("PNGPATH").read_bytes()
size = struct.unpack("!I", data[33:37])[0]
emit({"idat": zlib.decompress(data[41:41 + size]).hex()})
]==]):gsub("PNGPATH", png), {})
  H.eq(out.idat, "000f1410")
end)

T("refresh preserves same named personal background", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local personal = fx.base .. "/6-oma.jpg"
  H.write(personal, "personal image")
  fx:call("bg-set", { personal })
  fx:call("refresh")
  H.eq(H.readlink(fx.current .. "/background"), personal)
end)

T("remove preserves user tree and returns to baseline", function()
  local fx = new_fixture()
  local user = fx.config .. "/tamlinux/themes/extra"
  H.mkdirp(user)
  H.run({ "cp", ASSETS .. "/themes/nord/colors.toml", user .. "/colors.toml" })
  fx:call("set", { "extra" })
  fx:call("remove", { "extra" })
  H.ok(not H.exists(user))
  H.eq(H.read(fx.current .. "/theme.name"), "tokyo-night\n")
  local journals = {}
  for _, m in ipairs(H.find(fx.state .. "/tamlinux/settings-recovery", "manifest.json")) do
    if m:find("theme%-remove") then journals[#journals + 1] = m end
  end
  H.eq(#journals, 1)
  local dir = journals[1]:match("^(.*)/[^/]*$")
  H.eq(H.read(dir .. "/0/colors.toml"), H.read(ASSETS .. "/themes/nord/colors.toml"))
  fx:call("remove", { "../other" }, { success = false })
end)

T("install rejects options transport helpers and existing themes", function()
  local fx = new_fixture()
  for _, url in ipairs({ "--upload-pack=bad", "ext::bad", "file:///tmp/theme",
    "https://omarchy.org/themes/whatever" }) do
    fx:call("install", { url }, { success = false })
  end
  local user = fx.config .. "/tamlinux/themes/extra"
  H.mkdirp(user)
  H.write(user .. "/original", "saved")
  fx:call("install", { "https://example.invalid/extra-theme.git" }, { success = false })
  H.eq(H.read(user .. "/original"), "saved")
end)

T("font writer preserves xml terminal quoting and symlink source", function()
  local fx = new_fixture()
  local family = 'Font & "Quote" \\ Name'
  fx:stub("fc-list", "printf '%s\\n' 'Font & \"Quote\" \\ Name'")
  H.write(fx.base .. "/original.toml", '[font.normal]\nfamily = "Before"\n')
  local alacritty = fx.config .. "/alacritty/alacritty.toml"
  H.mkdirp(fx.config .. "/alacritty")
  H.symlink(fx.base .. "/original.toml", alacritty)
  local fontconf = fx.config .. "/fontconfig/fonts.conf"
  H.mkdirp(fx.config .. "/fontconfig")
  H.write(fontconf, "<fontconfig><!--user settings--><dir>/extra/fonts</dir></fontconfig>")
  fx:call("font-set", { family })
  H.eq(H.read(fx.base .. "/original.toml"), '[font.normal]\nfamily = "Before"\n')
  H.eq(H.toml_decode(H.read(alacritty)).font.normal.family, family)
  local xml = H.read(fx.config .. "/fontconfig/conf.d/99-tamlinux-monospace.conf")
  local edit_text = xml:match("<edit.->%s*<string>(.-)</string>")
  H.not_nil(edit_text, "edit string")
  edit_text = edit_text:gsub("&amp;", "&"):gsub("&lt;", "<"):gsub("&gt;", ">")
    :gsub("&quot;", '"'):gsub("&apos;", "'")
  H.eq(edit_text, family)
  H.contains(H.read(fontconf), "<!--user settings-->")
  H.contains(H.read(fontconf), "<dir>/extra/fonts</dir>")
  fx:call("font-set", { "missing" }, { success = false })
  local journals = H.find(fx.state .. "/tamlinux/settings-recovery", "manifest.json")
  local found_symlink = false
  for _, m in ipairs(journals) do
    if H.read(m):find("symlink", 1, true) then found_symlink = true end
  end
  H.ok(found_symlink and #journals >= 1)
end)

T("branding reset edit cancel and failed conversion", function()
  local fx = new_fixture()
  local dest = fx.config .. "/tamlinux/branding/about.txt"
  H.mkdirp(fx.config .. "/tamlinux/branding")
  H.write(dest, "user logo")
  fx:stub("tam-transcode-ascii", "exit 7")
  fx:call("branding-about", { "image", "bad.png" }, { success = false })
  H.eq(H.read(dest), "user logo")
  fx:stub("tam-file-select", "exit 0")
  fx:call("branding-about", { "image" })
  H.eq(H.read(dest), "user logo")
  fx:call("branding-about", { "reset" })
  H.eq(H.read(dest), "TAMLINUX\n")
end)

T("font changes inline alacritty families and can change again", function()
  local fx = new_fixture()
  fx:stub("fc-list", "printf '%s\\n' 'Selected Font' 'Other Font'")
  local terminal = fx.config .. "/alacritty/alacritty.toml"
  H.mkdirp(fx.config .. "/alacritty")
  H.write(terminal, '[font]\nnormal = { family = "Before" }\nbold = { family = "Before" }\n')
  fx:call("font-set", { "Selected Font" })
  fx:call("font-set", { "Other Font" })
  local data = H.toml_decode(H.read(terminal))
  H.eq(data.font.normal.family, "Other Font")
  H.eq(data.font.bold.family, "Other Font")
end)

T("malformed fontconfig restores terminal writes", function()
  local fx = new_fixture()
  fx:stub("fc-list", "printf 'Selected Font\\n'")
  local terminal = fx.config .. "/alacritty/alacritty.toml"
  H.mkdirp(fx.config .. "/alacritty")
  H.write(terminal, '[font.normal]\nfamily = "Before"\n')
  local fontconf = fx.config .. "/fontconfig/fonts.conf"
  H.mkdirp(fx.config .. "/fontconfig")
  H.write(fontconf, "broken XML")
  fx:call("font-set", { "Selected Font" }, { success = false })
  H.eq(H.read(terminal), '[font.normal]\nfamily = "Before"\n')
  H.eq(H.read(fontconf), "broken XML")
  H.ok(not H.exists(fx.config .. "/fontconfig/conf.d/99-tamlinux-monospace.conf"))
end)

T("picker preload keeps its images and does not lock readers", function()
  local fx = new_fixture()
  fx:stub("tam-menu-images", 'test -d "${@: -1}"; printf "%s" "${@: -1}"')
  local r = fx:call("switcher", { "--preload" })
  local previews = r.out:gsub("%s+$", "")
  H.ok(H.isdir(previews))
  for _, name in ipairs(H.listdir(previews)) do
    H.ok(H.exists(previews .. "/" .. name))
  end
  H.eq(fx:call("current").out, "Tokyo Night\n")
end)

T("font package install refuses inherited or failed resolution", function()
  local fx = new_fixture()
  local command = ROOT .. "/src/commands/tam-pkg-add/tam-pkg-add"
  for _, output in ipairs({ "omarchy some-font", "extra omarchy-settings", "extra linux-omarchy" }) do
    fx:stub("pacman", "if [[ $1 == -Q ]]; then exit 1; fi; printf '%s\\n' '" .. output .. "'")
    fx:stub("pkexec", 'touch "' .. fx.base .. '/privileged"; exit 99')
    local r = H.run({ command, "ttf-example" }, { env = fx.env, timeout = 5 })
    H.ne(r.code, 0)
    H.ok(not H.exists(fx.base .. "/privileged"))
  end
  fx:stub("pacman", "exit 7")
  local r = H.run({ command, "ttf-example" }, { env = fx.env, timeout = 5 })
  H.eq(r.code, 7)
  H.ok(not H.exists(fx.base .. "/privileged"))
end)

T("asset default menu has owned names and fonts", function()
  local menu = H.read(ROOT .. "/src/desktop/menu/default.jsonc")
  H.contains(menu, '"iconFont":"Tamlinux Icons"')
  for _, name in ipairs({ "theme-install", "theme-bg-install", "branding-about", "launch-about" }) do
    H.not_contains(menu, "omarchy-" .. name)
  end
  H.not_contains(H.read(ASSETS .. "/fastfetch.json"):lower(), "omarchy")
end)

T("background selection and offline sync rebuild derived state", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local selection = H.json_decode(H.read(fx.current .. "/background.selection"))
  H.eq(selection.format, 1)
  H.eq(selection.kind, "theme")
  H.eq(selection.theme, "tokyo-night")
  local personal_dir = fx.config .. "/tamlinux/backgrounds/tokyo-night"
  H.mkdirp(personal_dir)
  local personal_img = personal_dir .. "/custom.png"
  H.write(personal_img, "\x89PNG\r\n\x1a\ncustom")
  fx:call("bg-set", { personal_img })
  selection = H.json_decode(H.read(fx.current .. "/background.selection"))
  local home = fx.base .. "/home"
  local expected
  if personal_img:sub(1, #home) == home then
    expected = { format = 1, kind = "home", path = personal_img:sub(#home + 2) }
  else
    expected = { format = 1, kind = "path", path = personal_img }
  end
  H.eq(selection, expected)
  -- Simulate restoring portable state without derived current/theme or current/background.
  H.rmtree(fx.current .. "/theme")
  os.remove(fx.current .. "/background")
  local gruvbox_bg = H.listdir(ASSETS .. "/themes/gruvbox/backgrounds")[1]
  H.write(fx.current .. "/background.selection",
    H.json_encode({ format = 1, kind = "theme", theme = "gruvbox", file = gruvbox_bg }) .. "\n")
  H.write(fx.current .. "/theme.name", "gruvbox\n")
  fx:call("initialize")
  H.ok(H.isfile(fx.current .. "/theme/colors.toml"))
  H.ok(H.islink(fx.current .. "/background"))
  H.ok(H.isfile(H.readlink(fx.current .. "/background")))
  H.eq(H.readlink(fx.current .. "/background"):match("([^/]*)$"), gruvbox_bg)
  selection = H.json_decode(H.read(fx.current .. "/background.selection"))
  -- initialize --sync rebuilds even when current/theme already exists.
  H.rmtree(fx.state .. "/tamlinux/theme-generations")
  H.mkdirp(fx.state .. "/tamlinux")
  H.write(fx.state .. "/tamlinux/shell.toml", "[font]\nbase-size = 15\n")
  fx:call("initialize", { "--sync" })
  H.ok(H.isfile(fx.current .. "/theme/colors.toml"))
  local payload = payload_of(fx)
  H.eq(payload.style.fontBaseSize, 15)
  H.eq(H.readlink(fx.current .. "/background"):match("([^/]*)$"), gruvbox_bg)
  H.eq(H.json_decode(H.read(fx.current .. "/background.selection")), selection)
end)

T("offline sync restores personal background without derived state", function()
  local fx = new_fixture()
  fx:call("set", { "tokyo-night" })
  local personal_img = fx.base .. "/home/pictures/custom.png"
  H.mkdirp(fx.base .. "/home/pictures")
  H.write(personal_img, "\x89PNG\r\n\x1a\ncustom")
  fx:call("bg-set", { personal_img })
  local selection = H.json_decode(H.read(fx.current .. "/background.selection"))
  H.rmtree(fx.current .. "/theme")
  os.remove(fx.current .. "/background")
  fx:call("initialize")
  H.eq(H.readlink(fx.current .. "/background"), personal_img)
  H.eq(H.json_decode(H.read(fx.current .. "/background.selection")), selection)
end)

local function personal_and_theme_backgrounds(fx)
  fx:call("set", { "tokyo-night" })
  -- A personal image sorts before the theme's own by full path.
  local personal = fx.config .. "/tamlinux/backgrounds/tokyo-night/1-personal.jpg"
  H.mkdirp(fx.config .. "/tamlinux/backgrounds/tokyo-night")
  H.write(personal, "\xff\xd8\xff\xe0personal")
  local names = H.listdir(fx.current .. "/theme/backgrounds")
  return personal, names
end

T("offline sync keeps shown background over stale selection", function()
  local fx = new_fixture()
  local personal, names = personal_and_theme_backgrounds(fx)
  local chosen = names[#names]
  fx:call("bg-set", { fx.current .. "/theme/backgrounds/" .. chosen })
  H.write(fx.current .. "/background.selection", H.json_encode(
    { format = 1, kind = "theme", theme = "tamarack-light", file = "tamarack.png" }) .. "\n")
  fx:call("initialize", { "--sync" })
  H.eq(H.readlink(fx.current .. "/background"):match("([^/]*)$"), chosen)
  H.eq(H.json_decode(H.read(fx.current .. "/background.selection")),
    { format = 1, kind = "theme", theme = "tokyo-night", file = chosen })
  fx:call("initialize", { "--sync" })
  H.eq(H.readlink(fx.current .. "/background"):match("([^/]*)$"), chosen)
end)

T("offline sync honours a restored selection over the shown image", function()
  local fx = new_fixture()
  local personal, names = personal_and_theme_backgrounds(fx)
  fx:call("bg-set", { fx.current .. "/theme/backgrounds/" .. names[#names] })
  -- A rollback restores the earlier, still-valid selection.
  H.write(fx.current .. "/background.selection", H.json_encode(
    { format = 1, kind = "theme", theme = "tokyo-night", file = names[2] }) .. "\n")
  fx:call("initialize", { "--sync" })
  H.eq(H.readlink(fx.current .. "/background"):match("([^/]*)$"), names[2])
end)

T("offline sync without a shown image uses the theme first", function()
  local fx = new_fixture()
  local personal, names = personal_and_theme_backgrounds(fx)
  os.remove(fx.current .. "/background")
  H.symlink(fx.base .. "/missing.jpg", fx.current .. "/background")
  H.write(fx.current .. "/background.selection", H.json_encode(
    { format = 1, kind = "theme", theme = "tokyo-night", file = "missing.jpg" }) .. "\n")
  fx:call("initialize", { "--sync" })
  H.eq(H.readlink(fx.current .. "/background"):match("([^/]*)$"), names[1])
  H.ne(H.readlink(fx.current .. "/background"), personal)
end)
