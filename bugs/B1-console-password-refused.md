# B1: the right password is refused on a text console

- **Status:** Fix available
- **Severity:** high
- **Affected versions:** 0.3.15 and earlier
- **Fixed in:** 0.3.16
- **Reported:** 2026-12-23, seen in an Arch virtual machine
- **Found by:**

## What happens

On a text console on Arch, `tam-pkg-add` asks for the password, then
refuses the right one with `Not authorized`. The journal says
`No session for cookie`.

## What should happen

The right password is accepted, as on the desktop.

## Steps to reproduce

Log in on a text console as a user in `wheel` and run `pkexec id -un`.
Seen with polkit 128-1.

## Cause

Likely: pkexec's own text prompt runs as root, while systemd's polkit helper
expects the answer from the user. Not checked in polkit's source.

## Fix and verification

Commit `f956ce4` adds `tam-pkexec`, which starts `pkttyagent` as the user on
a console, and uses it in six commands. Tests are in `tests/test_pkexec.lua`.
The console checks are in [W53](../work/W53-console-password). Not yet
checked in a build Fred runs.
