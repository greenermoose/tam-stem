--- Effective boot-provider resume hooks; no suspend or boot mutation.
local H = require("harness")

local ROOT = H.ROOT
local SCRIPT = ROOT .. "/src/commands/tam-hibernation-available/tam-hibernation-available"

local T = H.suite("test_hibernation_available")

local function function_text()
  local source = H.read(SCRIPT)
  local start_pat = "resume_configured() {"
  local stop_pat = "\nif (( SWAPSIZE > HIBERNATION_IMAGE_SIZE )) && resume_configured;"
  local s = source:find(start_pat, 1, true)
  assert(s, "resume_configured not found")
  local e = source:find(stop_pat, 1, true)
  assert(e, "resume_configured end not found")
  return source:sub(s, e - 1)
end

local FN = function_text()

local function resume_configured(env)
  local r = H.run({ "bash", "-c", FN .. "\nresume_configured" }, { env = env })
  return r.code == 0, r
end

T("effective hooks and explicit override", function()
  local tmp = H.tmpdir("resume")
  local conf = tmp .. "/mkinitcpio.conf"
  local dir = tmp .. "/conf.d"
  H.mkdirp(dir)
  local cmdline = tmp .. "/cmdline"
  local base_env = H.full_env({
    TAM_KERNEL_CMDLINE = cmdline,
    TAM_MKINITCPIO_CONF = conf,
    TAM_MKINITCPIO_CONF_DIR = dir,
  })
  base_env.TAM_RESUME_CONF = nil
  local cases = {
    { "resume hook", "root=x resume=UUID=x", "HOOKS=(base resume)", {}, true },
    { "systemd hook", "resume=UUID=x", "HOOKS=(base systemd)", {}, true },
    { "no device", "root=x", "HOOKS=(systemd)", {}, false },
    { "empty device", "resume=", "HOOKS=(resume)", {}, false },
    { "no hook", "resume=x", "HOOKS=(base udev)", {}, false },
    { "dropin removes hook", "resume=x", "HOOKS=(systemd)", { ["a.conf"] = "HOOKS=(base)" }, false },
    { "last dropin wins", "resume=x", "HOOKS=(base)", { ["a.conf"] = "HOOKS=(base)", ["z.conf"] = "HOOKS=(resume)" }, true },
    { "word boundaries", "noresume=x", "HOOKS=(systemd)", {}, false },
    { "hook boundaries", "resume=x", "HOOKS=(notresume)", {}, false },
  }
  for _, c in ipairs(cases) do
    local label, boot, main, dropins, expected = c[1], c[2], c[3], c[4], c[5]
    for _, name in ipairs(H.listdir(dir)) do os.remove(dir .. "/" .. name) end
    H.write(conf, main)
    H.write(cmdline, boot)
    for name, content in pairs(dropins) do H.write(dir .. "/" .. name, content) end
    local env = H.full_env({
      TAM_KERNEL_CMDLINE = cmdline,
      TAM_MKINITCPIO_CONF = conf,
      TAM_MKINITCPIO_CONF_DIR = dir,
    })
    env.TAM_RESUME_CONF = nil
    local ok, r = resume_configured(env)
    H.eq(ok, expected, label .. " stderr: " .. r.err)
  end
  local marker = tmp .. "/explicit"
  H.write(marker, "")
  for _, c in ipairs({ { marker, true }, { tmp .. "/absent", false } }) do
    local env = H.full_env({
      TAM_KERNEL_CMDLINE = cmdline,
      TAM_MKINITCPIO_CONF = conf,
      TAM_MKINITCPIO_CONF_DIR = dir,
      TAM_RESUME_CONF = c[1],
    })
    local ok, _ = resume_configured(env)
    H.eq(ok, c[2], c[1])
  end
end)
