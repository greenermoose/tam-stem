# B16: tam-workshop reads past a word list

- **Status:** Fix available
- **Severity:** low
- **Affected versions:** 0.3.29 to 0.3.36
- **Fixed in:** 0.3.37
- **Reported:** 2026-12-29, found in review by Claude Code
- **Found by:** R1

## What happens

An empty name in a design's `screen.json` makes tam-workshop read past the
end of a string. The message is usually right all the same.

## What should happen

The name is refused without reading further.

## Steps to reproduce

Run `tam-workshop check` on a design with `{"": 1}`, in a build with
AddressSanitizer.

## Cause

An empty name matches everywhere, so the search for a whole word went on
past the end. The length was looked at only afterwards.

## Fix and verification

Fixed in `f106b7d`. Test: `tests/test_text.lua` in tam-workshop. Only a
sanitizer build shows the difference.
Not yet checked in a build Fred runs.
