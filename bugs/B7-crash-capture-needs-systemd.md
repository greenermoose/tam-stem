# B7: Crash Capture says enabled where no crash is announced

- **Status:** Fix available
- **Severity:** medium
- **Affected versions:** 0.3.22 and earlier
- **Fixed in:** 0.3.23
- **Reported:** 2026-12-25, found while checking menu commands
- **Found by:**

## What happens

On Alpine, Void and Gentoo, Trigger > Toggle > Crash Capture says "Crash
capture enabled", but no crash is ever announced.

## What should happen

The menu offers only what can work, and the command says why it cannot.

## Steps to reproduce

Run `tam-toggle-crash-capture` twice on one of those systems.

## Cause

The notices come from the crashes that systemd records. The command changed
its saved setting and gave its message without looking at the result, so it
could be wrong with systemd too.

## Fix and verification

`tam-twig` 0.4.60 shows the item only where systemd runs. The command stops
there with the reason, and keeps the setting. With systemd it says on or off
only when the watcher has followed. Tests: `tests/test_crash_capture.lua`.
The images are in [W60](../work/W60-crash-capture). Not yet checked in a
build Fred runs.

Crash notices on the other systems are in the [roadmap](../ROADMAP.md) under
Later.
