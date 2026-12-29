# B9: tam-boot prints uninitialized text as a date

- **Status:** Fix available
- **Severity:** low
- **Affected versions:** 0.3.36 and earlier
- **Fixed in:** 0.3.37
- **Reported:** 2026-12-29, found in review by Codex
- **Found by:** R1

## What happens

`tam-boot list` can show stray characters as the date of a boot whose line
has none.

## What should happen

The date is left out.

## Steps to reproduce

Run `tam-boot list` with `TAM_BOOT_LIST_FILE` set to
`tests/fixtures/undated.txt`.

## Cause

The date buffer was used without being set.

## Fix and verification

Fixed in `3fcf655`. Test: `tests/test_boot.c` in tam-boot.
Not yet checked in a build Fred runs.
