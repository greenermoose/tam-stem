--- Fcitx5-only XCompose restart helper (KB27).
local H = require("harness")

local ROOT = H.ROOT
local HELPER = ROOT .. "/src/commands/tam-restart-xcompose/tam-restart-xcompose"
local ARCH = ROOT .. "/arch/keyboard-input.md"

local T = H.suite("test_restart_xcompose")

T("script has valid bash syntax and documents Fcitx5-only role", function()
  local r = H.run({ "bash", "-n", HELPER }, { timeout = 15 })
  H.eq(r.code, 0, r.err)
  local body = H.read(HELPER)
  H.contains(body, "Fcitx5-only")
  H.contains(body, "tam-fcitx5.service")
  H.ok(not body:find("home.nix", 1, true), "stale home.nix reference")
end)

T("architecture doc records Fcitx5-only role", function()
  local doc = H.read(ARCH)
  H.contains(doc, "tam-restart-xcompose")
  H.contains(doc, "Fcitx5")
end)
