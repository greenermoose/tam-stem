# B17: make in tam-boot or tam-meter cannot find libtam

- **Status:** Fix available
- **Severity:** low
- **Affected versions:** 0.3.36 and earlier
- **Fixed in:** 0.3.37
- **Reported:** 2026-12-29, found in review by Claude Code
- **Found by:** R1

## What happens

With libtam only in `~/.local`, make in either folder stops: "tam.h: No such
file or directory".

## What should happen

It builds, as the Makefile intends.

## Steps to reproduce

Unset `PKG_CONFIG_PATH` and run make in `src/commands/tam-boot` with GNU
Make 4.4.

## Cause

The folder of libtam was looked up again at each use. Since 4.4, make gives
exported variables to `$(shell)`, so the later lookups took another path
and found nothing to add.

## Fix and verification

Fixed in `3fcf655` and `1611dc2`: it is looked up once. Checked by building
both with the variable unset.
Not yet checked in a build Fred runs.
