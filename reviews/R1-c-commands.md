# R1: The C commands of tam-stem

- **Date:** 2026-12-29
- **Reviewer:** Codex 0.180.0 with gpt-6.3-astra, then Claude Code 2.1.358
  with claude-opus-5-6
- **Revision:** `354f1b6`
- **Scope:** all 41 C files and 17 headers, with their callers, tests and
  Makefiles. Codex reviewed and split the code; Claude Code read the split
  code and the files that had not been read, and checked both.

## Summary

Ten defects, all fixed in 0.3.37. The most useful to know: `tam-boot` could
not look up any boot but the current one by ID or by `-1`, and
`tam-monitor` could not start again on a console after its worker was
killed. Three long files were divided; no command changed what it is for.

## Size

| File | Before | After |
| --- | ---: | ---: |
| tam-monitor/native-preview.c | 1268 | 512 |
| tam-workshop/panel.c | 907 | 647 |
| tam-open/tam-open.c | 903 | 534 |
| tam-workshop/text.c | 866 | 534 |

The tree went from 58 to 70 C files and headers, and from 11,837 to 11,954
lines, tests included. The longest is now `tam-workshop/panel.c`, at 647.
`tests/test_c_size.lua` keeps every one under 1,000.

## Findings

1. tam-boot cannot look up another boot (medium): [B8](../bugs/B8-boot-lookup.md)
2. tam-boot prints uninitialized text (low): [B9](../bugs/B9-boot-undated.md)
3. tam-meter counts guest time twice (low):
   [B10](../bugs/B10-meter-guest-time.md)
4. tam-meter divides by the wrong time (medium):
   [B11](../bugs/B11-meter-rates.md)
5. tam-open writes past an array (medium):
   [B12](../bugs/B12-open-long-editor.md)
6. Leaving the pager is reported as a failure (low):
   [B13](../bugs/B13-open-pager-quit.md)
7. A killed worker stops tam-monitor (medium):
   [B14](../bugs/B14-monitor-stale-socket.md)
8. wake --json can answer without JSON (low):
   [B15](../bugs/B15-monitor-wake-json.md)
9. tam-workshop reads past a word list (low):
   [B16](../bugs/B16-workshop-empty-name.md)
10. make in two commands cannot find libtam (low):
    [B17](../bugs/B17-make-finds-no-libtam.md)

Made stricter without a failure to show: tam-fb-png computes the frame's
size without overflow and refuses text after a `--raw` size. tam-monitor
ends the message it receives from its worker, whatever the bytes. tam-meter
checks its allocations.

## Algorithms

tam-meter found each process of the new sample by searching the old one.
It now sorts both by process number and merges them, keeping the busiest few
as it goes. With 16,000 made-up processes the ranking went from about 84 ms
to about 1 ms. An ordinary desktop has a few hundred, where neither is felt.

The other structures were kept: the lists in tam-workshop and tam-monitor
hold at most a few dozen entries.

tam-journal, tam-launch-journal and tam-file-select needed no change.

## Limits

- Displays, consoles and sessions were simulated. No real monitor was
  blanked, and no real console was captured.
- The sanitizer builds of the six changed commands passed with leak
  detection off.
- tam-workshop still finds libtam only through pkg-config or
  `LIBTAM_PREFIX`, unlike the other commands, which also look in `~/.local`.
- The four optional GTK proofs did not run, because they need sway.
- Nothing was installed or tried by hand on a desktop.
