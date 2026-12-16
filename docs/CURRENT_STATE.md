# Current state

## Apple Silicon port

An initial native macOS backend implements CPU/core utilization, memory and
compression, processes, filesystem capacity, network, internal battery, and
uptime. It cross-compiles for ARM64 macOS with Zig 0.17.0. The initial binary
has started on the M1 Pro MacBook Pro running Golden Gate 27.0 (26A428). An Apple GPU
collector reads driver utilization and allocation counters through IOKit and
has been confirmed working on the M1. Disk throughput has also been confirmed
working, as have CPU temperature (HID/SMC), CPU power (CLPC), and GPU power. A device capture
confirms frozen CPU Energy Model counters and a working GPU nanojoule counter.
The revised CPU power path requests a verified CLPC CPU aggregate for known
M1-family drivers on macOS 27.0/27.0.1, retaining the legacy energy fallbacks.
GPU frequency, power, and temperature collectors feed a NVIDIA-style GPU pane
with unified-memory labels. GPU frequency now accepts unused zero-residency
slots beyond the six-step M1 Pro table. The native pressure pane is visible on
the device. It now uses the shared Linux CPU/Mem/I/O card layout: labeled CPU
active-time and adaptive root storage activity estimates, plus native memory
pressure state. Each bar has its history immediately below; the user has accepted
this layout. M1-family CPU frequency now comes from CPU Stats residency and the
device's efficiency/performance DVFS tables, feeding the existing GHz/MHz inlay
range. CPU frequency and the GPU frequency fix still need device validation;
`--sensor-diagnostics` reports native sources, pressure states, and ten seconds
of samples.
CPU live clocks outside the M1 family remain unavailable on Mac. See
[MACOS.md](MACOS.md) for the support matrix and test package.

This is a snapshot of implemented behavior, not a roadmap. It should be updated
whenever code changes make a statement below inaccurate.

## Project status

Tiz currently builds as a working interactive Linux system monitor with CPU,
GPU, memory, disk, pressure, network, and process panes. It has a compact
key/value configuration, a separate configurable theme, responsive layout,
dynamic pane numbering, and a substantial unit-test suite.

At the time these notes were written:

- the project uses Zig 0.17.0;
- there are 18 source modules and roughly 9,000 lines of Zig/configuration;
- the suite includes portable tests and live macOS collector tests; and
- both `zig build test` and a `ReleaseFast` build pass.

## Implemented panes

### CPU

- Aggregate CPU history in native Kitty graphics when available, with a
  configurable Braille or block text fallback.
- Centered ten-segment battery meter and exact percentage in the CPU top border
  when a system battery is present; device-scoped peripherals are ignored. The
  meter can be hidden while retaining the percentage. Filled segments retain a
  positional pink-green-blue gradient, leaving the final low-charge segment hot
  pink and revealing the blue end as charge increases. Nerd Font icons
  paired with `DIS`, `AC`, `CHG`, or
  `UNK` expose the current power state without relying on the icon alone.
  Charging is green, AC and normal discharge are neutral, configurable critical
  discharge and unknown are orange, and discharge at 5% or below is red. While
  discharging, an available kernel or rate-derived estimate appears as
  `~3h42m left` and yields first when the border is narrow.
- Right-aligned system uptime in the CPU top border.
- Right-justified, vertically centered per-core inlay targeting 40% of the CPU
  pane, configurable from 33% through the hard 50% ceiling, with dynamically
  sized histories.
- On constrained post-GPU heights, the CPU pane returns aggregate-graph rows
  to lower panes and flows the core inlay into columns (four-by-two for eight
  cores). Larger terminals keep the established 22-row CPU preference;
  `cpu_compact = false` is the direct rollback.
- Per-core percentage and mini graph for each logical CPU.
- Per-core histories retain two chronological mini samples per terminal cell.
- Optional usage-based or temperature-based heat coloring.
- Hot-color ramp for percentage text beginning at 75% by default behavior.
- Aggregate utilization meter with line or block style.
- CPU temperature meter with a continuously interpolated positional gradient
  from the same blue-green-pink ramp as CPU graphs.
- Configurable Fahrenheit, Celsius, or Kelvin display.
- Exact CPU model string, with AMD core-count marketing suffix removed.
- Current lowest-to-highest core frequency in GHz or MHz.
- Package power in watts and load average in the inlay footer.
- Always vertically centered per-core inlay; legacy placement values remain
  accepted for configuration compatibility.
- Graceful `terminal too tiny` fallback.

### GPU

- NVIDIA monitoring through dynamically loaded NVML.
- Intel Lunar Lake and other supported `xe`-driver GPUs through DRM sysfs GT
  idle-residency utilization, current graphics frequency, and Xe device-query
  shared system-memory accounting.
- GPU model and utilization graph, plus VRAM, temperature, clocks, and power
  in the full NVIDIA presentation.
- Integrated Intel uses a seven-row utilization, graphics-clock, and shared-RAM
  presentation while omitting unsupported dedicated VRAM, memory-clock,
  temperature, and power fields.
- Pane directly below CPU.
- Pane is removed completely when initialization or device discovery fails.
- Native multi-row utilization history with an independent two-sample-per-cell
  Braille fallback.

### Memory

- Used, available, cache, and free RAM values.
- Horizontal layout by default and configurable vertical layout.
- Compressed memory is shown by default and can be disabled with
  `memory_show_compressed`.
- When enabled, compressed memory is a distinct, dimmer segment and the Used
  label is shown as `Used (comp)`, with `(comp)` dimmed.
- Compression includes both zram and zswap sources when available.
- Optional swap visibility.
- Compact RAM rows use fixed label and value columns, keeping every bar the
  same length regardless of the displayed value.
- Page-in/page-out rates with fixed-width labels and native/Braille histories.
- Compact layouts for constrained heights, including stacked page meters.
- Horizontal mode takes only the vertical space its content needs.

### Disk

- Configurable list of mount paths.
- Only configured paths that are mounted now are displayed.
- Capacity/used/free values from `statvfs`.
- Used capacity is shown by default; the redundant Free bar is available with
  `disk_show_free = true`.
- Quiet three-row cards: combined mount/usage summary, an I/O history aligned
  to the usage bar with the block device's current combined I/O rate
  left-aligned under the capacity values, and a blank separator without
  changing pane height.
- Per-filesystem block-device busy history exactly matching the usage-bar width.
- Color-configurable Nerd Font up/down marker attached to the history for
  read/write-dominant intervals, with a configuration rollback to an unmarked
  row.
- `disk_pressure_cards = false` restores the prior header, framed `IO%`, and
  full-width `Used:` presentation.
- `/dev/mapper` device resolution through sysfs.
- Height follows the number of visible mounts and does not have to match RAM.

The compiled default mount list is `/boot`, `/`, `/mnt/backup`, and
`/mnt/clone`. The Linux example config monitors only `/`. Unmounted paths
stay hidden until mounted.

### Pressure

- macOS uses the Linux CPU/Mem/I/O card renderer, with a current bar above each
  aligned history. CPU shows active-time utilization; I/O shows root storage
  throughput with its adaptive scale. Both are labeled activity estimates.
- Mem uses native Normal/Warning/Critical state, and CPU history carries the
  system thermal state when available. No rolling PSI averages are fabricated.
- CPU and I/O collection is independent of the other panes' visibility.
- Native sources fail independently and reset histories across missing data
  or pane hiding. Pressure is now enabled by default on macOS.
- Direct Linux PSI collection from `/proc/pressure/cpu`, `memory`, and `io`.
- Current `some` pressure derived from cumulative stall-time deltas over the
  actual refresh interval.
- Quiet CPU, Memory, and I/O cards combining current value, short fixed-scale
  meter, and `avg10`, followed by a meter-aligned history with `1m`/`5m`
  averages and a blank separator.
- Any positive current pressure retains a visible meter cell while the exact
  percentage remains authoritative.
- Mini histories use Kitty graphics or the Braille fallback selected for other
  one-row graphs.
- Natural-height histories exactly match their current-value meter; compact and
  legacy rows retain the responsive trailing inset. The normal pair is 22 cells
  wide without crowding its `1m`/`5m` values.
- `disk_pressure_cards = false` restores the prior framed three-row grammar.
- Eleven-row natural height, positioned below Disk and above Network, with
  seven- and five-row combined fallbacks for constrained layouts.
- Graceful `Linux PSI unavailable` state on kernels without a readable PSI
  interface.
- Conditional sampling while the pane is expanded.

### Network

- Configurable interface; the default is `enp6s0`.
- Download and upload current rate, peak rate, and session total.
- Mirrored native download/upload graphs using a shared adaptive scale, with a
  two-sample-per-cell Braille fallback.
- Bordered right-side counter inlay with the shared adaptive scale in its title.
- Interface hardware address in the title when available.
- Lower-left placement, pinned to the bottom of the terminal.
- Grows upward to use space left by memory and disk.
- Collapsible using the same dynamic numbering system as other panes.

### Processes

- Process enumeration from `/proc` with PID, program/command, user, memory,
  current CPU, and lifetime CPU state.
- Default btop-style lazy CPU sorting that favors stability while promoting
  genuinely hot tasks.
- Direct CPU, memory, PID, and name sorts.
- Per-row CPU graphs use stateless, two-samples-per-cell mini bars with direct
  active colors and no dim-to-bright fade.
- Up/Down cursor highlighting and exact-PID selection with Enter.
- Live search with `/` filters the sorted rows by program, command, user, or
  PID. The title shows the query and matching count. The focused process
  continues updating even when it falls outside the results.
- Automatic table scrolling to keep the cursor visible.
- Selected-process region with its own border, large CPU graph, status,
  elapsed time, I/O totals, RSS, user, and command.
- Stippled separator between selected details and the process table.
- Green PID/CPU/memory and related field labels, per the default theme.
- Enter commits the selected PID, removes the highlight, and returns the table
  to the top while the selected-process graph continues tracking that PID.
- Left/Right interactive sort cycling with orange angle controls and gray
  separator in the pane title.

## Layout behavior

The default layout gives processes primary space. CPU remains at the top, GPU
follows when available, and the lower portion is divided into a storage/network
column and a process column. Memory, disk, pressure, and network may have
different heights.

Available primary policies are:

- `process` (default; alias `proc`)
- `cpu`
- `memory` (alias `ram`)
- `disk`
- `pressure` (alias `psi`)
- `network` (alias `net`)
- `balanced`

At normal widths the lower area is split roughly evenly between the storage
column and process pane. If only one side has visible content, it uses the full
width. Network remains bottom-pinned rather than floating directly under disk.

## Controls

| Input | Action |
| --- | --- |
| `q` or `Q` | Quit and restore the terminal. |
| `1`…`7` | Collapse/expand the pane shown with that number. |
| Up/Down | Move the process cursor and highlight one exact PID. |
| `/` | Start a case-insensitive substring search. Each edit highlights the first match. |
| Backspace | Remove the last search character. |
| Esc | Clear the search and highlight, keeping the focused PID. |
| Enter | Focus the highlighted PID and return to the full table. With no matches, continue editing. |
| Left/Right | Cycle lazy CPU, memory, PID, and name process sorting. |

While searching, printable keys including `q`, digits, and `/` enter text.
Up/Down moves through matches and Left/Right still changes the sort order.

Pane numbers close the gap when GPU is unavailable. See
[ARCHITECTURE.md](ARCHITECTURE.md#pane-state-and-dynamic-numbering).

## Configuration and theme state

Tiz uses the established `key = value` family of syntax from the earlier
projects, while accepting several aliases for compatibility. It does not use a
new nested configuration language.

The default location is `$HOME/.config/tiz/tiz.conf`; `-c PATH` loads an
explicit file. A missing default file is allowed and uses built-ins. A missing
explicit file is an error. Parse failures identify the source file, line,
offending key, and invalid value before Tiz exits.

Colors are independently configurable through `themes/default.theme`. The
default palette uses blue graph bases, green accents and frequencies, orange
controls, and hot pink high/critical colors. Local color keys in `tiz.conf`
override the loaded theme.

See [CONFIGURATION.md](CONFIGURATION.md) for the complete key reference.

## Graceful absence and fallback behavior

- No supported NVIDIA NVML or Intel Xe device: omit GPU entirely and renumber
  later panes.
- Configured disk path not mounted: omit that filesystem until it is mounted.
- Missing or unreadable Linux PSI files: retain the Pressure pane and report
  the source as unavailable.
- Missing temperature source: leave temperature unavailable; retain a recent
  good sample over transient failures.
- Missing power source: leave watts unavailable; retain a recent good sample
  over transient failures.
- Unreadable RAPL package counters with no readable hwmon fallback: show
  `Pwr denied` in the CPU footer. Power discovery includes MMIO RAPL and nested
  package zones.
- Missing optional NVML symbols: keep the GPU pane with only supported fields.
- Terminal too narrow for a useful CPU inlay: display `terminal too tiny`.
- No one-row graph activity: retain a continuous dull-gray `⣀` baseline.
- A terminal or multiplexer that supports Kitty graphics and exposes exact
  cell pixel geometry through the PTY or a cell-size reply: prefer
  native-resolution graphics for all history plots, with rounded active sample
  caps by default and `mini_graph_cap = block` as the rectangular alternative.
- Unsupported protocol or unavailable exact pixel geometry: use the
  two-samples-per-cell Braille fallback; aggregate CPU can instead use its
  configured block fallback.
- Any positive process activity uses its active heat color directly rather than
  fading from idle gray.

## Known limitations

### Hardware and Linux integration

- NVIDIA monitoring uses NVML device index 0. Intel support currently covers
  the Linux `xe` driver; i915 and AMD backends are not implemented.
- Intel Xe shared-memory totals are unprivileged, but meaningful used-memory
  accounting requires `CAP_PERFMON`; without it the pane explains that the
  value is unavailable rather than reporting zero.
- CPU temperature discovery recognizes K10, Rock64 SoC thermal, and other common hwmon sources, but
  there is not yet a configuration key that selects an exact sensor or label.
- Disk graph activity is device busy time, not read/write byte throughput. Its
  `Now` value is the combined read-plus-write rate over the latest refresh
  interval, while the direction marker compares those current sector deltas.
- `statvfs` capacity uses `f_bfree`; it does not distinguish the unprivileged
  `f_bavail` reserve in its free-space presentation.
- Multiple configured mounts backed by one block device can show the same busy
  graph.
- Page activity uses Linux `pgpgin`/`pgpgout` counters: block-backed page I/O,
  not a count of major page faults.

### Network

- The monitored interface is fixed at startup; there is no in-app interface
  chooser or cycling yet.
- The title exposes the hardware address when readable, not IPv4/IPv6
  addresses.
- Download and upload meet directly at the pane midpoint. Their current, peak,
  and total counters sit in a bordered right-side inlay, with the shared scale
  embedded in its top border.
- The network scale label describes the current adaptive scale. Older
  normalized samples can have been captured under an earlier scale, by design,
  to preserve their shape.

### Processes

- Search accepts up to 192 printable ASCII characters and checks the text
  retained by the collector, including command text clipped by the table.
- There is no process tree, signaling/kill action, mouse input, or vim-style navigation.
- Selected-process I/O fields are cumulative totals rather than rates.
- Per-core-normalized CPU can exceed 100% for a multithreaded process.
- Process collection still visits numeric `/proc` entries every visible
  refresh; 100 ms refreshes on a machine with many processes should be profiled.
- Selected-process history updates guard the empty-list transition instead of
  indexing an empty result when a selected PID disappears.

### Application lifecycle and presentation

- Configuration and theme files are read only at startup; there is no hot
  reload.
- CLI support is limited to `-c PATH` and normal interactive input.
- Unicode Braille, block glyphs, truecolor ANSI, and a functioning alternate
  screen are assumed. There is no ASCII/low-color fallback.
- Direct Kitty/Ghostty is detected without delay, including Ghostty's
  `TERM_PROGRAM` marker. Exact PTY geometry is preferred and `CSI 16 t` provides
  a cell-size fallback for padded or non-divisible pixel totals. Other terminals and
  multiplexers, including supporting Zellij versions, must answer a one-time
  protocol query; older Zellij versions fall back to text.
- The replace-before-delete lifecycle is currently direct-terminal only.
  Retained Kitty graphics through mnfld use the older frame-wide delete path;
  because mnfld does not yet commit the enclosed synchronized Tiz frame
  atomically, a PTY split can expose a partial image set for one refresh. The
  large GPU history is the most noticeable intermittent dropout. See R044.
- Histories reset on terminal resize rather than resampling old data to the new
  width.
- Temperature and power sampling currently follow the CPU core-inlay feature;
  they are not general shared services for unrelated future panes.

## Sensible next work

These are candidate extensions rather than promises:

1. finish richer network identity and runtime interface selection;
2. add disk read/write rate collection and graphs;
3. make temperature sensor selection explicit for multi-sensor machines;
4. add AMD and Intel i915 collectors behind the existing GPU presentation;
5. define help/CLI behavior and configuration reload;
6. improve process filtering, tree display, and selected-process rate metrics;
7. add compatibility rendering for terminals without Braille or truecolor; and
8. harden empty/disappearing process selection transitions.
