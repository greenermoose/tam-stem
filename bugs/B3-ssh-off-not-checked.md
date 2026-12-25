# B3: SSH is reported off while it still runs

- **Status:** Fix available
- **Severity:** high
- **Affected versions:** 0.3.18 and earlier
- **Fixed in:** 0.3.19
- **Reported:** 2026-12-25, found while checking menu commands
- **Found by:**

## What happens

Remove > Security > SSHD, or `tam-remove-security-sshd`, ends with "The SSH
server has been disabled and its firewall port closed", whatever happened.
A mistyped password can leave the server running.

## What should happen

The command says the server is off only when it is, and says what it did to
the firewall.

## Steps to reproduce

Run `tam-remove-security-sshd` with SSH on and let `sudo` refuse you, or run
it on a system without systemd.

## Cause

The command hid the error from `systemctl` and went on. The closing line was
fixed text. It also claimed a closed port when nftables runs the firewall,
which the command leaves alone, and when there is no firewall.

## Fix and verification

The command asks systemd for the state afterwards. If the server runs, will
start at boot, or systemd gives no answer, it says so, stops with status 1
and leaves the firewall and keys alone. It also turns off `sshd.socket`.
Tests: `tests/test_remove_sshd.lua`. Real runs: [W56](../work/W56-ssh-message).
