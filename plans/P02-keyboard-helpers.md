# P02 — Keyboard helpers

**Status** — Planned, 0.3.22. Next: KB27, which can start: tam-twig KB20
is done.

## Goal

Keep only the keyboard helper commands that something still uses.

## Slices

One prompt does one slice. Take the first `todo` slice whose needs are done.
The [slice
order](https://github.com/greenermoose/tamlinux/blob/dev/plans/P40-keyboard-actions.md#slice-order)
covers the other repositories. If other work has taken a version, use the
next free one and keep the KB number.

### KB27 — Retire or keep the XCompose helper (0.3.22)

- **Status:** todo
- **Who:** agent
- **Needs:** KB20
- **Claim:** src/commands/tam-restart-xcompose/, Makefile, tests/,
  arch/keyboard-input.md
- **Do:** The helper restarts Fcitx5. Search every repo for callers. If the
  Fcitx5 choice still uses it, keep it and document that. Otherwise remove
  it and its references.
- **Check:** make test and make check-install.
- **Done when:** The helper is either gone with no callers, or documented as
  Fcitx5 only.

## Dependencies, risks and open points

tam-twig owns the menu entry that calls the helper. Fcitx5 users still
need a restart after editing `~/.XCompose`, so do not remove it blindly.
