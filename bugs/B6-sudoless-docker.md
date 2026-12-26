# B6: Sudoless Docker is offered without Docker and fails without sudo

- **Status:** Fix available
- **Severity:** low
- **Affected versions:** 0.3.21 and earlier
- **Fixed in:** 0.3.22
- **Reported:** 2026-12-25, found while checking menu commands
- **Found by:**

## What happens

Setup > Security > Sudoless Docker shows where Docker is not installed, and
then fails. On Alpine, Void and Gentoo it fails with Docker too.

## What should happen

It shows only with Docker, and works on every supported system.

## Steps to reproduce

Open Setup > Security on a computer without Docker.

## Cause

The menu asked only whether the account is in the `docker` group. The
commands became root with `sudo`, which those three systems do not install.

## Fix and verification

`tam-twig` 0.4.57 also asks for the `docker` program. Both commands use
`tam-pkexec`, and read the account's groups again before they say ENABLED or
DISABLED. Tests: `tests/test_sudoless_docker.lua`. Real runs are in
[W59](../work/W59-sudoless-docker). Not yet checked in a build Fred runs.
