# B2: changing DNS does nothing

- **Status:** Fix available
- **Severity:** medium
- **Affected versions:** 0.3.17 and earlier
- **Fixed in:** 0.3.18
- **Reported:** 2026-12-25, found while checking menu commands
- **Found by:**

## What happens

Choosing a DNS provider in the menu or the network panel changes nothing.
In a terminal, `tam-dns Cloudflare` stops with
`cannot open .../share/tamlinux/native/dns_recovery.lua`.

## What should happen

The chosen DNS servers are used, on every supported system.

## Steps to reproduce

Install Tamlinux with Grow and run `tam-dns Cloudflare`.

## Cause

Three separate faults:

1. `tam-dns` installed its helper in `share/tamlinux/native`. Grow deletes
   that folder after it has staged the system files.
2. On OpenRC and runit it asked `systemctl` about NetworkManager and
   systemd-resolved, and stopped when there was no answer.
3. NetworkManager refuses DNS servers for a protocol a connection turns off.
   One saved connection with IPv6 off stopped Cloudflare and Google halfway,
   and `tam-dns` then named the new provider although nothing had changed.

## Fix and verification

The helper is in `share/tamlinux/dns`. Without systemd, `nmcli` says whether
NetworkManager runs and nothing is written for systemd-resolved. A protocol
that is off gets no servers. Tests are in `tests/test_dns_recovery.lua` and
`tests/test_product_install.lua`; the container checks are in
[W55](../work/W55-dns-helper). Not yet checked in a build Fred runs.
