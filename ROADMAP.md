# Roadmap

- **Current version:** `0.3.40`

## Phase summary

| Phase | Goal | Status | Plan |
| --- | --- | --- | --- |
| PH01 | Extract workstation commands, desktop shell, plugins, and tamlinux-tools into tam-stem | Done | [P01](plans/P01-stem-extraction.md) |
| PH02 | Hand the graphical session to tam-twig (D303) | Done | [W31](work/W31-session-to-twig), [W32](work/W32-console-path-first) |

## Phases and milestones

### Phase PH01: Stem extraction ([P01](plans/P01-stem-extraction.md))

| Milestone | Scope | Status |
| --- | --- | --- |
| M1 | Move workstation commands, desktop shell, plugins, themes, sessions, and share data out of `tamlinux` | Done |
| M2 | Absorb `tam-file-select` and `tam-journal` from retired `tamlinux-tools` | Done |
| M3 | Decouple cultivar version/name injection so `tam-bud` stamps cultivar identity from `tamlinux` | Done |

## Keyboard slice · [P02](plans/P02-keyboard-helpers.md)

Say "Do the next work slice for tam-stem" to continue.

| Version | Milestone | Status |
| --- | --- | --- |
| **0.3.31** | Lossless wallpaper packing and native capture tools | Develop |
| **0.3.30** | Retire or keep the XCompose helper (KB27) | Done (2026-12-27; kept and documented as Fcitx5-only) |

## Console password · [P05](plans/P05-console-password.md)

| Version | Milestone | Status |
| --- | --- | --- |
| **0.3.16** | Commands that need administrator rights accept the password on a text console on Arch ([B1](bugs/B1-console-password-refused.md)) | Done in source; desktop check by Fred open |
| **0.3.17** | Correct `struct stat` and open flags on ARM64 in `tam-browser-command` and the native defaults/browser-policy Lua (tam-zest BD03) | Done in source (2026-12-24) |

## Fixes

| Version | Milestone | Status |
| --- | --- | --- |
| **0.3.18** | `tam-dns` changes DNS again, on every supported system ([B2](bugs/B2-dns-helper-missing.md)) | Done in source (2026-12-25) |
| **0.3.19** | `tam-remove-security-sshd` says SSH is off only when it is ([B3](bugs/B3-ssh-off-not-checked.md)) | Done in source (2026-12-25) |
| **0.3.20** | Update > Time and SSHD work with OpenRC and runit too (`tam-service`, [B4](bugs/B4-ssh-and-time-need-systemd.md)) | Done in source (2026-12-25) |
| **0.3.21** | Passwordless Sudo and Fido2 stop with a reason where they cannot work ([B5](bugs/B5-sudo-items-without-sudo.md)) | Done in source (2026-12-25) |
| **0.3.22** | Sudoless Docker works on every supported system, where Docker is installed ([B6](bugs/B6-sudoless-docker.md)) | Done in source (2026-12-25) |
| **0.3.23** | Crash Capture says that it needs systemd, and says on or off only when that is so ([B7](bugs/B7-crash-capture-needs-systemd.md)) | Done in source (2026-12-25) |
| Later, no version yet | Crash notices on Alpine, Void and Gentoo. Nothing records crashes there, so this needs a program that the kernel runs as root at each crash, and rules for the private data in crash files. A design comes first. Fred chose to hide the item until then (2026-12-25). | Planned |

## Desktop from tam-balm · [tam-balm P02](https://github.com/greenermoose/tam-balm/blob/dev/plans/P02-handoff.md)

Needs `tam-balm` 0.2.2. The plan's section "tam-stem 0.3.19" has the files,
the tests and when it is done. The fixes above took that number, so this work
is 0.3.24 here.

| Version | Milestone | Status |
| --- | --- | --- |
| **0.3.24** | `tam-desktop`, typed inside `tam-balm`, asks it for the displays and prints any reason it could not start | Done in source (2026-12-25) |

## Opening files · Tamlinux 0.9 (NB17)

| Version | Milestone | Status |
| --- | --- | --- |
| **0.3.25** | `tam-open` 0.3.0 opens text in `tam-view`, programs and data in `tam-dump`, folders in `tam-file` and PDFs in `tam-taos`, and says why when it cannot | Done in source (2026-12-26) |
| **0.3.26** | `tam-open` 0.3.1 waits for Enter after a refusal, or a tool that prints and ends, when the program that ran it asks (NB18) | Done in source (2026-12-27) |

## Login welcome colors

| Version | Milestone | Status |
| --- | --- | --- |
| **0.3.27** | The tree in the welcome before login has green leaves and a brown trunk | Done in source (2026-12-27) |

## Workshop · [P06](plans/P06-workshop.md)

For Tamlinux 0.9.2.

| Version | Milestone | Status |
| --- | --- | --- |
| **0.3.28** | `tam-workshop`: a control panel for trying designs, display roles, and the format of a workshop | Done in source (2026-12-27); Fred's trial open |
| **0.3.29** | Text designs in any terminal, with real programs in a private home, tested without `tam-twig` (WS07) | Done in source (2026-12-27); Fred's trial open |
| Next | A display each for the panel and the showcase in `tam-balm` ([WS08](https://github.com/greenermoose/tamlinux/blob/dev/plans/P42-workshop.md)) | Planned |

## How a milestone is done

A milestone is done when its code and tests are committed on `dev`, `make test`
and `tam-idol/tools/idol-check` pass, and the work is recorded in `work/`.
