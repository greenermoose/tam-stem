# Finding a command

Each directory under [src/commands](../src/commands) owns its installation
rules and checks. Start with its Makefile to see what actually ships.
Script families include audio controls, service management, browser and
terminal launchers, theme helpers and diagnostics. They combine rootstock
tools with shared Lua modules and native commands.

## Opening a target

```mermaid
flowchart TD
    A[tam-open] --> B[Classify target]
    B --> U[Remote URL]
    B --> F[Local path or file URL]
    U --> W[Choose browser]
    F --> M[Check type and MIME]
    M --> V[Choose viewer or editor]
    V --> L[Launch]
    W --> L
    L --> P[Foreground or pipeline]
    L --> D[Detached desktop tool]
```

In [tam-open](../src/commands/tam-open), classify.c resolves local file
URLs and examines MIME, extensions and sampled bytes. tam-open.c selects
an application using the target, --edit, terminal context and available
tools. launch.c runs it and waits for foreground children. For a wrong
viewer, check the selection rules before changing process handling.

## Native entry points

| Command | Input and result |
| --- | --- |
| tam-boot | Boot list and journal records become a timeline and slow steps. |
| tam-meter | procfs and sysfs become readings, reports or a live table. |
| tam-monitor | Connector and VT state drive display queries and reversible changes. |
| tam-vt-screenshot | A script selects a console and destination. Its C helper tam-fb-png writes PNG bytes to stdout. |
| tam-file-select | A portal response yields selected paths, cancellation or failure. |
| tam-launch-journal | Validates arguments and launches tam-journal through tam-launch-tui. |
| tam-journal | Edits a private draft and checks the current entry before saving. |
| tam-open | Routes a path or URL to a suitable program. |
| tam-workshop | Loads designs and runs a panel and showcase. |

See [data structures](data-structures.md) for the stateful commands.
