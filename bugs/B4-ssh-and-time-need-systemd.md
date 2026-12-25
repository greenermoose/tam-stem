# B4: SSHD and Update > Time fail without systemd

- **Status:** Fix available
- **Severity:** medium
- **Affected versions:** 0.3.19 and earlier
- **Fixed in:** 0.3.20
- **Reported:** 2026-12-25, found while checking menu commands
- **Found by:**

## What happens

On Alpine, Void and Gentoo, Update > Time and Setup > Security > SSHD stop
with an error. Remove > Security > SSHD never appears, although SSH is on.

## What should happen

They work on every supported system.

## Steps to reproduce

Run `tam-update-time` or `tam-setup-security-sshd` on one of those systems.

## Cause

The commands called `systemctl`, and became root with `sudo`, which those
systems do not install. The time command knew only systemd's time service.
SSH setup installed its package with Arch's `pacman`, even when SSH was
already there.

## Fix and verification

`tam-service` turns a service on or off under systemd, OpenRC or runit and
checks the result. The three commands use it and become root through
`tam-pkexec`. The menu item needs `tam-twig` 0.4.55. Tests:
`tests/test_service.lua` and `tests/test_sshd_and_time.lua`. Real runs are in
[W57](../work/W57-services). Not yet checked in a build Fred runs.
