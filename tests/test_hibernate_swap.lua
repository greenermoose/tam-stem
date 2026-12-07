--- Hibernate-time zram drain hook: drains only before hibernating, restores after.
local H = require("harness")

local ROOT = H.ROOT
local HOOK = ROOT .. "/src/desktop/native/defaults/root/usr/lib/systemd/system-sleep/tam-hibernate-swap"
local HEADER = "Filename\t\t\t\tType\t\tSize\t\tUsed\t\tPriority\n"
local GIB = 1048576 -- KiB

local FAKES = {
  -- Succeeds by removing the device from the fake /proc/swaps, or fails and
  -- leaves it there the way an interrupted kernel swapoff does.
  swapoff = [===[
echo "swapoff $*" >> "$CALLS"
[[ ${SWAPOFF_FAILS:-0} == 1 ]] && exit 1
[[ ${SWAPOFF_HANGS:-0} == 1 ]] && sleep 180
awk -v dev="$1" '$1 != dev' "$TAMLINUX_SWAPS_PATH" > "$TAMLINUX_SWAPS_PATH.new"
mv "$TAMLINUX_SWAPS_PATH.new" "$TAMLINUX_SWAPS_PATH"
[[ -n ${SYSTEMD_FRAGMENT:-} ]] && touch "$TAMLINUX_RUN_PATH/header-reset"
exit 0
]===],
  swapon = [===[
echo "swapon $*" >> "$CALLS"
[[ ${SWAPON_FAILS:-0} == 1 ]] && exit 1
[[ -e $TAMLINUX_RUN_PATH/header-reset ]] && exit 1
prio=-2
[[ $* == *--priority* ]] && prio=$3
printf '%s partition 29630864 0 %s\n' "${!#}" "$prio" >> "$TAMLINUX_SWAPS_PATH"
]===],
  systemctl = [===[
if [[ $1 == show ]]; then
  [[ ${SYSTEMD_SHOW_FAILS:-0} == 1 ]] && exit 1
  if [[ $* == *--property=FragmentPath* ]]; then
    printf '%s' "${SYSTEMD_FRAGMENT:-}"
    exit 0
  fi
  if [[ $* == *--property=LoadState* ]]; then
    [[ ${SYSTEMD_SETUP_SHOW_FAILS:-0} == 1 ]] && exit 1
    printf '%s' "${SYSTEMD_SETUP_LOAD_STATE:-loaded}"
    exit 0
  fi
  if [[ $* == *--property=ActiveState* ]]; then
    [[ ${SYSTEMD_STATE_SHOW_FAILS:-0} == 1 ]] && exit 1
    unit="${!#}"
    if [[ $unit == systemd-zram-setup@* ]]; then
      printf 'ActiveState=%s\nJob=%s\nControlPID=%s\n' \
        "${SYSTEMD_SETUP_ACTIVE_STATE:-failed}" \
        "${SYSTEMD_SETUP_JOB:-}" \
        "${SYSTEMD_SETUP_CONTROL_PID:-0}"
    else
      printf 'ActiveState=%s\nJob=%s\nControlPID=%s\n' \
        "${SYSTEMD_SWAP_ACTIVE_STATE:-inactive}" \
        "${SYSTEMD_SWAP_JOB:-}" \
        "${SYSTEMD_SWAP_CONTROL_PID:-0}"
    fi
    exit 0
  fi
  exit 1
fi
echo "systemctl $*" >> "$CALLS"
case $1 in
  stop)
    [[ ${SYSTEMD_STOP_FAILS:-0} == 1 ]] && exit 1
    [[ ${SYSTEMD_STOP_HANGS:-0} == 1 ]] && sleep 180
    for arg in "${@:2}"; do
      if [[ $arg == dev-zram*.swap ]]; then
        name=${arg#dev-}; name=${name%.swap}
        mkdir -p "$TAMLINUX_SYS_BLOCK_PATH/$name"
        printf '0\n' > "$TAMLINUX_SYS_BLOCK_PATH/$name/initstate"
      fi
    done
    exit 0
    ;;
  reset-failed)
    [[ ${SYSTEMD_RESET_FAILED_FAILS:-0} == 1 ]] && exit 1
    exit 0
    ;;
  start)
    [[ ${SYSTEMD_START_FAILS:-0} == 1 ]] && exit 1
    [[ ${SYSTEMD_START_HANGS:-0} == 1 ]] && sleep 180
    dev=${2#dev-}; name=${dev%.swap}; dev=/dev/$name
    initstate_file="$TAMLINUX_SYS_BLOCK_PATH/$name/initstate"
    # Model the manager waiting for the device unit of a removed device.
    if [[ ! -e $TAMLINUX_SYS_BLOCK_PATH/$name ]] &&
      ! awk -v dev="$dev" 'NR > 1 && $1 == dev { f = 1 } END { exit !f }' "$TAMLINUX_SWAPS_PATH"; then
      [[ ${SYSTEMD_START_MISSING_OK:-0} == 1 ]] || sleep 180
    fi
    # Model zram-generator failing with EBUSY when initstate=1 on an inactive device.
    if ! awk -v dev="$dev" 'NR > 1 && $1 == dev { f = 1 } END { exit !f }' "$TAMLINUX_SWAPS_PATH"; then
      if [[ -r $initstate_file && $(<"$initstate_file") == 1 ]]; then
        exit 1
      fi
    fi
    [[ ${SYSTEMD_START_NO_SWAP:-0} == 1 ]] && exit 0
    # Model the manager waiting for generator teardown and formatting a
    # fresh header before enabling the generated swap unit.
    rm -f "$TAMLINUX_RUN_PATH/header-reset"
    mkdir -p "$TAMLINUX_SYS_BLOCK_PATH/$name"
    printf '1\n' > "$initstate_file"
    awk -v dev="$dev" '$1 != dev' "$TAMLINUX_SWAPS_PATH" > "$TAMLINUX_SWAPS_PATH.new"
    mv "$TAMLINUX_SWAPS_PATH.new" "$TAMLINUX_SWAPS_PATH"
    printf '%s partition 29630864 0 %s\n' "$dev" "${SYSTEMD_PRIORITY:-100}" >> "$TAMLINUX_SWAPS_PATH"
    ;;
  *)
    exit 1
    ;;
esac
]===],
  -- Like util-linux 2.42: --reset also hot-removes the device; --find prints
  -- the lowest unused device, hot-adding a missing one uninitialized.
  zramctl = [===[
echo "zramctl $*" >> "$CALLS"
case $1 in
  --reset)
    [[ ${ZRAMCTL_FAILS:-0} == 1 ]] && exit 1
    rm -rf "$TAMLINUX_SYS_BLOCK_PATH/${2#/dev/}"
    ;;
  --find)
    [[ ${ZRAMCTL_FIND_FAILS:-0} == 1 ]] && exit 1
    for ((i = 0; ; i++)); do
      dir="$TAMLINUX_SYS_BLOCK_PATH/zram$i"
      if [[ ! -e $dir ]]; then
        mkdir -p "$dir"
        printf '0\n' > "$dir/initstate"
        echo "/dev/zram$i"
        exit 0
      fi
      if [[ -r $dir/initstate && $(<"$dir/initstate") == 0 ]]; then
        echo "/dev/zram$i"
        exit 0
      fi
    done
    ;;
  *)
    exit 1
    ;;
esac
exit 0
]===],
  logger = [===[
shift 2; [[ $1 == -- ]] && shift
echo "$*" >> "$LOG"
]===],
}

local T = H.suite("test_hibernate_swap")

local S
local function setup()
  local tmp = H.tmpdir("hibernate-swap")
  S = { tmp = tmp, bin = tmp .. "/bin" }
  H.mkdirp(S.bin)
  for name, body in pairs(FAKES) do
    H.write(S.bin .. "/" .. name, "#!/bin/bash\n" .. body)
    H.chmod("755", S.bin .. "/" .. name)
  end
  S.swaps = tmp .. "/swaps"
  S.run_dir = tmp .. "/run"
  H.mkdirp(S.run_dir)
  S.sys_block = tmp .. "/sys_block"
  H.mkdirp(S.sys_block)
  S.calls = tmp .. "/calls"
  S.log = tmp .. "/log"
end

local function set_initstate(name, value)
  name = name or "zram0"
  value = value or "1"
  local dir = S.sys_block .. "/" .. name
  H.mkdirp(dir)
  H.write(dir .. "/initstate", value .. "\n")
end

local function initstate(name)
  local path = S.sys_block .. "/" .. (name or "zram0") .. "/initstate"
  if not H.isfile(path) then return nil end
  return (H.read(path):gsub("%s+$", ""))
end

local function write_swaps(...)
  local rows = { ... }
  local out = { HEADER }
  for _, row in ipairs(rows) do
    out[#out + 1] = string.format("%s\t%s\t%d\t%d\t%d\n",
      row[1], row[2], row[3], row[4], row[5])
  end
  H.write(S.swaps, table.concat(out))
end

local function hook(args, action, extra)
  local env = {
    PATH = S.bin .. ":" .. (os.getenv("PATH") or "/usr/bin"),
    TAMLINUX_SWAPS_PATH = S.swaps,
    TAMLINUX_RUN_PATH = S.run_dir,
    TAMLINUX_SYS_BLOCK_PATH = S.sys_block,
    CALLS = S.calls,
    LOG = S.log,
  }
  if action then env.SYSTEMD_SLEEP_ACTION = action end
  if extra then for k, v in pairs(extra) do env[k] = v end end
  local argv = { HOOK }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  local r = H.run(argv, { env = env, timeout = 80 })
  H.eq(r.code, 0, "hook " .. table.concat(args, " ") .. ": " .. r.err .. r.out)
  return r
end

local function calls_made()
  if not H.isfile(S.calls) then return {} end
  return H.splitlines(H.read(S.calls))
end

local function logged()
  if not H.isfile(S.log) then return "" end
  return H.read(S.log)
end

local function state_path() return S.run_dir .. "/tamlinux-hibernate-swap" end

local function standard_swaps(zram_used, disk_used)
  zram_used = zram_used or 7 * GIB
  disk_used = disk_used or 0
  write_swaps(
    { "/swap/swapfile", "file", 28 * GIB, disk_used, 0 },
    { "/dev/zram0", "partition", 28 * GIB, zram_used, 100 })
end

T("hook is executable bash", function()
  setup()
  local mode = H.stat_mode(HOOK)
  H.ok(tonumber(mode, 8) % 2 == 1 or (tonumber(mode, 8) % 8) >= 4, mode)
  H.ok(H.read(HOOK):sub(1, 12) == "#!/bin/bash\n", "shebang")
end)

T("drains before the hibernate leg and restores after", function()
  setup()
  standard_swaps()
  hook({ "pre", "suspend-then-hibernate" }, "hibernate")
  H.eq(calls_made(), { "swapoff /dev/zram0" })
  H.eq(H.read(state_path()), "/dev/zram0 100\n")
  H.not_contains(H.read(S.swaps), "/dev/zram0")
  H.contains(logged(), "drained 7.0 GiB from /dev/zram0")
  H.contains(logged(), "disk swap now holds 0.0 GiB")

  hook({ "post", "suspend-then-hibernate" }, "hibernate")
  local calls = calls_made()
  local tail = {}
  for i = 2, #calls do tail[#tail + 1] = calls[i] end
  H.eq(tail, { "swapon --discard --priority 100 /dev/zram0" })
  H.ok(not H.exists(state_path()))
  H.contains(H.read(S.swaps), "/dev/zram0")
end)

T("plain hibernate and hybrid sleep drain", function()
  setup()
  for _, second in ipairs({ "hibernate", "hybrid-sleep" }) do
    standard_swaps()
    os.remove(S.calls)
    hook({ "pre", second }, nil)
    H.eq(calls_made(), { "swapoff /dev/zram0" }, second)
    hook({ "post", second }, nil)
    H.ok(not H.exists(state_path()), second)
  end
end)

T("suspend leg leaves zram alone", function()
  setup()
  standard_swaps()
  hook({ "pre", "suspend-then-hibernate" }, "suspend")
  hook({ "pre", "suspend" }, nil)
  H.eq(calls_made(), {})
  H.ok(not H.exists(state_path()))
end)

T("ambiguous suspend-then-hibernate without action does not drain", function()
  setup()
  standard_swaps()
  hook({ "pre", "suspend-then-hibernate" }, nil)
  H.eq(calls_made(), {})
end)

T("fallback suspend after failed hibernate restores first", function()
  setup()
  standard_swaps()
  hook({ "pre", "suspend-then-hibernate" }, "hibernate")
  hook({ "pre", "suspend-then-hibernate" }, "suspend-after-failed-hibernate")
  H.eq(calls_made(), { "swapoff /dev/zram0", "swapon --discard --priority 100 /dev/zram0" })
  H.ok(not H.exists(state_path()))
end)

T("skips when disk swap would pass eighty percent", function()
  setup()
  standard_swaps(20 * GIB, 3 * GIB)
  hook({ "pre", "hibernate" }, nil)
  H.eq(calls_made(), {})
  H.ok(not H.exists(state_path()))
  H.contains(logged(), "left zram on: moving its 20.0 GiB would fill disk swap past 80%")
end)

T("skips without disk swap", function()
  setup()
  write_swaps({ "/dev/zram0", "partition", 28 * GIB, GIB, 100 })
  hook({ "pre", "hibernate" }, nil)
  H.eq(calls_made(), {})
  H.contains(logged(), "no disk swap is active")
end)

T("nothing to do without zram", function()
  setup()
  write_swaps({ "/swap/swapfile", "file", 28 * GIB, 0, 0 })
  hook({ "pre", "hibernate" }, nil)
  hook({ "post", "hibernate" }, nil)
  H.eq(calls_made(), {})
  H.eq(logged(), "")
end)

T("empty zram is still turned off so reclaim goes to disk", function()
  setup()
  standard_swaps(0)
  hook({ "pre", "hibernate" }, nil)
  H.eq(calls_made(), { "swapoff /dev/zram0" })
end)

T("interrupted drain keeps zram on and post does not add it twice", function()
  setup()
  standard_swaps()
  hook({ "pre", "hibernate" }, nil, { SWAPOFF_FAILS = "1" })
  H.contains(logged(), "stopped draining /dev/zram0 after")
  H.contains(logged(), "with 7.0 GiB still in it; hibernating anyway")
  hook({ "post", "hibernate" }, nil)
  H.eq(calls_made(), { "swapoff /dev/zram0" })
  H.ok(not H.exists(state_path()))
end)

T("second copy in the same sleep does not drain again", function()
  setup()
  standard_swaps()
  H.write(state_path(), "/dev/zram0 100\n")
  hook({ "pre", "hibernate" }, nil)
  H.eq(calls_made(), {})
end)

T("failed restore retains state and post retries", function()
  setup()
  standard_swaps()
  hook({ "pre", "hibernate" }, nil)
  hook({ "post", "hibernate" }, nil, { SWAPON_FAILS = "1" })
  H.eq(H.read(state_path()), "/dev/zram0 100\n")
  H.not_contains(H.read(S.swaps), "/dev/zram0")
  H.contains(logged(), "retained")
  hook({ "post", "hibernate" }, nil)
  H.contains(H.read(S.swaps), "/dev/zram0")
  H.ok(not H.exists(state_path()))
  H.eq(calls_made(), { "swapoff /dev/zram0",
    "swapon --discard --priority 100 /dev/zram0",
    "swapon --discard --priority 100 /dev/zram0" })
end)

T("suspend pre retries failed restore without draining again", function()
  setup()
  standard_swaps()
  hook({ "pre", "hibernate" }, nil)
  hook({ "post", "hibernate" }, nil, { SWAPON_FAILS = "1" })
  hook({ "pre", "suspend" }, nil)
  H.contains(H.read(S.swaps), "/dev/zram0")
  H.ok(not H.exists(state_path()))
  local n = 0
  for _, c in ipairs(calls_made()) do
    if c:sub(1, 7) == "swapoff" then n = n + 1 end
  end
  H.eq(n, 1)
end)

local MANAGED = { SYSTEMD_FRAGMENT = "/run/systemd/generator/dev-zram0.swap" }

local function managed(extra)
  local e = {}
  for k, v in pairs(MANAGED) do e[k] = v end
  if extra then for k, v in pairs(extra) do e[k] = v end end
  return e
end

T("generator reset is restored through swap unit", function()
  setup()
  for _, action in ipairs({ "post", "suspend-after-failed-hibernate" }) do
    standard_swaps()
    set_initstate("zram0", "1")
    os.remove(S.calls)
    hook({ "pre", "hibernate" }, nil, managed())
    H.ok(H.exists(S.run_dir .. "/header-reset"), action)
    H.eq(initstate("zram0"), "0", action)
    if action == "post" then
      hook({ "post", "hibernate" }, nil, managed())
    else
      hook({ "pre", "suspend-then-hibernate" }, action, managed())
    end
    H.eq(calls_made(), {
      "swapoff /dev/zram0",
      "systemctl stop dev-zram0.swap systemd-zram-setup@zram0.service",
      "systemctl start dev-zram0.swap",
    }, action)
    H.ok(not H.exists(state_path()), action)
    H.contains(H.read(S.swaps), "/dev/zram0", action)
    H.ok(not H.exists(S.run_dir .. "/header-reset"), action)
    H.eq(initstate("zram0"), "1", action)
  end
end)

T("generator start failure keeps state for retry", function()
  setup()
  standard_swaps()
  hook({ "pre", "hibernate" }, nil, managed())
  hook({ "post", "hibernate" }, nil, managed({ SYSTEMD_START_FAILS = "1" }))
  H.eq(H.read(state_path()), "/dev/zram0 100\n")
  H.not_contains(H.read(S.swaps), "/dev/zram0")
  hook({ "post", "hibernate" }, nil, managed())
  H.ok(not H.exists(state_path()))
  H.not_contains(table.concat(calls_made(), "\n"), "swapon")
end)

T("successful manager command requires active swap and saved priority", function()
  setup()
  for _, extra in ipairs({ { SYSTEMD_START_NO_SWAP = "1" }, { SYSTEMD_PRIORITY = "50" } }) do
    standard_swaps()
    os.remove(state_path())
    hook({ "pre", "hibernate" }, nil, managed())
    hook({ "post", "hibernate" }, nil, managed(extra))
    H.ok(H.exists(state_path()))
    H.contains(logged(), "could not verify")
    hook({ "post", "hibernate" }, nil, managed())
    H.ok(not H.exists(state_path()))
  end
end)

T("manager query failure never races raw swapon", function()
  setup()
  standard_swaps()
  hook({ "pre", "hibernate" }, nil, managed())
  hook({ "post", "hibernate" }, nil, managed({ SYSTEMD_SHOW_FAILS = "1" }))
  H.ok(H.exists(state_path()))
  H.eq(calls_made(), {
    "swapoff /dev/zram0",
    "systemctl stop dev-zram0.swap systemd-zram-setup@zram0.service",
  })
end)

T("pre drain skips stop when swapoff fails", function()
  setup()
  standard_swaps()
  set_initstate("zram0", "1")
  hook({ "pre", "hibernate" }, nil, managed({ SWAPOFF_FAILS = "1" }))
  H.eq(calls_made(), { "swapoff /dev/zram0" })
  H.eq(initstate("zram0"), "1")
end)

local function install_fast_timeout(expected_min, expected_max, actual_seconds)
  actual_seconds = actual_seconds or "1"
  local real_timeout = "/usr/bin/timeout"
  local seen = S.tmp .. "/timeout-seen"
  local wrapper = S.bin .. "/timeout"
  H.write(wrapper, "#!/bin/bash\n"
    .. "opts=()\n"
    .. "while [[ $# -gt 0 && $1 == -* ]]; do\n"
    .. '  opts+=("$1")\n'
    .. "  shift\n"
    .. "done\n"
    .. 'budget="$1"\n'
    .. "shift\n"
    .. 'printf \'%s\\n\' "$budget" >> ' .. H.q(seen) .. "\n"
    .. "if (( budget < " .. expected_min .. " || budget > " .. expected_max .. " )); then\n"
    .. '  echo "unexpected timeout budget: $budget" >&2\n'
    .. "  exit 99\n"
    .. "fi\n"
    .. 'exec ' .. H.q(real_timeout) .. ' "${opts[@]}" ' .. H.q(actual_seconds) .. ' "$@"\n')
  H.chmod("755", wrapper)
  return seen
end

T("pre drain stop failure or timeout logs and continues", function()
  setup()
  standard_swaps()
  set_initstate("zram0", "1")
  hook({ "pre", "hibernate" }, nil, managed({ SYSTEMD_STOP_FAILS = "1" }))
  H.contains(logged(), "could not finish stopping systemd-zram-setup@zram0.service")
  H.eq(initstate("zram0"), "1")

  standard_swaps()
  os.remove(state_path())
  os.remove(S.log)
  local seen = install_fast_timeout(5, 60)
  local started = H.now()
  hook({ "pre", "hibernate" }, nil, managed({ SYSTEMD_STOP_HANGS = "1" }))
  local elapsed = H.now() - started
  H.greater_eq(elapsed, 0.9)
  H.less(elapsed, 10)
  H.contains(table.concat(H.splitlines(H.read(seen)), "\n"), "10")
  H.contains(logged(), "could not finish stopping systemd-zram-setup@zram0.service")
end)

T("post resets stuck initialized device and retries start", function()
  setup()
  -- Simulate an interrupted pre-hibernate reset: swap off, initstate=1, setup unit failed.
  write_swaps({ "/swap/swapfile", "file", 28 * GIB, 0, 0 })
  set_initstate("zram0", "1")
  H.write(state_path(), "/dev/zram0 100\n")
  hook({ "post", "hibernate" }, nil, managed())
  H.eq(calls_made(), {
    "systemctl start dev-zram0.swap",
    "zramctl --reset /dev/zram0",
    "zramctl --find",
    "systemctl reset-failed dev-zram0.swap systemd-zram-setup@zram0.service",
    "systemctl start dev-zram0.swap",
  })
  H.contains(logged(), "recreated removed /dev/zram0")
  H.contains(logged(), "reset stuck /dev/zram0 before retrying dev-zram0.swap")
  H.contains(logged(), "turned /dev/zram0 back on at priority 100")
  H.ok(not H.exists(state_path()))
  H.contains(H.read(S.swaps), "/dev/zram0")
end)

T("post never resets when swap active or uninitialized or unit busy", function()
  setup()
  local cases = {
    { "swap_active", true, "1", { SYSTEMD_START_FAILS = "1" } },
    { "initstate_zero", false, "0", { SYSTEMD_START_FAILS = "1" } },
    { "setup_deactivating", false, "1", { SYSTEMD_SETUP_ACTIVE_STATE = "deactivating" } },
    { "setup_activating", false, "1", { SYSTEMD_SETUP_ACTIVE_STATE = "activating" } },
    { "setup_has_job", false, "1", { SYSTEMD_SETUP_JOB = "42" } },
    { "setup_has_control_pid", false, "1", { SYSTEMD_SETUP_CONTROL_PID = "999" } },
    { "swap_deactivating", false, "1", { SYSTEMD_SWAP_ACTIVE_STATE = "deactivating" } },
    { "state_query_fails", false, "1", { SYSTEMD_STATE_SHOW_FAILS = "1" } },
  }
  for _, c in ipairs(cases) do
    local label, active_swap, init_val, extra = c[1], c[2], c[3], c[4]
    os.remove(S.calls)
    os.remove(S.log)
    if active_swap then
      standard_swaps(0)
    else
      write_swaps({ "/swap/swapfile", "file", 28 * GIB, 0, 0 })
    end
    set_initstate("zram0", init_val)
    H.write(state_path(), "/dev/zram0 100\n")
    hook({ "post", "hibernate" }, nil, managed(extra))
    H.eq(calls_made(), { "systemctl start dev-zram0.swap" }, label)
    H.ok(H.exists(state_path()), label)
  end
end)

T("post retains state if zramctl reset fails", function()
  setup()
  write_swaps({ "/swap/swapfile", "file", 28 * GIB, 0, 0 })
  set_initstate("zram0", "1")
  H.write(state_path(), "/dev/zram0 100\n")
  hook({ "post", "hibernate" }, nil, managed({ ZRAMCTL_FAILS = "1" }))
  H.eq(calls_made(), {
    "systemctl start dev-zram0.swap",
    "zramctl --reset /dev/zram0",
  })
  H.ok(H.exists(state_path()))
  H.eq(initstate("zram0"), "1")
end)

T("post recreates a removed device before starting its swap unit", function()
  setup()
  -- 2026-12-07: the reset removed zram0 and every later restore waited
  -- 30 s for a device that never came back, with user.slice frozen.
  write_swaps({ "/swap/swapfile", "file", 28 * GIB, 0, 0 })
  H.write(state_path(), "/dev/zram0 100\n")
  local started = H.now()
  hook({ "post", "hibernate" }, nil, managed())
  H.less(H.now() - started, 10)
  H.eq(calls_made(), { "zramctl --find", "systemctl start dev-zram0.swap" })
  H.contains(logged(), "recreated removed /dev/zram0")
  H.contains(logged(), "turned /dev/zram0 back on at priority 100")
  H.ok(not H.exists(state_path()))
  H.contains(H.read(S.swaps), "/dev/zram0")
end)

T("post fails fast when a removed device cannot be recreated", function()
  setup()
  write_swaps({ "/swap/swapfile", "file", 28 * GIB, 0, 0 })
  H.write(state_path(), "/dev/zram0 100\n")
  local started = H.now()
  hook({ "post", "hibernate" }, nil, managed({ ZRAMCTL_FIND_FAILS = "1" }))
  H.less(H.now() - started, 10)
  H.eq(calls_made(), { "zramctl --find" })
  H.contains(logged(), "could not recreate removed /dev/zram0")
  H.contains(logged(), "could not verify /dev/zram0")
  H.eq(H.read(state_path()), "/dev/zram0 100\n")
  hook({ "post", "hibernate" }, nil, managed())
  H.ok(not H.exists(state_path()))
end)

T("post never starts a removed device's unit on another device", function()
  setup()
  write_swaps({ "/swap/swapfile", "file", 28 * GIB, 0, 0 })
  set_initstate("zram0", "0")
  H.write(state_path(), "/dev/zram1 100\n")
  hook({ "post", "hibernate" }, nil, managed())
  H.eq(calls_made(), { "zramctl --find" })
  H.contains(logged(), "zramctl --find gave /dev/zram0")
  H.ok(H.exists(state_path()))
  H.ok(initstate("zram1") == nil)
end)

T("reset that removes the device recreates it before retrying start", function()
  setup()
  write_swaps({ "/swap/swapfile", "file", 28 * GIB, 0, 0 })
  set_initstate("zram0", "1")
  H.write(state_path(), "/dev/zram0 100\n")
  hook({ "post", "hibernate" }, nil, managed({ ZRAMCTL_FIND_FAILS = "1" }))
  H.eq(calls_made(), {
    "systemctl start dev-zram0.swap",
    "zramctl --reset /dev/zram0",
    "zramctl --find",
  })
  H.ok(H.exists(state_path()))
  H.ok(initstate("zram0") == nil)
  hook({ "post", "hibernate" }, nil, managed())
  H.ok(not H.exists(state_path()))
  H.contains(H.read(S.swaps), "/dev/zram0")
end)

T("existing retry state clears after manager already restored swap", function()
  setup()
  standard_swaps(0)
  H.write(state_path(), "/dev/zram0 100\n")
  hook({ "post", "hibernate" }, nil, { SYSTEMD_FRAGMENT = "/run/systemd/generator/dev-zram0.swap" })
  H.ok(not H.exists(state_path()))
  H.eq(calls_made(), { "systemctl start dev-zram0.swap" })
  local count = 0
  for line in (H.read(S.swaps) .. "\n"):gmatch("(.-)\n") do
    if line:find("/dev/zram0", 1, true) then count = count + 1 end
  end
  H.eq(count, 1)
end)

T("real timeout bounds generator restore and retains retry state", function()
  setup()
  standard_swaps()
  hook({ "pre", "hibernate" }, nil, managed())
  local seen = install_fast_timeout(25, 30)
  local started = H.now()
  hook({ "post", "hibernate" }, nil, managed({ SYSTEMD_START_HANGS = "1" }))
  local elapsed = H.now() - started
  H.greater_eq(elapsed, 0.9)
  H.less(elapsed, 10)
  H.ok(H.exists(seen) and H.read(seen):gsub("%s+", "") ~= "")
  H.ok(H.exists(state_path()))
  H.not_contains(H.read(S.swaps), "/dev/zram0")
  os.remove(S.bin .. "/timeout")
  hook({ "post", "hibernate" }, nil, managed())
  H.ok(not H.exists(state_path()))
end)

T("negative kernel priority is restored without requesting it", function()
  setup()
  write_swaps(
    { "/swap/swapfile", "file", 28 * GIB, 0, -2 },
    { "/dev/zram0", "partition", 28 * GIB, GIB, -3 })
  hook({ "pre", "hibernate" }, nil)
  hook({ "post", "hibernate" }, nil)
  H.eq(calls_made(), { "swapoff /dev/zram0", "swapon --discard /dev/zram0" })
end)

T("real timeout stops drain and keeps zram on", function()
  setup()
  standard_swaps()
  local seen = install_fast_timeout(55, 60)
  local started = H.now()
  hook({ "pre", "hibernate" }, nil, { SWAPOFF_HANGS = "1" })
  local elapsed = H.now() - started
  H.greater_eq(elapsed, 0.9)
  H.less(elapsed, 10)
  H.ok(H.exists(seen) and H.read(seen):gsub("%s+", "") ~= "")
  H.contains(logged(), "stopped draining /dev/zram0")
  H.contains(logged(), "with 7.0 GiB still in it")
  H.contains(H.read(S.swaps), "/dev/zram0")
  os.remove(S.bin .. "/timeout")
  hook({ "post", "hibernate" }, nil)
  H.eq(calls_made(), { "swapoff /dev/zram0" })
  H.ok(not H.exists(state_path()))
end)
