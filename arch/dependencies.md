# Dependencies by consumer

Use the command Makefiles for compiler flags, library checks and minimum
versions. The root build uses Make, a C compiler and pkg-config. Set
LIBTAM_PREFIX when the desired libtam installation is outside the default
search path. Keep the headers and libraries from the same build.

| Consumer | Dependency and purpose |
| --- | --- |
| Boot, journal, launchers and meter | libtam for process, file, parsing and string operations. Boot queries journalctl. Meter reads Linux procfs and sysfs. |
| tam-open | libmagic identifies MIME types. libtam handles local file URLs, UTF-8 and launching. Available applications determine the fallback order. |
| tam-monitor | libtam-display and its session library coordinate DRM, VT and session access. The build selects libsystemd or libelogind. |
| tam-file-select | libtam-portal and D-Bus reach a desktop file chooser. |
| tam-fb-png | Linux framebuffer definitions describe pixels. libpng encodes output. |
| tam-workshop | libtam-tui, actions, VTE and keymap support terminal interaction and child panes. Linux event descriptors carry wakeups and file changes. |

Lua 5.5 runs the data installer and tests. The test harness loads shared
Lua modules, including ffi. Shell and Lua commands also use external tools
specific to their job. Check the caller and its tests for required tools
before treating a missing optional viewer as a build failure.

The rootstock supplies ecosystem packages. Grow supplies pinned Tamlinux
components. The [installation map](desktop.md) shows where their resources
meet. Vendored source under src/desktop/vendor has its own build metadata.
