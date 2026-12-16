# Architecture

The initial Apple Silicon port adds compile-time Darwin branches returning the
same sample types to the existing layout/render loop. `darwin.zig` owns common
sysctl and CPU-time helpers; `macos_iokit.zig` owns public power-source framework
bindings; `zlib.zig` loads macOS's system compressor. Exact platform semantics
and unsupported metrics are documented in [MACOS.md](MACOS.md).

## Goals

Tiz is designed around four constraints:

1. **Low overhead.** Waiting should cost almost no CPU, collectors should avoid
   spawning commands, and hidden panes should not continue doing unnecessary
   work.
2. **Fast updates.** Sampling, layout, rendering, and input handling happen in
   one predictable loop with no background synchronization.
3. **Modularity.** CPU, GPU, memory, disk, pressure, network, and process
   collection are separate modules. Layout and rendering consume their results
   rather than owning the system reads.
4. **Replaceable presentation.** A data source must not assume one graph
   orientation or style. The memory collector, for example, supports both the
   horizontal and vertical memory layouts without duplication.

The current implementation favors direct, compact code over a general widget
framework. It is modular at the collector and pane level, but deliberately does
not introduce a large hierarchy of UI objects.

## Runtime model

Tiz is a single-process, single-threaded terminal application. `main.zig` owns
the application state and executes one poll-driven loop:

```text
           Linux counters and optional NVML
                         │
                         ▼
                  collector modules
                         │ typed samples
                         ▼
keyboard ──► main loop ──┼──► history rings
   ▲          │          │
   │          ▼          ▼
poll(2) ◄── deadline    layout
                         │
                         ▼
                  ANSI frame renderer
                         │
                         ▼
                       stdout
```

At each refresh deadline the loop:

1. reads the collectors needed by the current pane state;
2. converts counter deltas into percentages or rates;
3. appends one logical sample to each applicable history;
4. computes pane geometry from the current terminal size and configuration;
5. renders a complete frame into retained buffers; and
6. writes the frame through a buffered stdout writer.

Between deadlines, `poll(2)` sleeps on stdin with a timeout equal to the next
refresh. Input therefore wakes the application immediately without a busy loop.
The default interval is one second and can be configured from 100 ms to 60 s.

## Ownership and module boundaries

`main.zig` is intentionally the integration point. It owns:

- loaded configuration and theme colors;
- terminal session lifetime;
- collector instances and previous counter snapshots;
- graph histories;
- pane expanded/collapsed state;
- process cursor and committed process selection;
- terminal geometry and layout decisions; and
- the refresh/input loop.

The other source files have narrower responsibilities:

| File | Responsibility |
| --- | --- |
| `config.zig` | Parse configuration and themes; validate values; provide defaults. |
| `terminal.zig` | Raw mode, alternate screen, terminal size, signals, and key decoding. |
| `render.zig` | Convert state and geometry into ANSI/Unicode output. |
| `graph.zig` | Shared chronological ring window and Braille mask geometry. |
| `mini_graph.zig` | One-row sample windowing and Braille dot-column geometry. |
| `kitty_graphics.zig` | Native-resolution one-row and multi-row rasterization with compressed Kitty protocol transport. |
| `cpu.zig` | Aggregate/per-core CPU counters, model, clocks, and load average. |
| `temperature.zig` | Discover and read CPU temperatures from hwmon/thermal sysfs. |
| `power.zig` | Read CPU/package power from powercap or hwmon. |
| `battery.zig` | Select and read a system battery from Linux power-supply sysfs. |
| `uptime.zig` | Read and validate the system boot uptime from `/proc/uptime`. |
| `gpu.zig` | Sample the first NVIDIA GPU through NVML or an Intel Xe GPU through DRM sysfs and its device-query ioctl. |
| `memory.zig` | RAM/swap/compression values and page-in/page-out counters. |
| `disk.zig` | Resolve configured mounts, capacity, and block-device busy time. |
| `pressure.zig` | Parse Linux PSI and derive current CPU/memory/I/O stall fractions. |
| `network.zig` | Interface byte counters, rates, totals, address, and graph scaling. |
| `process.zig` | Enumerate processes, compute CPU/RSS state, sort, and read details. |
| `process_table.zig` | Track the focused PID, browsing cursor, and live search results. |

Collectors do not print. Renderers do not read `/proc`, `/sys`, or device APIs. This
separation is the main mechanism that allows a later graph style to reuse the
same measurements.

## Sampling policy

CPU is sampled every refresh, even when its pane is collapsed. Process CPU
usage is computed against the machine-wide tick delta, so it depends on that
continuity.

Other potentially expensive collectors are conditional:

- GPU samples while its pane is visible and an NVML or Intel Xe backend is available;
- memory and page activity sample while memory is visible;
- disk mount and I/O data sample while disk is visible;
- pressure data samples while pressure is visible;
- network data samples while network is visible; and
- the process table samples while the process pane is visible.

Temperature and package power are sampled when the CPU core inlay is enabled,
because they appear in its header/footer. Their latest good values are retained
across a transient read failure.

Battery discovery happens once at startup. When a system battery is found, its
capacity and status are sampled each refresh for the CPU border; device-scoped
peripherals are excluded. Uptime is read once each refresh and shared by the CPU
border and process lifetime calculations.

This is a practical visibility policy, not yet a dependency graph. A future
pane that consumes hidden-pane data should make that dependency explicit.

## Counter deltas and history rings

Most Linux sources expose monotonically increasing counters. Each collector
retains a previous value and timestamp and computes the delta on the next
sample. The first reading establishes a baseline rather than inventing a rate.

Histories are fixed-capacity rings. `head` identifies the next write position;
logical iteration begins at the oldest sample (`head`) and the newest sample is
at `(head + len - 1) % len`. No sample is shifted through an array on refresh.

Current capacities or sizing rules are:

| History | Capacity |
| --- | --- |
| Aggregate CPU | Dynamic: two samples per inner pane column |
| Per-core CPU | Dynamic: two samples per inlay line cell, capped at 1024 |
| CPU temperature | Dynamic with the CPU inlay history |
| GPU | Dynamic: two samples per inner pane column |
| Process row | 16 samples per tracked PID |
| Selected process | 1024 samples |
| Page in/page out | 1024 samples per direction |
| Disk I/O | 1024 samples per configured mount slot |
| Pressure | 1024 samples per resource |
| Network | 1024 samples per direction |

Dynamic histories are reset and reallocated when terminal geometry changes.
That intentionally drops old shape data whose time/column mapping no longer
matches the new size.

### Capture-time normalization

Network and page rates have unbounded physical units, unlike a percentage.
They use adaptive shared scales and store `rate / scale` at capture time. Old
samples therefore keep their visual shape when the live scale later grows or
decays. Re-normalizing all raw history against the newest scale caused earlier
graphs to morph while moving left and is prohibited by the regression notes.

The network scale has a 10 KiB/s floor, grows to roughly 1.05 times a new peak,
and decays slowly. Page activity uses a 64 KiB/s floor. The displayed scale is
the current scale; historical normalized points may have been captured under an
older physical scale.

## Rendering pipeline

Rendering builds a full ANSI frame in a retaining `std.Io.Writer.Allocating`.
The lower-left and lower-right regions have their own retained writers before
being composed into the frame. Stdout is wrapped in a 4096-byte buffer.

In direct native sessions, images use alternating z-index banks. A refresh
transmits and places the complete new bank before deleting the preceding bank,
with both operations inside synchronized output. This ordering prevents a
delayed replacement from exposing the pane background between frames and keeps
terminal image storage bounded to one completed frame during replacement.
Multiplexers retain the earlier frame-wide replacement transaction because
bounded retained-graphics implementations such as mnfld consume that command
and own replay of the pane image set. That handoff requires the multiplexer to
treat Tiz's synchronized-output begin/end markers as a retained-frame
transaction. Publishing per-image store revisions between `d=A` and the end
marker can expose a partial replacement when PTY input is split, most visibly
as an occasional blank GPU history. Current mnfld integration does not yet
provide that atomic commit; see R044.

On normal refreshes tiz emits a cursor-home sequence and overwrites the frame.
It clears the entire terminal only when geometry or pane structure changes.
This reduces output and visible flashing while keeping rendering straightforward.

The terminal is expected to support:

- UTF-8 Braille and block glyphs;
- ANSI cursor movement and alternate-screen operation; and
- 24-bit foreground color escape sequences.

All history graphs use the Kitty graphics protocol when support is detected and
exact integral cell-pixel dimensions are available. PTY geometry is preferred;
`CSI 16 t` supplies the authoritative cell pitch when PTY pixel totals are
padded, missing, or non-divisible. Direct Kitty and Ghostty sessions use
environment detection; other terminals and multiplexers must answer a one-time
protocol query. `screen-*` and `tmux-*` terminal names are treated as
multiplexed even when an outer Kitty marker was inherited. Unsupported paths
use the text fallback.

There is not yet a reduced-color or non-Unicode renderer.

## Braille graph models

Aggregate CPU, GPU utilization, the selected process, and network traffic use
the stateless multi-row helpers in `graph.zig`. Per-core CPU, process table
rows, memory page activity, and disk busy activity use `mini_graph.zig`, a
stateless one-row model.

Both tall and mini graphs retain two chronological samples per terminal cell.
When fewer than 64 rows remain after reserving the GPU pane, lower-primary
layouts use the largest of a ten-row floor, the height needed for two core
columns, and roughly one quarter of the post-GPU budget plus two rows. This
yields sixteen CPU rows at the Arc laptop's 57-row budget, enough to restore
one stack of eight cores. At 64 rows or more the existing 22-row CPU preference
remains unchanged. The `cpu_compact` setting disables this behavior.
For the Braille mini fallback, the older sample owns the left dot column and
the newer owns the right. Each completed glyph receives one direct foreground
color, with no idle-to-active fade, because ANSI cannot color its two dot
columns independently. Idle columns retain their bottom dots, producing a
continuous dull-gray `⣀` baseline when the entire history is idle.

The preferred Kitty backend renders those same two samples independently into
the cell's exact native pixels. A tall history is one image for the complete
graph region rather than one image per terminal row. It uses transparent RGBA,
hard integer-aligned bars, packed row-span fills, one-shot system-zlib
compression, reusable buffers, and synchronized output; there is no image
resampling. Vertical gradient colors are calculated once per canvas row rather
than once per sample. Mini and tall histories remain chronological, stateless,
and right-aligned. Network upload grows downward in both native and Braille
backends.

## Layout system

The screen is divided into a top stack and a lower region:

```text
┌──────────────────────────────────────────────────┐
│ CPU                                              │
├──────────────────────────────────────────────────┤
│ GPU, when detected and enabled                   │
├─────────────────────────┬────────────────────────┤
│ Memory                  │                        │
├─────────────────────────┤ Processes              │
│ Disk                    │                        │
├─────────────────────────┤                        │
│ Pressure                │                        │
├─────────────────────────┤                        │
│ Network (bottom-pinned) │                        │
└─────────────────────────┴────────────────────────┘
```

CPU remains at the top. An available GPU sits immediately below it. Memory,
disk, pressure, and network share the lower-left column; processes occupy the
lower-right column. If processes are hidden, storage uses the full width. If
every storage pane is hidden, processes use the full width.

GPU height follows backend capability: NVIDIA retains the nine-row telemetry
pane, while integrated Intel uses seven rows for utilization, graphics clock,
and shared system-memory accounting.

The default `layout_primary = process` gives the process pane most of the
vertical budget rather than allowing CPU to dominate a tall terminal. Other
primary choices are CPU, memory, disk, pressure, network, and balanced.

The storage panes are not forced to equal heights. Compact minimum heights are
approximately six rows for memory, four for disk, five for pressure, and six
for network. Disk grows toward the number of currently mounted configured
filesystems. Pressure naturally uses eleven rows for three quiet resource cards,
then combines each section into one row at seven- and five-row compact heights.
Horizontal memory grows
only toward the rows its meters need, allowing intentional unused space rather
than a stretched RAM pane. Network receives remaining lower-left height, is
pinned to the bottom edge, and can grow upward to meet memory/disk/pressure.

The CPU core inlay is right-justified and always vertically centered. It
targets 40% of the CPU pane by default and is configurable from 33% through a
hard one-half ceiling. Its internal graph width
follows terminal width. If
the aggregate graph and inlay cannot both fit meaningfully, the inlay shows
`terminal too tiny` rather than corrupting the layout.

## Pane state and dynamic numbering

Ordinary collapsed panes retain a small header/border instead of disappearing.
This preserves context and makes them easy to reopen. An unavailable GPU is the
exception: it is omitted completely because there is no useful module to show.

Number keys are assigned to the modules that exist:

| With GPU | Without GPU |
| --- | --- |
| `1` CPU | `1` CPU |
| `2` GPU | `2` Memory |
| `3` Memory | `3` Disk |
| `4` Disk | `4` Pressure |
| `5` Pressure | `5` Network |
| `6` Network | `6` Processes |
| `7` Processes | — |

The labels are computed from the same mapping used by input handling, so a
missing GPU does not leave a dead number.

## Process selection state

The process table tracks two PIDs independently.

- `cursor_pid` is the temporary row highlighted while moving with Up/Down;
- `selected_pid` is the exact PID committed with Enter and shown in the detail
  region.

The `/` key opens an inline search in the pane title. Edits filter the current
sample immediately. The cursor moves to the first match on each edit and
follows its PID across refreshes and sorts. Only the browsing cursor controls
table scrolling. The detail graph keeps reading from the full sample.

Enter focuses the highlighted PID. Escape cancels browsing or search and
keeps the current focus. Both actions clear the highlight and return to the
top of the full table. Enter has no effect when there is no match.

Left/Right cycles the interactive sort modes: lazy CPU, memory, PID, and name.
Direct CPU sorting remains available in the configuration, but is not in that
short interactive cycle.

## Terminal lifecycle and input

`terminal.zig` switches stdin to noncanonical raw mode, enters the alternate
screen, and hides the cursor. Cleanup restores all three. SIGINT and SIGTERM
also restore the terminal before exit.

The key decoder accepts both CSI (`ESC [ A`) and SS3 (`ESC O A`) arrow
sequences because terminals and multiplexers may emit either. A pending
Escape sets a 40 ms deadline for `poll` so a standalone key takes effect
even at long refresh intervals. The main loop routes printable characters
to the active search before handling shortcuts.

## Allocation and performance policy

The hot path aims to be bounded and reusable:

- no shell commands or subprocesses are used for metrics;
- histories are fixed rings rather than shifting arrays;
- disk, pressure, and network refresh paths do not allocate;
- process text uses bounded fixed buffers;
- `/etc/passwd` names are cached;
- frame writers retain their allocations between refreshes;
- hidden collectors are generally skipped; and
- `poll(2)` sleeps until input or the next deadline.

The process collector remains the largest recurring cost because it enumerates
numeric `/proc` directories and reads several files per PID. Lazy sorting
reduces visual churn, not collection cost. Very short refresh intervals should
therefore be evaluated against process count and actual CPU usage.
