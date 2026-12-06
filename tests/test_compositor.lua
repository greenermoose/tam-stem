--- Argv and source checks for the compositor facade. These tests do not run hyprctl.
local H = require("harness")

local ROOT = H.ROOT
local DESKTOP = ROOT .. "/src/desktop"
local DRIVER = ROOT .. "/tests/lua/compositor_driver.py"

local T = H.suite("test_compositor")

local function drv(spec, env_extra)
  local env = { COMPOSITOR_HOST_DIR = DESKTOP .. "/shell/host",
    PATH = os.getenv("PATH") or "/usr/bin" }
  if env_extra then for k, v in pairs(env_extra) do env[k] = v end end
  local r = H.run({ "python3", "-I", DRIVER }, { env = env,
    input = H.json_encode(spec), timeout = 30 })
  H.eq(r.code, 0, r.err .. r.out)
  local emitted = nil
  for line in (r.out .. "\n"):gmatch("(.-)\n") do
    if line:sub(1, 8) == "__EMIT__" then emitted = H.json_decode(line:sub(9)) end
  end
  H.not_nil(emitted, "driver emitted nothing: " .. r.out)
  return emitted
end

local function call(fn, args, kwargs, module)
  if type(kwargs) == "string" then module, kwargs = kwargs, nil end
  local spec = { op = "call", module = module or "commands", fn = fn, args = args or {} }
  if kwargs then spec.kwargs = kwargs end
  return drv(spec)
end

local function argv(fn, args, kwargs)
  local r = call(fn, args, kwargs)
  H.is_nil(r.error, fn .. ": " .. (r.message or ""))
  return r.ok
end

local function errclass(fn, args, kwargs)
  local r = call(fn, args, kwargs)
  H.not_nil(r.error, fn .. " should fail")
  return r
end

T("tam-pane rejects unsupported live monitor rules", function()
  local r = call("_tam_pane_commands", { "monitor-rule", { "DP-1", "disabled" } }, nil, "backend")
  H.eq(r.error, "CompositorCommandError")
end)

T("tam-pane desktop-cycle maps to desktop cycle IPC", function()
  local r = call("_tam_pane_commands", { "desktop-cycle", H.NULL }, nil, "backend")
  H.is_nil(r.error)
  H.eq(r.ok, { "desktop cycle" })
  local argv_r = call("argv_for", { "desktop-state", H.NULL }, nil, "backend")
  H.is_nil(argv_r.error)
  H.eq(argv_r.ok, { "tam-pane", "msg", "desktop" })
  local mv_stay = call("_tam_pane_commands", { "move-window", { 7, false } }, nil, "backend")
  H.is_nil(mv_stay.error)
  H.eq(mv_stay.ok, { "dispatch tag move 7" })
  local mv_follow = call("_tam_pane_commands", { "move-window", { 3, true } }, nil, "backend")
  H.is_nil(mv_follow.error)
  H.eq(mv_follow.ok, { "dispatch tag move 3", "dispatch tag view 3" })
end)

T("tam-pane monitor readback preserves disabled outputs", function()
  local lines = { "monitor\tname=DP-1\tenabled=0\tdpms=0",
    "monitor\tname=DP-2\tenabled=1\tdpms=0" }
  local result = call("_tam_pane_monitors_json", { lines }, nil, "backend")
  H.is_nil(result.error)
  local monitors = H.json_decode(result.ok)
  H.eq(monitors[1].disabled, true)
  H.eq(monitors[2].disabled, false)
  H.eq(monitors[2].dpmsStatus, false)
end)

T("read commands are fixed", function()
  H.eq(argv("binds_argv"), { "/usr/bin/hyprctl", "binds" })
  H.eq(argv("devices_argv"), { "/usr/bin/hyprctl", "-j", "devices" })
  H.eq(argv("monitors_argv"), { "/usr/bin/hyprctl", "-j", "monitors" })
end)

T("focus and dpms commands", function()
  H.eq(argv("focus_workspace_argv", { 4 }),
    { "/usr/bin/hyprctl", "dispatch", 'hl.dsp.focus({ workspace = "4" })' })
  H.eq(argv("focus_output_argv", { "DP-1" }),
    { "/usr/bin/hyprctl", "dispatch", 'hl.dsp.focus({ monitor = "DP-1" })' })
  H.eq(argv("set_dpms_argv", { "HDMI-A-1", false }),
    { "/usr/bin/hyprctl", "dispatch", 'hl.dsp.dpms({ action = "off", monitor = "HDMI-A-1" })' })
  H.eq(argv("set_dpms_argv", { "eDP-1", "on" })[3],
    'hl.dsp.dpms({ action = "on", monitor = "eDP-1" })')
  H.eq(argv("set_dpms_fallback_argv", { "DP-1", false }),
    { "/usr/bin/hyprctl", "dispatch", "dpms", "off", "DP-1" })
end)

T("focus window by address", function()
  for _, address in ipairs({ "55d1c2a0", "0x55D1C2A0" }) do
    H.eq(argv("focus_window_argv", { address }),
      { "/usr/bin/hyprctl", "dispatch", 'hl.dsp.focus({ window = "address:0x55d1c2a0" })' },
      address)
  end
  for _, address in ipairs({ "", "0x", "zz", "0x" .. string.rep("f", 17), "1;rm" }) do
    H.eq(errclass("focus_window_argv", { address }).error, "CompositorCommandError", address)
  end
  H.eq(errclass("focus_window_argv", { 12 }).error, "CompositorCommandError")
  H.eq(errclass("focus_window_argv", { H.NULL }).error, "CompositorCommandError")
  for _, name in ipairs({ "Slack", "Google Chrome", "org.gnome.Nautilus", "c++-app" }) do
    H.eq(argv("require_app_name", { name }), name, name)
  end
  for _, name in ipairs({ "", " lead", '"x"', "a(b)", string.rep("a", 65), "x\n" }) do
    H.eq(errclass("require_app_name", { name }).error, "CompositorCommandError", name)
  end
  H.eq(errclass("require_app_name", { H.NULL }).error, "CompositorCommandError")
end)

T("rejects bad names and workspaces", function()
  for _, name in ipairs({ "", "DP-1;rm", "../x", "DP 1", string.rep("a", 65), "DP-1\n" }) do
    H.eq(errclass("focus_output_argv", { name }).error, "CompositorCommandError", name)
    H.eq(errclass("set_dpms_argv", { name, true }).error, "CompositorCommandError", name)
  end
  for _, ws in ipairs({ true, false, 0, 11, -1, "1", 1.5 }) do
    H.eq(errclass("focus_workspace_argv", { ws }).error, "CompositorCommandError",
      H.fmt(ws))
  end
  H.eq(errclass("set_dpms_argv", { "DP-1", "disable" }).error, "CompositorCommandError")
end)

T("keymap and monitor snapshot", function()
  local payload = { keyboards = {
    { name = "extra", active_keymap = "German" },
    { name = "main", main = true, active_keymap = "English (US)" },
  } }
  H.eq(argv("active_keymap", { payload }), "English (US)")
  H.eq(argv("active_keymap", { '{"keyboards": []}' }), "")
  local consts = drv({ op = "const", names = { "DEVICES_LIMIT" } })
  H.eq(argv("active_keymap", { string.rep("x", consts.DEVICES_LIMIT + 1) }), "")
end)

T("keyboards from devices", function()
  local payload = { keyboards = {
    { name = "power-button", layout = "us,de", active_keymap = "English (US)", active_layout_index = 0 },
    { name = "kbd", main = true, layout = "us,de", active_keymap = "German", active_layout_index = 1 },
    { name = "bad name", active_keymap = "x" },
    { name = "nl", active_keymap = "a\nb", active_layout_index = true },
    "not a board",
  } }
  H.eq(argv("keyboards_from", { payload }), {
    { name = "power-button", layout = "us,de", activeKeymap = "English (US)", activeLayoutIndex = 0, main = false },
    { name = "kbd", layout = "us,de", activeKeymap = "German", activeLayoutIndex = 1, main = true },
    { name = "nl", layout = nil, activeKeymap = "", activeLayoutIndex = 0, main = false },
  })
  local consts = drv({ op = "const", names = { "KEYBOARD_LIMIT", "DEVICES_LIMIT" } })
  local many = { keyboards = {} }
  for i = 1, consts.KEYBOARD_LIMIT + 4 do many.keyboards[i] = { name = "k" .. i } end
  H.eq(#argv("keyboards_from", { many }), consts.KEYBOARD_LIMIT)
  H.eq(argv("keyboards_from", { "not json" }), {})
  H.eq(argv("keyboards_from", { '{"keyboards": {}}' }), {})
  H.eq(argv("keyboards_from", { string.rep("x", consts.DEVICES_LIMIT + 1) }), {})
end)

T("switch keyboard layout", function()
  H.eq(argv("switch_keyboard_layout_argv", { "at-translated-set-2-keyboard" }),
    { "/usr/bin/hyprctl", "switchxkblayout", "at-translated-set-2-keyboard", "next" })
  for _, bad in ipairs({ "", "a b", "x;rm", string.rep("a", 65) }) do
    H.eq(errclass("switch_keyboard_layout_argv", { bad }).error, "CompositorCommandError", bad)
  end
  H.eq(errclass("switch_keyboard_layout_argv", { H.NULL }).error, "CompositorCommandError")
  H.eq(argv("bounded_description", { "HP\n22cwa" }), "HP 22cwa")
  H.eq(argv("bounded_description", { H.NULL }), "")
  local consts = drv({ op = "const", names = { "DESCRIPTION_LIMIT" } })
  H.eq(#argv("bounded_description", { string.rep("d", 200) }), consts.DESCRIPTION_LIMIT)
  H.eq(argv("snapshot_from_monitors", { {
    { name = "HDMI-A-1", focused = false, activeWorkspace = { id = 3 }, dpmsStatus = true },
    { name = "DP-1", focused = true, activeWorkspace = { id = 1 }, dpmsStatus = false },
    { name = "bad name", focused = false, activeWorkspace = { id = 9 } },
    { name = "DP-2", focused = false, activeWorkspace = { id = true } },
  } }), { names = { "DP-1", "DP-2", "HDMI-A-1" }, focused = "DP-1", workspaces = { 1, 3 } })
end)

T("module does not launch processes", function()
  local text = H.read(DESKTOP .. "/shell/host/compositor_commands.py")
  H.not_contains(text, "subprocess")
  H.not_contains(text, "os.system")
  H.not_contains(text, "Popen")
end)

T("helper reads and dispatch commands", function()
  H.eq(argv("monitors_all_argv"), { "/usr/bin/hyprctl", "monitors", "all", "-j" })
  H.eq(argv("active_workspace_argv"), { "/usr/bin/hyprctl", "activeworkspace", "-j" })
  H.eq(argv("reload_argv"), { "/usr/bin/hyprctl", "reload" })
  H.eq(argv("config_errors_argv"), { "/usr/bin/hyprctl", "configerrors" })
  H.eq(argv("rollinglog_argv"), { "/usr/bin/hyprctl", "rollinglog" })
  H.eq(argv("dispatch_focus_workspace_argv", { 28 }),
    { "/usr/bin/hyprctl", "dispatch", 'hl.dsp.focus({ workspace = "28" })' })
  H.eq(argv("focus_workspace_fallback_argv", { 4 }),
    { "/usr/bin/hyprctl", "dispatch", "workspace", "4" })
  H.eq(argv("move_window_argv", { 6, false }),
    { "/usr/bin/hyprctl", "dispatch", 'hl.dsp.window.move({ workspace = "6", follow = false })' })
  H.eq(argv("move_window_fallback_argv", { 6, true }),
    { "/usr/bin/hyprctl", "dispatch", "movetoworkspace", "6" })
  H.eq(argv("move_workspace_argv", { "DP-1" }),
    { "/usr/bin/hyprctl", "dispatch", 'hl.dsp.workspace.move({ monitor = "DP-1" })' })
  H.eq(argv("move_workspace_fallback_argv", { 4, "HDMI-A-1" }),
    { "/usr/bin/hyprctl", "dispatch", "moveworkspacetomonitor", "4", "HDMI-A-1" })
  H.eq(argv("focus_output_fallback_argv", { "DP-2" }),
    { "/usr/bin/hyprctl", "dispatch", "focusmonitor", "DP-2" })
end)

T("output workspace action is bounded and has no focus fallback", function()
  H.eq(argv("select_output_workspace_argv", { 160, "DP-1" }),
    { "/usr/bin/hyprctl", "dispatch",
      'hl.dsp.workspace.select({ workspace = "160", monitor = "DP-1" })' })
  for _, ws in ipairs({ 0, 161, true, "special:1", "2; exit" }) do
    H.eq(errclass("select_output_workspace_argv", { ws, "DP-1" }).error,
      "CompositorCommandError", H.fmt(ws))
  end
  H.eq(errclass("select_output_workspace_argv", { 5, 'DP-1";exit' }).error,
    "CompositorCommandError")
  H.eq(argv("batch_argv", { { { __tuple__ = { "select-output-workspace",
    { __tuple__ = { 6, "HDMI-A-1" } } } } } }),
    { "/usr/bin/hyprctl", "--batch",
      'dispatch hl.dsp.workspace.select({ workspace = "6", monitor = "HDMI-A-1" })' })
end)

T("batch is built from named steps", function()
  H.eq(argv("batch_argv", { {
    { __tuple__ = { "focus-output", "DP-2" } },
    { __tuple__ = { "focus-workspace", 4 } },
    { __tuple__ = { "move-workspace", "DP-1" } },
  } }), { "/usr/bin/hyprctl", "--batch",
    'dispatch hl.dsp.focus({ monitor = "DP-2" }); '
    .. 'dispatch hl.dsp.focus({ workspace = "4" }); '
    .. 'dispatch hl.dsp.workspace.move({ monitor = "DP-1" })' })
  H.eq(errclass("batch_argv", { {} }).error, "CompositorCommandError")
  H.eq(errclass("batch_argv", { { { __tuple__ = { "dispatch", "workspace" } } } }).error,
    "CompositorCommandError")
  local consts = drv({ op = "const", names = { "BATCH_LIMIT", "DISPATCH_WORKSPACE_MAX" } })
  local steps = {}
  for i = 1, consts.BATCH_LIMIT + 1 do
    steps[i] = { __tuple__ = { "focus-workspace", 4 } }
  end
  H.eq(errclass("batch_argv", { steps }).error, "CompositorCommandError")
  H.eq(errclass("focus_workspace_argv", { 11 }).error, "CompositorCommandError")
  H.eq(errclass("dispatch_focus_workspace_argv", { consts.DISPATCH_WORKSPACE_MAX + 1 }).error,
    "CompositorCommandError")
end)

T("named workspace move does not depend on focus", function()
  H.eq(argv("move_named_workspace_argv", { 5, "DP-1" }),
    { "/usr/bin/hyprctl", "dispatch", 'hl.dsp.workspace.move({ workspace = "5", monitor = "DP-1" })' })
  H.eq(argv("batch_argv", { {
    { __tuple__ = { "move-workspace-to", { __tuple__ = { 2, "DP-1" } } } },
    { __tuple__ = { "move-workspace-to", { "3", "HDMI-A-1" } } },
  } }), { "/usr/bin/hyprctl", "--batch",
    'dispatch hl.dsp.workspace.move({ workspace = "2", monitor = "DP-1" }); '
    .. 'dispatch hl.dsp.workspace.move({ workspace = "3", monitor = "HDMI-A-1" })' })
  for _, bad in ipairs({
    { __tuple__ = { 0, "DP-1" } }, { __tuple__ = { 99999, "DP-1" } },
    { __tuple__ = { true, "DP-1" } }, { __tuple__ = { 2, 'DP-1" })' } },
    { __tuple__ = { 2 } }, "2,DP-1",
  }) do
    H.eq(errclass("batch_argv", { { { __tuple__ = { "move-workspace-to", bad } } } }).error,
      "CompositorCommandError", H.fmt(bad))
  end
  H.eq(errclass("batch_argv", { { { __tuple__ = { "move-workspace-to", H.NULL } } } }).error,
    "CompositorCommandError")
end)

T("monitor rule fields are bounded", function()
  H.eq(argv("monitor_rule_text", { "DP-1" },
    { disabled = false, mode = "2560x1440@59.951", position = "1280x0", scale = 1, transform = 0 }),
    'hl.monitor({ output = "DP-1", mode = "2560x1440@59.951", '
    .. 'position = "1280x0", scale = 1, transform = 0, disabled = false })')
  H.eq(argv("monitor_rule_argv", { "HDMI-A-1" }, { disabled = true }),
    { "/usr/bin/hyprctl", "eval", 'hl.monitor({ output = "HDMI-A-1", disabled = true })' })
  for _, mode in ipairs({ "1920x1080@60", "preferred", "1920x1080@60Hz" }) do
    argv("require_mode", { mode })
  end
  for _, bad in ipairs({ "preferred;rm", "1920x1080", "auto", "1920x1080@60 Hz", "" }) do
    H.eq(errclass("require_mode", { bad }).error, "CompositorCommandError", bad)
  end
  H.eq(errclass("monitor_rule_text", { "DP-1" },
    { disabled = false, mode = "preferred", position = "1 0", scale = 1 }).error,
    "CompositorCommandError")
end)

local function brun(action, payload, opts)
  opts = opts or {}
  local spec = { op = "backend_run", action = action, payload = payload,
    env = opts.env or {}, responses = opts.responses or {} }
  if opts.timeout ~= nil then spec.timeout = opts.timeout end
  return drv(spec)
end

T("output targeted action records without touching a compositor", function()
  local r = brun("select-output-workspace", { 5, "DP-1" })
  H.eq(r.ok, true)
  H.eq(r.result.stdout, "recorded\n")
  H.eq(r.calls, {})
  H.eq(drv({ op = "argv_for", action = "select-output-workspace", payload = { 5, "DP-1" } }),
    { ok = argv("select_output_workspace_argv", { 5, "DP-1" }) })
  H.eq(drv({ op = "argv_for", action = "select-output-workspace", payload = { true, "DP-1" } }).error,
    "CompositorCommandError")
end)

T("reads run and mutations record", function()
  local recorded = { returncode = 0, stdout = "{}\n", stderr = "" }
  local r = brun("workspaces", nil, { responses = { recorded } })
  H.eq(r.calls[1].args[1], { "/usr/bin/hyprctl", "-j", "workspaces" })
  r = brun("monitors", nil, { responses = { recorded } })
  H.eq(r.calls[1].args[1], { "/usr/bin/hyprctl", "-j", "monitors" })
  H.eq(r.calls[1].env.PATH, "/usr/bin")
  H.is_nil(r.calls[1].env.HOME)
  local dpms_argv = argv("set_dpms_argv", { "DP-1", "off" })
  r = brun("dpms", { "DP-1", "off" }, { responses = { recorded } })
  H.eq(r.calls, {})
  H.eq(r.result.returncode, 0)
  H.eq(r.result.stdout, "recorded\n")
  H.eq(r.result.args, dpms_argv)
end)

T("live mutation uses the fixed argv", function()
  local r = brun("reload", nil, {
    env = { TAMLINUX_COMPOSITOR_LIVE_ACTIONS = "1" },
    responses = { { returncode = 0, stdout = "ok\n", stderr = "" } },
  })
  H.eq(#r.calls, 1)
  H.eq(r.calls[1].args[1], argv("reload_argv"))
end)

T("placement remaining budget can shorten but not extend backend timeout", function()
  local r = brun("monitors", nil, {
    timeout = 0.25,
    responses = { { returncode = 0, stdout = "[]", stderr = "" } },
  })
  H.eq(r.calls[1].timeout, 0.25)
  r = brun("monitors", nil, {
    timeout = 90.0,
    responses = { { returncode = 0, stdout = "[]", stderr = "" } },
  })
  H.eq(r.calls[1].timeout, 2.0)
end)

T("backend rejects unknown operations", function()
  local r = brun("dispatch", { "workspace", "1" })
  H.eq(r.error, "CompositorCommandError")
end)
