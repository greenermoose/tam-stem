---
name: tamlinux
description: >-
  Inspect Tamlinux system status and health, or customize its tam-pane desktop,
  tam-dock bar, themes, displays and keybindings. Discover
  tam and tam-* commands and distinguish packaged defaults from user overrides.
  Replaces the Omarchy desktop skill on Tamlinux installations.
---

# Tamlinux desktop

Tamlinux supplies the desktop and user tools on an Arch Linux host.
`tam-desktop` starts tam-pane in a systemd user session. The native tam-dock
service supplies the bar, menu and panels. Check installed versions and running
processes rather than inferring ownership from an inherited logo or filename.

## Establish the effective installation

- Inspect the active installation manifest under `/var/lib/tamlinux/`
  and run `tam grow verify` as the normal user. Check `tam grow status`
  for the previous digest and protected 0.7.27 anchor before an upgrade.
- Read `systemctl --user status tamlinux-dock.service` and its unit definition
  to identify the actual executable, package revision and resource paths.
- For a health report, inspect the relevant journal, compositor configuration
  errors and failed units. Report evidence and remaining uncertainty; do not
  restart the desktop, change settings or trigger sleep as part of inspection.
- Use `tam --help` and installed command help to discover available interfaces.
  Inspect a command before invoking it if its effect is unclear. Product
  executables use `tam` or `tam-*`; `fred-*` commands are personal additions.

## Boot, unlock and login are separate

A boot-menu choice selects the system. Disk unlock, text login, and optional
desktop launch are separate checks. Inspect the actual getty, session unit
and launcher before diagnosing a live host. Prepare a recorded rollback point
and obtain the user’s approval for a login or boot change.

## Configuration ownership

The source-installed runtime lives under `/usr/lib/tamlinux/current/`
(symlinked to `/usr/lib/tamlinux/versions/<manifest>/`). Resolve the actual
service and launch paths before editing. The user compositor configuration is
`$XDG_CONFIG_HOME/tamlinux/session/tam-pane.lua`.

Shell layout and settings live under `$XDG_CONFIG_HOME/tamlinux/shell/`.
Mutable selections live under `$XDG_STATE_HOME/tamlinux/`. Trace the relevant
reader and preserve existing selections before changing them. Use the product
checkout for packaged defaults, the recorded delivery for runtime changes,
and the user’s configuration for personal overrides.

## Verify and promote

For compositor changes, check the effective configuration and the session
journal after the requested reload. For dock changes, verify its journal,
the affected surface and the corresponding IPC action.
Preserve display geometry, user settings and later writes through recovery.
Static checks do not establish a successful physical login, boot or resume.

Develop changes in the owning source repository. A requested development
version does not authorize activation. Test installs an exact candidate with
a recorded way back; Run makes an accepted candidate the normal installation;
Release endorses that exact version. Each transition requires the user's
instruction. Boot, encrypted-root and package-removal work need a concrete
transaction and recovery record before execution. Follow repository-specific
instructions for concurrency, validation and promotion.
