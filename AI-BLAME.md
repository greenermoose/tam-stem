# AI Blame

This repository records AI-assisted development provenance following the
public [AI blame standard](https://github.com/greenermoose/tamlinux/blob/main/work/ai-blame-standard.md).

## How to read this record

Every AI-assisted commit carries `Co-authored-by`, `AI-Tool`, and
`AI-Model` trailers. Session summaries and verbatim guiding prompts live
under `work/W<number>-<name>`, and current state lives in `work/WHATNOW`.
Private session IDs and transcript paths are retained separately by the
author and never committed here.

The systemd session and capture portal development record is [here](work/W9-systemd-capture-portal).

Codex 0.173.0 with gpt-6.2-sol assisted with the
[LuaJIT test migration](work/W15-luajit-tests).

Codex 0.177.3 with gpt-6.2-sol assisted with the [test fixture fix](work/W37-isolate-font-test).

Claude Code 2.1.353 with claude-opus-5-5 routed commands in a
[runit session](work/W49-runit-session) (0.3.13).

Antigravity (agy) 1.6.1 with Gemini Helium (High) added merged-usr
`/usr/bin/openrc` detection for Gentoo in
[W50](work/W50-gentoo-openrc-detect) (0.3.15).

Codex 0.180.0 with gpt-6.3-astra and Claude Code 2.1.358 with
claude-opus-5-6 refactored and reviewed the C commands in
[W73](work/W73-c-refactor) (0.3.37).
