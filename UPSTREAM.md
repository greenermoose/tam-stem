# Upstream sources and field surveys

`tam-stem` holds the workstation commands, standalone C utilities
(`tam-file-select`, `tam-journal`), themes, and shared templates extracted
from `tamlinux` and `tamlinux-tools`. The desktop shell, `fred.*` plugins,
session launchers and session commands moved on to `tam-twig` in D303,
carrying their inline attribution and license files.

## Code ancestry

- `tam-file-select` and `tam-journal`: original C17 code written for
  Tamlinux against `libtam` / `libtam-portal`.
- Ported desktop commands, icons, and shell defaults carry their inline
  attribution and license files under `src/commands/` and `src/desktop/`
  (including `src/desktop/assets/LICENSE-omarchy` and
  `src/desktop/user-defaults/LICENSE-bash`).
