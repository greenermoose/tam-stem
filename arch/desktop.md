# From console to desktop

```mermaid
flowchart TD
    A[Local foreground VT] --> B[tam-desktop]
    B --> C[tam-pane-session]
    C --> D[tam-pane]
    C --> E[Session services]
    E --> F[tam-dock]
    E --> G[Capture portal]
```

The [console entry](../src/desktop/session/desktop) comes from tam-stem.
It looks for tam-pane-session on PATH and can fall back to the installed
sibling. tam-twig supplies that launcher, session configuration, menus,
dock startup, plugins and the capture portal. tam-pane manages Wayland
surfaces and input focus. See [keyboard input](keyboard-input.md).

## Installed resources

[install-stem.lua](../src/desktop/install-stem.lua) assembles shared data
under the selected prefix. DESTDIR redirects writes during staging.

* share/tamlinux contains assets and themes, session helpers, browser and
  native integration, skills, shell and GnuPG defaults, console templates
  and nftables templates. The defaults have a separate apply helper.
* The installer writes cultivar metadata, welcome text and tool locations
  for capture and provider programs. A recorded tool path alone does not
  establish that the program is installed.
* Icon and emoji fonts go through the font installation tree. Service
  templates substitute the final prefix, keeping staging paths out of units.
* Workshop examples ship through the command Makefile from src/share/workshops.

For a missing resource, compare the staged tree with the relevant installer
before inspecting the session that consumes it.
