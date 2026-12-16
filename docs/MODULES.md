# Module and collector reference

The sources below primarily describe the Linux implementations. Shared samples
now also have Darwin collector branches; [MACOS.md](MACOS.md) records their API
sources, accounting differences, and limitations.

This file documents what every runtime module measures, how it derives values,
and what assumptions a future renderer or collector replacement must preserve.

## `main.zig`

`main.zig` is the application coordinator. It initializes configuration,
terminal state, collectors, history rings, and pane state; then runs the
poll-driven sampling and rendering loop.

Important responsibilities include:

- keeping the aggregate CPU sample continuous for process delta calculations;
- deciding which other collectors are active from pane visibility;
- recalculating layout after resize or pane toggles;
- maintaining temporary and committed process selection separately;
- constructing dynamic numeric pane mappings when GPU is absent;
- resizing histories that depend on terminal width;
- composing the lower-left and lower-right render buffers; and
- using cursor-home for ordinary frames and full clear only for structural
  changes.

This file is necessarily central, but new device parsing should not be added to
it. New sources belong in a collector module and should expose compact values
for `main.zig` to retain and render.

## `config.zig`

The configuration module owns defaults, parsing, aliases, validation, theme
loading, and RGB color conversion. Parsing is deliberately line-oriented and
bounded to 64 KiB per config/theme file.

Precedence is:

```text
built-in defaults < selected theme < color keys in main config
```

See [CONFIGURATION.md](CONFIGURATION.md) for the complete public contract.

## `terminal.zig`

Terminal setup uses termios to enter noncanonical raw input, enables the
alternate screen, hides the cursor, and restores the original state during
normal shutdown and SIGINT/SIGTERM handling.

The decoder recognizes:

- printable ASCII characters, including shortcuts and search text;
- Enter, Backspace, and standalone Escape;
- CSI arrow sequences such as `ESC [ A`; and
- SS3 arrow sequences such as `ESC O A`.

Supporting both arrow encodings is important under terminal multiplexers and
different application-cursor modes.

Native graph selection recognizes direct Kitty and Ghostty sessions from their
terminal environment, including Ghostty's `TERM_PROGRAM` marker. Unknown or
multiplexed sessions must answer a Kitty graphics capability query. Exact
divisible `TIOCGWINSZ` pixel geometry is preferred; when those totals are
missing or include terminal padding, `CSI 16 t` supplies the authoritative cell
pixel dimensions. If neither source produces exact dimensions, rendering stays
on the Braille fallback instead of scaling a guessed image.

## `cpu.zig`

### Sources

- `/proc/stat` for aggregate and per-logical-core time counters.
- `/proc/cpuinfo` for CPU model and current per-core MHz readings.
- `/proc/loadavg` for one-, five-, and fifteen-minute load average.

### Usage calculation

CPU use is a delta between two `/proc/stat` samples. Guest and guest-nice time
are excluded from the total because Linux already includes them in user and
nice; counting them again would inflate the denominator.

Per-core values feed independent histories. Aggregate values feed both the main
CPU graph and the process collector's system tick denominator.

### Model and frequency

The model is reported without a fabricated core-count label. For AMD strings,
the marketing suffix such as `16-Core Processor` is removed when present. The
normal Intel `Core` product name is not stripped.

On M1-family macOS, `macos_cpu_frequency.zig` maps IOReport CPU complex
performance-state residency to efficiency/performance DVFS tables. The shared
`macos_dvfs.zig` decoder/registry reader also serves GPU frequency. Active-time
weighted cluster averages produce the inlay's min/max range. Every discovered
cluster must be readable; idle clusters are excluded from active min/max and
all-idle is measured zero. Unmapped active states or missing samples are
unavailable, not nominal clocks. Discovery failures preserve CPU usage and
appear with table/channel details in `--sensor-diagnostics`. Discovery is
cached, and CPU sampler teardown releases the optional clock collector.

All current MHz entries are scanned and the lowest and highest readings are
shown as a range. Rendering converts that range to GHz by default or leaves it
in MHz according to configuration.

## `temperature.zig`

Temperature discovery scans `/sys/class/hwmon/hwmon0` through `hwmon255`.
Recognized CPU device names include:

- `k10temp`
- `zenpower`
- `coretemp`
- `cpu_thermal`
- `x86_pkg_temp`
- `soc_thermal` (Rock64/RK3328)

Within a device, package-style labels such as `Package` and `Tctl` are favored,
then die/core-style labels such as `Tdie`. If hwmon discovery does not produce a
CPU temperature, CPU/SoC thermal zones are used as a fallback. Both
`soc-thermal` (thermal-zone type) and `soc_thermal` (hwmon name) are recognized;
the kernel replaces hyphens with underscores when exposing thermal hwmon.

Kernel values are millidegrees Celsius and are converted before unit
formatting. The configured cold/critical ramp is expressed in the selected
display unit. Thus the default Fahrenheit ramp of 90°F to 150°F is not silently
treated as Celsius.

The scenario that motivated this collector uses an AMD K10 sensor; `k10temp` is
recognized automatically. Exact sensor selection is not yet configurable.

## `power.zig`

Power sources are attempted in order:

1. Intel or AMD powercap/RAPL energy counters;
2. hwmon `power*_average` or `power*_input`; and
3. CPU-labeled hwmon voltage multiplied by current.

RAPL reports cumulative energy, so watts are computed from the energy delta and
elapsed time. Discovery enumerates actual Intel/AMD RAPL entries, including
`intel-rapl-mmio` and package zones nested beneath control directories. Only
package domains qualify; `core`, `uncore`, and `psys` are not substituted for
package power. The first sample establishes a baseline. Counter wrap uses the
reported range; a decrease without a known range establishes a new baseline.
Implausible results outside 0–5000 W are discarded rather than displayed.

If all package counters deny access and no hwmon fallback is readable, the CPU
footer shows `Pwr denied` instead of the generic `--W`. Linux can restrict
RAPL energy counters to root; discovering a source does not grant access.
Battery and USB power readings are not CPU package power.

## `battery.zig`

Battery discovery walks `/sys/class/power_supply` once at startup. It rejects
entries with `scope=Device`, which prevents controller, mouse, headset, and
other peripheral batteries from appearing as the laptop battery. System-scoped
entries are preferred, with conventional `BAT*` and `CMB*` names used as a
deterministic tie-break.

Capacity is read directly when available. Otherwise it is calculated from
`energy_now`/`energy_full` or `charge_now`/`charge_full`. A battery marked
`present=0` is ignored. When no suitable battery is found, the collector remains
disabled and the CPU border omits its battery field.

While discharging, remaining time prefers the kernel's `time_to_empty_now`
seconds. If that property is unavailable or currently zero, the collector
estimates seconds from `energy_now`/`power_now`, then
`charge_now`/`current_now`. Zero rates and missing values produce no estimate.

The renderer presents a fixed ten-segment meter plus an exact percentage.
Filled segments retain fixed positions in the CPU blue-green-pink ramp, reversed
so the last low-charge segment is pink and the high-charge end is blue. Every
segment is interpolated independently. `battery_color_steps` selects two
through five bands only for the uniform rollback palette.
`battery_bar_gradient=false` restores the earlier uniform five-band palette,
and `battery_bar=false` removes the segments while keeping the percentage.
Battery status maps to a
Nerd Font icon plus a stable text label: `DIS`, `AC`, `CHG`, or `UNK`. State
coloring is separate from the bar gradient: charging, critical/unknown, and
danger have semantic theme colors, while AC and ordinary discharge use text.
An available remaining-time estimate is shown compactly after the percentage;
responsive header layout removes only that note before removing the base
battery indicator.

## `uptime.zig`

System uptime is the validated, whole-second first field of `/proc/uptime`. The
main refresh loop reads it once and passes the same value to both the CPU border
and process collector, avoiding duplicate procfs work.

## `gpu.zig`

GPU discovery tries NVIDIA NVML first, preserving the established workstation
backend and device-zero behavior. If NVML is unavailable, it scans DRM cards
for an Intel device bound to the Linux `xe` driver. If neither backend can
provide utilization, the pane is removed from both layout and numbering.

The NVML backend dynamically loads `libnvidia-ml.so` or
`libnvidia-ml.so.1`, avoiding a hard link-time dependency on NVIDIA drivers. It
requires enough NVML API to initialize, count devices, obtain device 0, read
its name, and read utilization.

Optional NVML calls provide:

- used/total VRAM;
- temperature and thermal limit;
- graphics and memory clocks; and
- power draw and limit.

A missing optional symbol removes only that field. The display strips a leading
`NVIDIA ` from the model name for compactness. Only GPU index 0 is monitored.

Running btop does not normally make NVML exclusive. A temporarily missing GPU
pane is more likely to be library discovery, permissions, driver state, or API
initialization than another monitor holding the device.

The Intel Xe backend reads each GT's cumulative `gtidle/idle_residency_ms` and
derives activity as the complement of the idle delta over elapsed monotonic
time. For multi-GT devices, the busiest GT supplies the bounded device-level
usage value. `freq0/cur_freq` supplies the current graphics clock, matching
nvtop's Xe collector. Shared system-memory totals and estimated usage come from
the stable `DRM_XE_DEVICE_QUERY_MEM_REGIONS` ioctl. The kernel reports the
system region's total size without privilege, but reliable used-memory
accounting requires effective `CAP_PERFMON` or `CAP_SYS_ADMIN`; tiz deliberately
recommends only the narrower `CAP_PERFMON`. Without it the pane shows the known
total, an unavailable used value, and a concise capability hint rather than a
false zero.

These are a small fixed set of reads only while the pane is visible; no
subprocess, runtime libdrm dependency, or process-wide fdinfo scan is required.
The integrated Intel presentation remains a seven-row pane containing
utilization, graphics clock, and shared-memory usage. It omits the dedicated
VRAM, memory-clock, temperature, and power grammar rather than filling
unsupported fields with placeholders.

The Arc 140V diagnostic path checks DRM fdinfo memory counters, RAPL zones,
device-linked hwmon, and labelled thermal zones without privileges. On the
tested Linux 7.1 Xe interface, fdinfo exports engine cycles but no
`drm-memory-*` fields, so aggregate shared usage uses the device-query ioctl
instead. The `uncore` RAPL `energy_uj` counter is not user-readable, and no
sensor is identified as GPU temperature. Package and unlabelled ACPI values are
deliberately not relabelled as GPU telemetry.

## `memory.zig`

### Memory values

`/proc/meminfo` supplies total, available, cache, free, and swap values. Used
memory is calculated as:

```text
used = total - available
```

Compressed memory is combined from zswap and zram and bounded by used memory so
the visual segment cannot overflow its parent value.

The renderer includes that segment by default and identifies it with a dimmed
`(comp)` suffix on the Used label. `memory_show_compressed = false` removes both
the segment and suffix. Compact memory rows reserve fixed-width label and value
columns so changing measurements cannot change the individual bar lengths.

### zswap

The collector first uses the `Zswap` entry when the kernel exposes it in
`/proc/meminfo`. Otherwise it attempts
`/sys/kernel/debug/zswap/pool_total_size`. The debugfs fallback may be
unreadable without appropriate permissions.

### zram

The collector scans `/sys/block/zram0` through `zram31` and reads each
`mm_stat`. The compressed-size field is summed. This works whether or not the
current machine happens to use zram.

### Page activity

`/proc/vmstat` exposes cumulative `pgpgin` and `pgpgout` values. Linux documents
these counters in KiB, so deltas are multiplied into bytes and divided by
elapsed time to produce bytes per second.

Page-out can legitimately exceed page-in for long periods. Dirty anonymous or
file-backed pages can be written while future reads are satisfied from cache,
and workload/writeback timing need not be symmetrical.

Page-in and page-out share an adaptive scale. Each normalized sample is stored
at capture time. Their rendered rate fields use a fixed character width, so
switching from `0B/s` to a larger value cannot resize the Braille meter.

## `disk.zig`

### Mount discovery

The configured path list has at most 16 entries, each shorter than 128 bytes.
On refresh the collector parses `/proc/self/mountinfo`, decodes Linux octal
escapes in mount paths, and matches configured paths exactly. A configured path
that is not currently mounted is absent from the pane.

Trailing slashes are removed from configuration values except for `/`, keeping
exact matching predictable.

### Capacity

Capacity is collected with libc `statvfs`. Tiz links libc for this call. Used
and free values are derived using `f_bfree`; reserved blocks are therefore not
presented as a separate category.

The renderer shows only Used by default because Free is its complementary
capacity view. In the default quiet-card layout, a mount summary combines the
name, exact percentage, short capacity bar, and used/total values. The second
row holds an I/O history aligned with and exactly as wide as that capacity bar,
followed by the device's current combined read-plus-write rate. That bare rate
is left-aligned to the same value column as the capacity figures above. The
third row is a blank separator.
`disk_show_free = true` uses that separator for Free and adds a new blank row.
Preferred disk height remains three or four content rows per mounted filesystem;
the collector is unaffected. `disk_pressure_cards = false` restores the prior
header/history/Used rows.

### I/O activity

The block device is resolved from mount information. Direct block names and
`/dev/mapper` names are supported; device-mapper names are matched through
`/sys/class/block/dm-*/dm/name`.

Linux diskstats exposes cumulative milliseconds spent doing I/O plus read and
write sector counters. The collector computes:

```text
busy fraction = delta io_milliseconds / elapsed_milliseconds
current throughput = (delta read_sectors + delta write_sectors) * 512 / elapsed_seconds
```

The collector clamps busy fraction to `[0, 1]`; it is device occupancy rather
than byte throughput. The adjacent rate is the combined throughput over the
latest refresh interval, using Linux's fixed 512-byte diskstats sector unit.
Read and write sector deltas select a Nerd Font up/down marker immediately
after the history, before the flexible space leading to the formatted rate; no
additional procfs read is needed.
`color_disk_read` and `color_disk_write` configure the two directions.
Equal, idle, initial, or reset counters produce no marker.
`disk_io_direction = false` restores an unmarked row. Each configured mount
slot has a 1024-sample fixed ring, and the refresh path avoids allocations.

Quiet-card I/O histories reuse the capacity row's responsive bar-width
calculation, so the two visual tracks stay aligned and equal at every width
where the bar is present. Quiet cards omit history brackets; the legacy layout
retains its prior full-width framed history.

## `pressure.zig`

The shared sample identifies each resource's metric. `macos_pressure.zig`
supplies Mach active CPU tick ratios, native memory-pressure severity, and
root storage activity through `macos_disk.zig`. CPU and I/O are labeled activity
estimates, not PSI stalls. I/O retains its exact byte rate and capture-time
adaptive normalization/scale. Each has an independent history and is collected
while Pressure is open even if CPU/Disk panes are hidden. Foundation's public
`NSProcessInfo.thermalState` annotates the CPU history. Frameworks, selectors,
and device handles are cached and released on exit; autorelease pools bound
Foundation temporaries. Reopening Pressure resets native histories and delta
baselines. First/missing delta readings remain unavailable; zero activity is
valid idle. Both backends use the same CPU/Mem/I/O cards and compact/legacy
fallbacks. See [MACOS.md](MACOS.md) for native source semantics.

Linux Pressure Stall Information comes directly from:

- `/proc/pressure/cpu`
- `/proc/pressure/memory`
- `/proc/pressure/io`

The collector parses the `some` record for each resource. This is the share of
wall time during which at least one task was stalled on that resource. It
retains the kernel's 10-, 60-, and 300-second averages, plus the cumulative
stall counter in microseconds.

The displayed current value is derived from two cumulative counter samples:

```text
current pressure = delta total_microseconds / elapsed_microseconds
```

The result is clamped to `[0, 1]`. On the first sample, before a counter delta
exists, the collector seeds current pressure from `avg10`. Each resource owns a
1024-entry fixed history ring. Collection requires three small bounded file
reads, performs no allocation, and is skipped while the pane is collapsed.
Resetting a collapsed pane clears only its delta baseline; retained history is
not shifted or reallocated.

At the natural eleven-row height, each resource uses a two-row quiet card plus a
blank separator. Its first row combines name, exact current value, a short
fixed-scale meter, and `avg10`; the second aligns an unframed history to the
meter and prints `avg60`/`avg300` as `1m`/`5m` percentages at right. A positive
value receives at least one active meter cell so small nonzero pressure does not
disappear. At normal width the paired tracks use 22 cells and retain at least
one separator before the longest average text. The `5m` value drops first as
width contracts. Seven- and five-row compact layouts retain their combined rows
and responsive trailing inset.
`disk_pressure_cards = false` restores the prior `avg10` header, framed history,
and separate full-width current bar. An unreadable resource is marked
unavailable, and complete PSI absence does not prevent startup.

## `network.zig`

### Sources and values

For the configured interface, sysfs supplies:

- `statistics/rx_bytes`
- `statistics/tx_bytes`
- `address`

Counter deltas yield current download/upload rates. The collector also retains
peak rates and cumulative session totals. If byte counters cannot be read, the
pane reports unavailable rather than drawing invented zeros.

### Scaling

Download and upload share an adaptive graph scale. It has a 10 KiB/s floor,
grows to about 105% of a new peak, and decays slowly—approximately 5% per second
with a bounded maximum decay. Samples are normalized when captured, which keeps
their glyph shape stable as they travel left.

The graph rings hold 1024 samples per direction and do not allocate during a
normal refresh.

## `process.zig`

### Enumeration and identity

The collector enumerates numeric `/proc` entries. State is held in a hash map
keyed by PID, but `/proc/<pid>/stat` start time is also recorded. A reused PID
with a different start time is treated as a new process rather than inheriting
old graph and CPU state.

Per-process sources include:

- `/proc/<pid>/stat` for CPU time, state, start time, and RSS-related data;
- `/proc/<pid>/status` for UID;
- `/proc/<pid>/cmdline` for command text; and
- `/proc/<pid>/io` for selected-process I/O totals.

`/etc/passwd` is cached during initialization for UID-to-name lookup. Program,
command, and user strings use bounded buffers (48, 192, and 24 bytes
respectively), avoiding per-field allocation in the refresh loop.

### CPU measurements

Current process CPU is derived from process tick delta divided by aggregate CPU
tick delta. With per-core normalization enabled, one saturated thread can read
near 100%; a multithreaded process can exceed 100%. Lifetime average CPU is also
maintained and participates in lazy ordering.

Each PID owns a 16-sample CPU ring for its table graph. The committed selected
PID has a separate 1024-sample history in `main.zig`, allowing a wider graph than
the table rows.

### Sorting

Available configured sorts are:

- `cpu_lazy`
- `cpu_direct`
- `memory`
- `pid`
- `name`

Direct modes apply their named ordering. Lazy CPU combines stable prior rank and
lifetime CPU tendency with btop-style promotion for clearly hot tasks. It is
designed to stop rows constantly swapping because of tiny one-refresh CPU
differences without hiding a process that becomes materially busy.

Dead PIDs are removed from the state map each generation. Name sorting is
case-insensitive; PID ordering is descending.

## `process_table.zig`

The table borrows the sorted entries from the latest sample. A nonempty
query builds a reusable list of matching indices in that order. Search checks
program, command, user, and decimal PID for a case-insensitive substring.
The cursor uses a visible row index. Committing translates that row back to
the full sample, where the focused PID and its history are tracked.

## `render.zig`

`render.zig` contains ANSI helpers, boxes, pane renderers, meters, graph
presentation, text clipping, color ramps, and formatting. It receives prepared
samples and geometry and performs no system collection.

Key invariants are:

- tall histories render two independent samples per cell in both backends;
- mini graphs retain two independent chronological samples per cell;
- ring histories are chronological and right-aligned;
- Braille mini graphs compose both sample columns before assigning one direct
  glyph color, with no activity fade;
- Kitty graphs render those samples independently at native cell pixels with
  configurable rounded or block caps;
- selected process detail is visually boxed and separated from the table; and
- pane labels and numeric input use the same dynamic module ordering.

The focused regression history behind these rules is in
[REGRESSIONS.md](REGRESSIONS.md).

## `graph.zig`

`graph.zig` owns the stateless chronological ring view and mask builder used by
tall aggregate, selected-process, and network graphs.

## `mini_graph.zig`

`mini_graph.zig` owns the stateless one-row graph contract. It provides
chronological right-aligned ring windowing, normalized activity/heat samples,
and independent left/right Braille column masks. `render.zig` composes two
samples per text cell and assigns the resulting glyph one foreground color,
including a dull-gray idle baseline.

## `kitty_graphics.zig`

`kitty_graphics.zig` is the optional pixel transport for all history graphs. It
rasterizes at exact detected cell dimensions from PTY geometry or the terminal
cell-size reply, aligns every sample boundary to integer pixels, fills packed
RGBA spans, compresses each completed canvas in one system-zlib call, chunks
base64 payloads to the protocol limit, and reuses its pixel/compression buffers
across frames. Gradient colors are cached once per pixel row for each canvas. A
tall history is transmitted as one canvas for its complete cell rectangle. The
text renderer still owns layout and advances the cursor with spaces, keeping
the graphics backend isolated from collectors and pane geometry. Active sample
caps use a crisp one-pixel corner inset when `mini_graph_cap = rounded`; idle
baselines remain rectangular and continuous. `block` skips that inset. Neither
mode uses antialiasing or fractional pixel coordinates.

Direct-terminal frames alternate between z-index banks. The new bank is fully
transmitted before the preceding bank is deleted, avoiding a destructive blank
interval while retaining only the current set of image placements.
Multiplexer sessions keep the frame-wide clear-first transaction expected by
mnfld's bounded retained-graphics subset; their compositor owns outer-terminal
replacement ordering.
