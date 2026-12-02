# P01 - Extract workstation stem and tools into tam-stem

- **Phase:** PH01
- **Status:** Complete on `dev` (`0.1.0`).

## Goal

Separate all executable workstation programs, desktop shell, plugins, themes,
session scripts, and C utilities (`tam-file-select`, `tam-journal`) into
`tam-stem` so that:

- `tamlinux` holds only cultivar version pins and delivery records.
- `tam-bud` holds everything needed to grow a scion onto a rootstock.
- `tamlinux-tools` and `tamlinux-packages` can be retired cleanly.

## Acceptance

- `tam-idol/tools/idol-check` passes on `tam-stem`.
- All 9 native C commands build cleanly against `libtam`.
- `make check-tools`, `make check-install`, and desktop suites pass.
- `tam-bud` builds and stages `tam-stem` from `tamlinux/components.lock`.
