# Where tam-stem fits

A user at a text login can inspect a boot, measure CPU use or start the
desktop. The first two commands run entirely within tam-stem and its
libraries. Starting the desktop crosses into tam-twig.

## Runtime ownership

Arrows point from a caller to the component it uses.

```mermaid
flowchart TD
    U[Console user] --> S[tam-stem]
    S --> L[libtam]
    S --> O[Rootstock tools]
    S --> T[tam-twig session]
    T --> P[tam-pane compositor]
    T --> D[tam-dock]
    D --> C[tam-stem commands]
    C --> L
```

A dock menu item can invoke the same program as a terminal. Change how a
file opens in [tam-open](commands.md), how a menu invokes it in tam-twig,
and how a window receives focus in tam-pane. Shared library interfaces
belong in [libtam](dependencies.md).

## From pinned source to installed files

```mermaid
flowchart TD
    V[tamlinux pins] --> G[tam-bud Grow]
    G --> L[Build libtam]
    L --> S[Build tam-stem]
    S --> C[Install commands]
    S --> A[Install desktop data]
    C --> R[Shared prefix]
    A --> R
    G --> T[Build tam-twig]
    T --> R
```

The diagram shows dependencies and destinations. Grow selects source
revisions and records installed files. The [Makefile](../Makefile) builds
nine native targets. Installation also visits command directories with
their own Makefile, so script-only commands participate. The data installer
receives the cultivar name and version separately from the component version.

Continue with the [desktop handoff](desktop.md), [design rules](principles.md),
[internal algorithms](data-structures.md) or [test guide](testing.md).
