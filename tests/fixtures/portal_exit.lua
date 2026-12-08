-- Decide whether the proof must kill the Hyprland portal before it exits.
--
-- xdg-desktop-portal-hyprland before 1.5.0 can segfault during exit() and leave a
-- core dump, even when the proof passed. Upstream change 443 in 1.5.0 is expected
-- to fix it, so from that version the proof lets the portal exit normally.

local P = require("tam_stem.posix")

local M = {
  PORTAL = "/usr/lib/xdg-desktop-portal-hyprland",
  FIRST_CLEAN_VERSION = { 1, 5, 0 },
}

function M.installed_version_text(env)
  local ok, r = pcall(P.run, { M.PORTAL, "--version" }, { env = env, timeout = 5 })
  if not ok or not r then return "" end
  return r.stdout or ""
end

function M.exits_cleanly(version_text)
  local maj, min, pat = tostring(version_text):match("%f[%w]v?(%d+)%.(%d+)%.(%d+)%f[%W]")
  if not maj then return false end
  maj, min, pat = tonumber(maj), tonumber(min), tonumber(pat)
  local f = M.FIRST_CLEAN_VERSION
  if maj ~= f[1] then return maj > f[1] end
  if min ~= f[2] then return min > f[2] end
  return pat >= f[3]
end

return M
