# State and algorithms

## Display ownership

```mermaid
flowchart TD
    U[Command or shell] --> P[Private control socket]
    P --> W[Recovery worker]
    S[Supervisor socket] --> W
    W --> C[Capture state]
    C --> A[Apply selection]
    A --> E[Wait for events]
    E --> V[Recheck access]
    V --> R[Restore if allowed]
    V --> F[Report revoked access]
    R --> T[Release VT]
    F --> T
```

In [tam-monitor](../src/commands/tam-monitor), native-preview.c coordinates
the command and its child. worker.h describes the arguments inherited at
fork and the fixed-size reports sent back through the control socket.
worker.c owns the display session and captured state. Closing the control
channel, timeout and signals can initiate recovery. The worker checks
session authority before replaying state. A revoked session must not
receive a stale snapshot.

supervisor.c handles the optional per-VT listener and client requests.
This lets a later command reach the active worker. A killed worker leaves
its socket behind: one that refuses connections is replaced by the next
worker, which already holds the VT. blank-guard.c handles
the separate console-only blank and wake lifecycle.

## Process accounting

```mermaid
flowchart TD
    A[Earlier sample] --> B[Sort by PID]
    C[Later sample] --> D[Sort by PID]
    B --> E[Merge by PID and check start time]
    D --> E
    E --> F[Compute tick deltas]
    F --> G[Report top three]
    F --> H[Live top twelve]
```

[process.c](../src/commands/tam-meter/process.c) reads PID, name, CPU
ticks and start time. Processes can vanish between enumeration and open.
Skip unreadable or malformed records. Equal PIDs with different start
times represent different processes. A decreasing counter contributes zero.

The report requires two matching samples and a positive delta. The live
view includes new processes with their current ticks and can show idle
ones. Sorted insertion keeps at most twelve rows and breaks ties by PID.
Results borrow the current sample until it is freed or reordered.

For N total records, sorting costs O(N log N) with the usual system sort.
The merge and fixed-size ranking take O(N) time. The two snapshots use
O(N) space. The old implementation scanned the previous sample for every
current PID. Power and temperature medians now reuse the sample buffers.

## Workshop input and drawing

```mermaid
flowchart TD
    C[Design catalog] --> P[Control panel]
    K[Keys and folder changes] --> P
    P --> D[Panel drawing]
    P --> T[Text showcase]
    T --> I[Input and pane events]
    I --> S[Workspace state]
    S --> F[Draw frame and panes]
    T --> B[F12 returns to panel]
```

[designs.c](../src/commands/tam-workshop/designs.c) loads workshops and
ordered designs. panel.c owns selection, watches and actions. panel-draw.c
renders lists and descriptions. A text workspace groups panes with a focus
index. text.c dispatches input and manages pane lifetime. text-draw.c
computes visible rectangles and rebuilds click targets for the frame.
The graphical showcase uses a separate helper.

## Boot analysis

[tam-boot](../src/commands/tam-boot/journal.c) grows its boot list
geometrically. Six targeted journal queries feed a common parser. It keeps
up to 32 slow steps, replacing the minimum only for a longer gap. Sorting
that bounded set for display keeps ranking cost independent of journal size
per record. The combined query output still occupies memory until parsed.
