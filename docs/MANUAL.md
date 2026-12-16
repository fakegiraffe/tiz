# Tiz user manual

Tiz is an interactive system monitor for Linux and Apple Silicon macOS.
You can watch the whole machine, then focus the process graph on one PID
while you continue to browse the table.

[Start Tiz](#start-tiz) · [Panes](#read-the-panes) · [Processes](#find-and-follow-a-process) ·
[Graphics](#terminal-graphics) · [Configuration](#configure-tiz) · [Troubleshooting](#troubleshooting)

## Start Tiz

Build from the repository root with Zig 0.17.x. Linux builds need libc headers
and the zlib development library. On Apple Silicon, use macOS 13 or newer.
Choose a UTF-8 terminal with truecolor support.

```sh
zig build -Doptimize=ReleaseFast
./zig-out/bin/tiz
```

No configuration file is required. Start with a window around 140 columns
by 50 rows to see several panes at once. Tiz adapts as you resize it.
Press `q` to quit. If you're typing a search, press `Esc` first.

To read the local command reference after building, run
`man ./zig-out/share/man/man1/tiz.1`. To install the program and manual page
under your home directory, run the following command.

```sh
zig build -Doptimize=ReleaseFast --prefix "$HOME/.local"
```

Use `tiz` once `$HOME/.local/bin` is on your `PATH`. If `man tiz` can't
find the installed page, open it with `man "$HOME/.local/share/man/man1/tiz.1"`.

## Read the panes

Press the number in a pane's border to collapse or expand it. In the
[example screenshot](../assets/tiz.png), `5` opens the collapsed Pressure
pane. When Tiz starts without a supported GPU or with `gpu_panel = false`,
Memory becomes pane `2` and Processes becomes pane `6`. Collapsing an
existing GPU pane keeps its number.

| Pane | With GPU | Without GPU | What to look for |
| --- | ---: | ---: | --- |
| CPU | 1 | 1 | Compare overall load with individual cores. A single busy core can be easy to miss in the average. |
| GPU | 2 | — | Utilization over time, plus memory, clock, temperature and power readings where available. |
| Memory | 3 | 2 | Used RAM includes compressed memory. Check swap and page-in/page-out rates for recent activity. |
| Disk | 4 | 3 | Capacity and combined read/write rate for each mounted filesystem. An up arrow means reads dominate, a down arrow means writes dominate. |
| Pressure | 5 | 4 | CPU, memory and I/O contention on Linux. CPU activity, memory pressure state and root storage activity on macOS. |
| Network | 6 | 5 | Download above the center line and upload below it, on a shared scale. `Top` is the peak rate and `Total` is the interface byte counter. |
| Processes | 7 | 6 | A sortable table with per-process CPU histories and, when space permits, a larger graph for the focused PID. |

On Linux, **Pressure** shows how much of the sampling interval at least one
task spent waiting for a resource. For example, 20% CPU pressure means that
for one fifth of the interval, at least one runnable task was waiting for CPU
time. The 10-second, 1-minute and 5-minute averages help distinguish a short
spike from sustained contention.

The **Disk** history shows device busy time on Linux and throughput on
macOS. On macOS, `Disk I/O` covers the backing device and `Vol I/O` covers
the volume. The rate beside the graph is in bytes per second.

## Find and follow a process

1. Press `/` and type `tiz`. The table filters on each keystroke. The
   count in the border shows matches out of all processes.
2. Move the highlight with `↑` or `↓`. The detail graph keeps following
   the previously focused PID while you browse.
3. Press `Enter` to focus the highlighted PID and restore the full table.
   To abandon the search or leave browsing without changing focus, press `Esc`.

Search matches literal, case-insensitive substrings of the process name,
command line, username or decimal PID. For example, `/123` also finds PID
`4123`. Each edit moves the highlight to the first match. Use `Backspace`
to remove a character. While searching, `q` and the pane numbers are input.
With no matches, shorten the query or press `Esc`.

You can also browse directly with `↑` and `↓`. Press `←` or `→` to cycle
through **CPU lazy**, **RAM**, **PID** and **Name**. CPU lazy ranks by
lifetime average CPU usage and promotes newly busy processes. To start with
the highest current CPU usage first, set `process_sort = cpu_direct`.

Focus follows the PID across refreshes and sort changes, even when a search
hides its row. If it exits, Tiz picks the nearest remaining row. The detail
box shows the process state, elapsed time, owner and command, along with
these measurements when available.

- **CPU** counts one fully busy core as 100% by default. A process using two
  cores can reach 200%. Set `process_per_core = false` to use the whole
  machine as 100%.
- **RSS** is resident memory. **Mem** expresses it as a share of physical RAM.
- **IO/R** and **IO/W** are cumulative bytes read and written by the process.
  A `--` means the counter is unavailable.

## Terminal graphics

Tiz is designed for the [Kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/).
It draws graph histories in pixels and keeps labels, borders and current-value
meters in terminal cells. See the [terminal list](../README.md#terminal-graphics)
for Linux and macOS options.

| Setting | Behavior |
| --- | --- |
| `graph_renderer = auto` | Default. Use pixel graphs when Tiz detects support and knows the exact cell dimensions. Otherwise use Unicode Braille. |
| `graph_renderer = braille` | Use text graphs. Set `cpu_graph = block` if you prefer blocks for the main CPU graph. |
| `graph_renderer = kitty` | Assume protocol support in a direct terminal. Exact cell dimensions are still required. Multiplexers must still answer the graphics query. |

If graphs look like rows of dots, try `auto` in a new window outside your
terminal multiplexer. If the graphs are smooth there, the multiplexer may
be blocking the graphics query or cell-size reply. For square tops on pixel
graphs, set `mini_graph_cap = block`. The default is `rounded`.

## Configure Tiz

Tiz reads `$HOME/.config/tiz/tiz.conf` at startup. Use `-c` to select a
different file for one run. To try a supplied configuration from the
repository root, choose the command for your platform.

```sh
# Linux
./zig-out/bin/tiz -c "$PWD/tiz.example.conf"

# macOS
./zig-out/bin/tiz -c "$PWD/tiz.macos.conf"
```

On Linux, copy the example and its theme together to keep the relative
theme path valid. The `-i` flag prompts before overwriting an existing file.

```sh
mkdir -p "$HOME/.config/tiz/themes"
cp -i themes/default.theme "$HOME/.config/tiz/themes/default.theme"
cp -i tiz.example.conf "$HOME/.config/tiz/tiz.conf"
```

On macOS, the supplied configuration works without a separate theme.

```sh
mkdir -p "$HOME/.config/tiz"
cp -i tiz.macos.conf "$HOME/.config/tiz/tiz.conf"
```

Alternatively, start with a small file. This example gives extra height to
the process table, refreshes twice per second and uses Celsius for the CPU
temperature meter.

```ini
refresh_ms = 500
layout_primary = process
graph_renderer = auto
process_sort = cpu_lazy
temperature_unit = celsius
cpu_temp_cold = 32
cpu_temp_critical = 80
disk_mounts = /
```

- Set `network_interface` to the interface you use. List names with
  `ls /sys/class/net` on Linux or `ifconfig -l` on macOS. The examples use
  `eth0` and `en0` respectively.
- List exact mount points separated by commas, such as `disk_mounts = /, /boot`.
  Only mounted paths appear.
- Set `refresh_ms` between `100` and `60000`. The default is `1000`.
- Keep keys and named values lowercase. Put `#` comments on their own
  lines. Color settings in the configuration override the theme.

Restart Tiz after editing. Keyboard changes last for the current session.
See the [configuration reference](CONFIGURATION.md) for all settings and colors.

## Troubleshooting

| Symptom | What to try |
| --- | --- |
| `terminal too tiny` or missing process details | Enlarge the window. Collapse other panes to give Processes more rows. |
| No network rates | Check `network_interface` against the active interface. Allow a second sample for rates to appear. |
| A core has a percentage but no graph | The default graph threshold is 5%. Set `inlay_graph_min_percent = 0` to show light activity. |
| Missing battery or disk icons | Select a Nerd Font in your terminal for the optional symbols. |
| A configuration fails to load | Check the reported file and line, then check that `-c` and the theme point to readable files. |
| Missing sensor readings | Some counters depend on hardware, drivers or permissions. On Apple Silicon, run `./zig-out/bin/tiz --sensor-diagnostics` for a ten-second report. See the [macOS notes](MACOS.md). |

Before sharing a screenshot, check the Network and Processes panes for
hardware addresses, usernames and private command-line arguments.
