# B5: Passwordless Sudo and Fido2 are offered where they cannot work

- **Status:** Fix available
- **Severity:** medium
- **Affected versions:** 0.3.20 and earlier
- **Fixed in:** 0.3.21
- **Reported:** 2026-12-25, found while checking menu commands
- **Found by:**

## What happens

On Alpine, Void and Gentoo, both items in Setup > Security always fail.
Passwordless Sudo also prints "CRITICAL: Could not remove" a rule that it
never made. On every system, it could say ENABLED or DISABLED after `sudo`
had refused.

## What should happen

The menu offers only what can work. The commands say what is missing and
claim only what they have done.

## Steps to reproduce

Run `tam-sudo-passwordless` on a system without `sudo`, or let `sudo` refuse
the password.

## Cause

Both need `sudo`. Passwordless Sudo also needs `systemd-run`, and Fido2 needs
Arch's `pacman`. Nothing checked for them, or whether `sudo` had worked.

## Fix and verification

`tam-twig` 0.4.56 hides each item unless both of its programs are there. The
commands stop at once with the reason. `tam-sudo-passwordless` checks each
step. Tests: `tests/test_sudo_items.lua`. The images are in
[W58](../work/W58-sudo-items). Not yet checked in a build Fred runs.
