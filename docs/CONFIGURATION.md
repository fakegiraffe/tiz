# Configuration reference

The defaults below describe Linux. On macOS the default disk list is `/`, the
network interface is `en0`, and Pressure shows labeled activity estimates and native memory state.
See [MACOS.md](MACOS.md). Explicit config values
are retained across platforms; Linux device names are not rewritten.

## Syntax and loading

Tiz deliberately keeps the simple syntax established by the earlier tiz
projects:

```text
key = value
```

Blank lines and whole-line comments beginning with `#` are ignored. Inline
comments are not stripped, so a comment should be on its own line. Keys and
enumerated values are lowercase and case-sensitive.

The default file is:

```text
$HOME/.config/tiz/tiz.conf
```

Use an explicit file with:

```sh
tiz -c /absolute/or/relative/path/to/tiz.conf
```

If the default file is absent, tiz runs with compiled defaults. If a file named
with `-c` is absent, startup fails. Unknown command-line arguments are errors.
Configuration and theme files are each limited to less than 64 KiB.

## Precedence and themes

Values are applied in this order:

1. compiled defaults;
2. the theme named by `theme`; and
3. any color keys in the main configuration file.

This permits a complete theme plus a small local override:

```ini
theme = themes/default.theme
color_process_cursor_bg = #cc3399
```

A relative theme path is resolved relative to the main config file, not the
process working directory. Theme files accept only recognized color keys;
unknown theme entries are errors.

The Linux example `tiz.example.conf` loads `themes/default.theme`. Copy both
files when installing the configuration and preserve the relative theme path.

## Value conventions

Boolean keys accept:

- true: `true`, `yes`, or `1`
- false: `false`, `no`, or `0`

Colors must be six-digit RGB values with a leading hash, for example
`#238FFF`.

Configuration and theme parse errors are reported before the terminal UI
starts. Diagnostics include the source path and line number, plus the offending
key and value when available. For example:

```text
tiz: ./tiz.conf:84: unknown configuration key 'temp_steps'
```

## General and layout keys

| Key | Default | Accepted values / notes |
| --- | --- | --- |
| `theme` | none in compiled defaults | Theme path; the checked-in config uses `themes/default.theme`. |
| `refresh_ms` | `1000` | Integer from `100` through `60000`. |
| `layout_primary` | `process` | `process`, `cpu`, `memory`, `disk`, `pressure`, `network`, `balanced`; aliases `proc`, `ram`, `psi`, `net`. |
| `graph_renderer` | `auto` | `auto`, `kitty`, or `braille`. `auto` prefers native-resolution Kitty graphics when the protocol is available and otherwise uses Braille. The former `mini_graph_renderer` name remains an alias. |
| `mini_graph_cap` | `rounded` | `rounded` or `block`. Controls active sample caps in the native Kitty/Ghostty backend. |

`primary_panel` is an alias for `layout_primary`.

The Kitty backend is used only when exact integral cell-pixel dimensions are
available, which avoids terminal image scaling and blur. Tiz first uses PTY
pixel geometry; if totals are missing, padded, or non-divisible, it requests the
authoritative cell pitch with `CSI 16 t`. Direct Kitty and Ghostty sessions take
a fast environment-detection path, including Ghostty's `TERM_PROGRAM` marker. Other terminals and
multiplexers are enabled only when they answer a Kitty graphics capability
query; this lets a supporting Zellij version work without assuming that every
Zellij release passes images. `kitty` forces another direct terminal but still
requires a multiplexer to prove support.

The setting covers all historical graphs: aggregate CPU, GPU, selected process,
network, per-core and process rows, page activity, disk I/O, and pressure. Text,
labels, pane borders, and current-value bars remain ordinary terminal cells.
Native samples have crisp one-pixel rounded caps by default;
`mini_graph_cap = block` restores rectangular caps. The key retains its name
for configuration compatibility. Braille rendering is unchanged.

## CPU keys

| Key | Default | Accepted values / notes |
| --- | --- | --- |
| `cpu_graph` | `braille` | `braille` or `block` for the aggregate graph's text fallback. |
| `core_inlay` | `true` | Show the right-side per-core panel. Alias: `inlay`. |
| `cpu_compact` | `true` | In lower-primary layouts, shorten CPU below a 64-row post-GPU budget and flow cores into columns. `false` restores the fixed 22-row preference. |
| `inlay_line_w` | `16` | Minimum graph width per core; integer `4`–`40`. The actual width responds to terminal size. |
| `inlay_graph_min_percent` | `5` | Minimum measured utilization that lights a per-core mini graph. Accepts whole percentages from `0` through `100`, inclusive. Set `0` to show any positive activity. |
| `inlay_width_percent` | `40` | Preferred complete inlay width; integer `33`–`50`. The aggregate graph always retains at least half of the pane. |
| `inlay_vpos` | `middle` | Legacy compatibility key. `top`, `middle`, and `bottom` remain accepted, but the inlay is always vertically centered. |
| `inlay_percent` | `right` | `right` or `off`. |
| `inlay_percent_heat` | `true` | Ramp displayed percentages toward the hot color from 75% to 100%. |
| `inlay_heat_source` | `usage` | `usage` or `temperature`. Alias: `inlay_color_source`. |
| `inlay_temp_cool` | `40` | Temperature-source color ramp lower bound in Celsius; `-50`–`200`. |
| `inlay_temp_hot` | `90` | Temperature-source color ramp upper bound in Celsius; `-50`–`200` and greater than cool. |
| `inlay_cpu_bar` | `line` | Aggregate meter style: `line` or `blocks`. Alias: `inlay_bar_style`. |
| `temperature_unit` | `fahrenheit` | `fahrenheit`/`f`, `celsius`/`c`, or `kelvin`/`k`. Alias: `cpu_temp_unit`. |
| `cpu_temp_cold` | `90` | Heat-meter cold threshold in the selected display unit; `-459`–`1000`. |
| `cpu_temp_critical` | `150` | Heat-meter hot threshold in the selected unit; greater than cold. |
| `temperature_color_steps` | `5` | Number of uniform rollback bands; integer `2`–`5`. Used only when `temperature_bar_gradient = false`. |
| `temperature_bar_gradient` | `true` | Interpolate a distinct CPU-ramp color for every temperature-meter cell. `false` restores the uniform configurable-band palette. |
| `frequency_unit` | `ghz` | `ghz` or `mhz`. Alias: `cpu_frequency_unit`. |
| `battery_bar` | `true` | Show the ten-segment battery meter when a system battery exists. When false, retain the exact percentage without the segments. |
| `battery_critical_percent` | `15` | Discharging-state warning threshold, integer `6`–`100`. The state turns red at the fixed 5% danger threshold. |
| `battery_color_steps` | `5` | Number of uniform rollback bands; integer `2`–`5`. Used only when `battery_bar_gradient = false`. |
| `battery_bar_gradient` | `true` | Interpolate a distinct CPU-ramp color for every filled battery segment. `false` restores the uniform configurable-band palette. |

The wider core-inlay defaults are intentionally reversible. To restore the
earlier one-third layout and 12-cell preferred histories, use:

```ini
inlay_width_percent = 33
inlay_line_w = 12
```

The two temperature ranges serve different purposes. `inlay_temp_cool/hot` are
stored in Celsius and color individual core histories when
`inlay_heat_source = temperature`. `cpu_temp_cold/critical` use the configured
display unit and control the aggregate CPU heat bar. Both views continuously
interpolate the CPU graph's blue-green-pink ramp. Each filled meter cell gets a
color based on its fixed position rather than changing to one uniform
current-temperature color. `temperature_color_steps` selects two through five
bands only when the continuous gradient is disabled for rollback.

The battery meter is centered in the CPU border and always includes its exact
percentage. Its ten `■` cells represent successive 10% charge bands. The final
two filled cells occupy the hot-pink end of the CPU ramp, while additional
charge reveals green and then blue segments. Colors stay fixed by segment, and
each segment is interpolated independently, so a full meter shows the smoothest
gradient its ten-cell geometry permits. `battery_color_steps` selects two
through five bands only when the continuous gradient is disabled for rollback.
Systems without a suitable system battery omit the indicator regardless of
`battery_bar`. A Nerd Font battery, plug, or bolt
icon is paired with `DIS`, `AC`, or `CHG`; an unrecognized kernel state appears
as `UNK`. The text remains readable when the private-use icon is unavailable.
Charging uses the battery charging color. AC and ordinary discharging use the
neutral text color; discharging at `battery_critical_percent` or below and
unknown status use the critical color; discharging at 5% or below uses the
danger color. While discharging, an available time-to-empty estimate follows
the percentage as `~3h42m left`. It is omitted when the kernel and charge-rate
data cannot provide an estimate, and it yields to the core battery indicator on
narrow borders.

To restore the immediately preceding uniform blue-yellow-orange-red-pink meter
behavior without reverting code, use:

```ini
temperature_bar_gradient = false
battery_bar_gradient = false
```

Example matching the current design:

```ini
cpu_graph = braille
graph_renderer = auto
mini_graph_cap = rounded
core_inlay = true
cpu_compact = true
inlay_line_w = 16
inlay_graph_min_percent = 5
inlay_width_percent = 40
inlay_cpu_bar = line
inlay_heat_source = usage
inlay_percent_heat = true
temperature_unit = fahrenheit
cpu_temp_cold = 90
cpu_temp_critical = 150
temperature_color_steps = 5
temperature_bar_gradient = true
frequency_unit = ghz
battery_bar = true
battery_color_steps = 5
battery_bar_gradient = true
```

## GPU key

| Key | Default | Accepted values / notes |
| --- | --- | --- |
| `gpu_panel` | `true` | Boolean. If enabled but NVIDIA NVML or supported Intel Xe discovery fails, the pane is omitted completely. |

On Apple Silicon macOS, `gpu_panel` enables the IOKit IOAccelerator collector.
It draws the driver utilization history, optional GPU allocations in system
memory, and separately labeled physical RAM. No dedicated VRAM is inferred.
The Linux behavior described below is unchanged.

This is a visibility preference, not a backend selector. NVIDIA NVML is tried
first. Intel GPUs using the Linux `xe` driver use GT idle-residency deltas for
utilization and the driver's actual-frequency sysfs value for the graphics
clock. Unsupported drivers remain omitted.

## Memory keys

| Key | Default | Accepted values / notes |
| --- | --- | --- |
| `memory_panel` | `true` | Boolean. Alias: `ram_panel`. |
| `memory_graph` | `horizontal` | `horizontal` or `vertical`. Alias: `ram_graph`. |
| `memory_show_swap` | `true` | Show/hide swap rows. |
| `memory_show_compressed` | `true` | Show/hide the compressed portion of Used RAM. When shown, the label is `Used (comp)` with `(comp)` dimmed. |
| `memory_page_activity` | `true` | Show page-in/page-out rates and histories. Alias: `ram_page_activity`. |

Changing graph orientation affects presentation only; both layouts consume the
same memory sample.

## Disk keys

On macOS the activity graph shows throughput using an adaptive scale, with
`Disk I/O` for backing-device counters and `Vol I/O` for volume-only counters.
The normal rate column and read/write direction colors apply. The Linux
busy-time graph retains its existing behavior. See [MACOS.md](MACOS.md) for
APFS scope and scaling semantics.

| Key | Default | Accepted values / notes |
| --- | --- | --- |
| `disk_panel` | `true` | Boolean. |
| `disk_show_free` | `false` | Show the redundant free-capacity bar beneath Used. |
| `disk_io_direction` | `true` | Show a subtle Nerd Font arrow for the dominant current read/write direction. |
| `disk_pressure_cards` | `true` | Use the quiet two-row-card hierarchy for full Disk and Pressure layouts. `false` restores the previous labeled rows. |
| `disk_mounts` | `/boot, /, /mnt/backup, /mnt/clone` | Comma-separated absolute mount paths; alias `disk_mountpoints`. |

There may be at most 16 paths, each shorter than 128 bytes. Trailing slashes are
normalized away except for root. Only exact paths present in the current mount
table are rendered.

The Used and Free bars are complementary views of the same capacity. Tiz shows
only Used by default, reducing each mounted filesystem from four content rows
to three. In the default card layout those rows contain a mount/usage summary,
an I/O history aligned with the usage bar, and a blank visual separator. Set
`disk_show_free = true` to use the separator row for Free and add a new blank
row beneath it.

The card summary places mount name, exact used percentage, a short capacity bar,
and used/total values on one scan line. Its second row labels the unframed
history `I/O`; the history aligns with and exactly matches the capacity bar's
width. The value column used by the capacity text above is reused for the
left-aligned current read-plus-write throughput, without a redundant `Now`
label. The rate is averaged over the latest refresh interval. With
`disk_io_direction = true`, `nf-fa-arrow-up` immediately after the graph means
the current interval is read-dominant and `nf-fa-arrow-down` means it is
write-dominant. Idle, equal, and initial samples leave the indicator cell blank.
Read and write indicators use `color_disk_read` and `color_disk_write`.
`disk_pressure_cards = false` restores the previous mount header, framed
`IO% [ … ]`, and full-width `Used:` row exactly. The fixed history ring covers
the full supported 512-column graph width at two samples per cell.

To monitor additional filesystems, you can extend the mount list.

```ini
disk_pressure_cards = true
disk_show_free = false
disk_io_direction = true
color_disk_read = #238FFF
color_disk_write = #FF0080
disk_mounts = /boot, /, /mnt/vm/, /mnt/backup, /mnt/clone
```

The parser normalizes that to `/mnt/vm`. Unmounted entries such as
`/mnt/clone` stay configured but do not consume pane rows.

## Pressure key

| Key | Default | Accepted values / notes |
| --- | --- | --- |
| `pressure_panel` | `true` | Show CPU/Mem/I/O cards: Linux PSI, or macOS labeled activity estimates/native memory state. Alias: `psi_panel`. |

On macOS the pane uses the same CPU/Mem/I/O bar/history card layout. CPU shows
active-time utilization labeled `CPU activity`; Mem shows Normal/Warn/Crit
native state; I/O shows root storage throughput labeled `disk activity` (or
`vol activity`) with an adaptive scale printed beside its history. These are
activity estimates and native memory severity, with no fabricated PSI figures.
Thermal state is an annotation beside the CPU history. CPU/I/O need a baseline.
The pane starts expanded unless an existing config explicitly disables it.
`disk_pressure_cards` selects the same card/legacy rendering as Linux; source
labels retain their meaning in either mode. The PSI description below applies to Linux.

Each resource row shows the current `some` pressure: the percentage of the
most recent Tiz sampling interval during which at least one task was stalled.
It is derived from the kernel's cumulative microsecond counter rather than the
smoothed `avg10` value, so short contention spikes remain visible. The first
sample uses `avg10` until a delta baseline exists.

At its natural height, each resource uses a two-row card plus a blank separator.
The first row combines its name, exact current value, a short fixed-scale meter,
and `avg10`; the second aligns an unframed history beneath that meter and shows
the kernel's `avg60` and `avg300` values as human-readable `1m` and `5m`
percentages at right. Any positive current value retains at least one visible
meter cell while the number remains exact. At narrower widths, `5m` is omitted
before `1m`.
`disk_pressure_cards = false` restores the previous `avg10` header, framed
`PSI%` history, and separate full-width `Now:` meter. Seven- and five-row compact
layouts keep their established combined rows in either mode. If
`/proc/pressure` is absent or unreadable, the pane reports Linux PSI as
unavailable. See the
[kernel PSI documentation](https://docs.kernel.org/accounting/psi.html) for the
source semantics.

Natural-height Pressure and Disk quiet-card histories use the exact width and
horizontal position of their first-row meter. Pressure compact fallbacks and
legacy framed rows retain their responsive trailing inset. At normal width the
Pressure meter/history pair uses 22 cells, leaving at least one cell before the
longest `1m`/`5m` text. Pane dimensions, row counts, compact fallbacks, and
sampling history are unchanged.

## Network keys

| Key | Default | Accepted values / notes |
| --- | --- | --- |
| `network_panel` | `true` | Boolean. Aliases: `net_panel`. |
| `network_interface` | `enp6s0` | Linux interface name, at most 15 bytes, with no slash or whitespace. |

`net_iface` and `net_device` are aliases for `network_interface`.

## Process keys

| Key | Default | Accepted values / notes |
| --- | --- | --- |
| `process_panel` | `true` | Boolean. Alias: `proc_panel`. |
| `process_sort` | `cpu_lazy` | `cpu_lazy`, `cpu_direct`, `memory`, `pid`, or `name`; `mem` aliases `memory`. |
| `process_per_core` | `true` | Normalize process CPU so one fully occupied core is about 100%. |
| `process_cpu_graphs` | `true` | Show CPU mini histories in process rows. |

Aliases are `proc_sort`/`proc_sorting`, `proc_per_core`, and
`proc_cpu_graphs`. Left/Right interactively cycles lazy CPU, memory, PID, and
name; it does not change the file on disk.

## Theme color keys

The following are all active color keys and their built-in/default-theme
values.

### Global, CPU, and process

| Key | Default | Use |
| --- | --- | --- |
| `color_border` | `#444444` | Pane borders and subdued separators. |
| `color_title` | `#238FFF` | Pane titles. |
| `color_graph` | `#238FFF` | Low/base aggregate CPU graph. |
| `color_graph_mid` | `#10EE9C` | CPU mid-ramp, frequency, and load average. |
| `color_graph_high` | `#FF0080` | High CPU and hot per-core end. |
| `color_text` | `#c8c8c8` | Default text. |
| `color_process` | `#10EE9C` | Process headings and detail labels. |
| `color_process_control` | `#FF9215` | Process sort angle controls. |
| `color_process_cursor_bg` | `#FF0080` | Temporary process cursor background. |
| `color_process_cursor_fg` | `#c8c8c8` | Temporary process cursor foreground. |

Aliases: `color_proc` and `color_process_label` select `color_process`;
`color_selected_bg/fg` select the process cursor colors.

### Temperature, battery rollback, and core inlay

The default persistent temperature and battery gradients use
`color_inlay_graph`, `color_graph_mid`, and `color_graph_high`, exactly like CPU
graphs. The dedicated temperature and battery band keys below remain available
for the uniform rollback modes.

| Key | Default | Use |
| --- | --- | --- |
| `color_temperature` | `#238FFF` | Cool/base temperature in uniform rollback mode. |
| `color_temperature_warm` | `#FFD700` | Warm temperature in uniform rollback mode. |
| `color_temperature_mid` | `#FF9215` | Middle rollback band and CPU power. |
| `color_temperature_hot` | `#FF0000` | Hot temperature in uniform rollback mode. |
| `color_temperature_high` | `#FF0080` | Critical temperature in uniform rollback mode. |
| `color_battery_full` | `#238FFF` | Full-charge color in uniform rollback mode. |
| `color_battery_high` | `#FFD700` | High-charge color in uniform rollback mode. |
| `color_battery_mid` | `#FF9215` | Middle color in uniform rollback mode. |
| `color_battery_low` | `#FF0000` | Low-charge color in uniform rollback mode. |
| `color_battery_empty` | `#FF0080` | Nearly-empty color in uniform rollback mode. |
| `color_battery_charging` | `#10EE9C` | Charging state icon and label. |
| `color_battery_critical` | `#FF9215` | Critical discharging and unknown states. |
| `color_battery_danger` | `#FF0000` | Discharging at 5% or below. |
| `color_inlay_border` | `#444444` | CPU inlay border. |
| `color_inlay_label` | `#c8c8c8` | Core labels. |
| `color_inlay_graph` | `#238FFF` | Core graph base. |
| `color_inlay_percent` | `#c8c8c8` | Normal percentage text. |
| `color_inlay_idle` | `#333333` | One-row graph baseline and unfilled CPU inlay meters. |

### Memory, disk, and pressure

| Key | Default | Use |
| --- | --- | --- |
| `color_mem_used` | `#FF9215` | Used RAM. |
| `color_mem_avail` | `#238FFF` | Available RAM; alias `color_mem_available`. |
| `color_mem_cached` | `#238FFF` | Cached RAM. |
| `color_mem_free` | `#10EE9C` | Free RAM. |
| `color_mem_swap_used` | `#FF9215` | Used swap. |
| `color_mem_swap_free` | `#10EE9C` | Free swap. |
| `color_mem_bar_bg` | `#333333` | Empty memory-meter cells. |
| `color_mem_used_compressed` | `#B06FFF` | Compressed RAM segment/text. |
| `color_disk_used` | `#FF9215` | Disk used-space low end. |
| `color_disk_used_high` | `#FF0080` | Disk used-space high end. |
| `color_disk_free` | `#10EE9C` | Disk free-space low end. |
| `color_disk_free_high` | `#238FFF` | Disk free-space high end. |
| `color_disk_io` | `#10EE9C` | Disk busy mini graphs. |
| `color_disk_read` | `#238FFF` | Read-dominant Nerd Font direction arrow. |
| `color_disk_write` | `#FF0080` | Write-dominant Nerd Font direction arrow. |
| `color_pressure` | `#238FFF` | Low pressure and graph base. Alias: `color_psi`. |
| `color_pressure_mid` | `#FF9215` | Middle of the pressure ramp. Alias: `color_psi_mid`. |
| `color_pressure_high` | `#FF0080` | High pressure. Alias: `color_psi_high`. |

### Network and GPU

| Key | Default | Use |
| --- | --- | --- |
| `color_network_download` | `#238FFF` | Download low end. |
| `color_network_download_mid` | `#10EE9C` | Download middle. |
| `color_network_download_high` | `#FF9215` | Download high end. |
| `color_network_upload` | `#10EE9C` | Upload low end. |
| `color_network_upload_mid` | `#238FFF` | Upload middle. |
| `color_network_upload_high` | `#FF0080` | Upload high end. |
| `color_gpu` | `#238FFF` | GPU utilization low end. |
| `color_gpu_mid` | `#10EE9C` | GPU utilization middle. |
| `color_gpu_high` | `#FF0080` | GPU utilization high end. |
| `color_gpu_memory` | `#B06FFF` | Dedicated or shared GPU-memory meter. |
| `color_gpu_power` | `#FF9215` | GPU power meter. |

Network color aliases use `color_net_*` in place of `color_network_*`.

## Deferred compatibility keys

The parser currently accepts some established names without applying behavior,
so older evolving configurations do not fail before their module is ported.
This includes otherwise-unrecognized keys beginning with:

- `inlay_`
- `proc_`
- `color_`
- `battery_`

and these exact names:

- `core_inlay`
- `cpu_aggregate_rows`
- `info_box`
- `show_info_box`
- `info_cpu_model`
- `info_cpu_name`
- `process_mem_use_cpu_color`

Active keys listed above are parsed before this compatibility rule. Deferred
keys should not be treated as implemented features. New code should promote a
deferred key to a validated parser branch and document its actual behavior.
Theme files do not use this leniency: an unknown theme color is rejected.

## Complete example

```ini
theme = themes/default.theme
refresh_ms = 1000
layout_primary = process

cpu_graph = braille
graph_renderer = auto
mini_graph_cap = rounded
core_inlay = true
cpu_compact = true
inlay_line_w = 16
inlay_graph_min_percent = 5
inlay_width_percent = 40
inlay_percent = right
inlay_percent_heat = true
inlay_cpu_bar = line
inlay_heat_source = usage
temperature_unit = fahrenheit
cpu_temp_cold = 90
cpu_temp_critical = 150
temperature_color_steps = 5
temperature_bar_gradient = true
frequency_unit = ghz
battery_bar = true
battery_color_steps = 5
battery_bar_gradient = true

gpu_panel = true

memory_panel = true
memory_graph = horizontal
memory_show_swap = true
memory_show_compressed = true
memory_page_activity = true

disk_panel = true
disk_pressure_cards = true
disk_show_free = false
disk_io_direction = true
color_disk_read = #238FFF
color_disk_write = #FF0080
disk_mounts = /boot, /, /mnt/vm, /mnt/backup, /mnt/clone

pressure_panel = true

network_panel = true
network_interface = enp6s0

process_panel = true
process_sort = cpu_lazy
process_per_core = true
process_cpu_graphs = true
```
