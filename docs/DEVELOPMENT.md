# Development guide

Apple Silicon build and device-test instructions are in [MACOS.md](MACOS.md).
`zig build check -Dtarget=aarch64-macos.13.0` cross-compiles the app and tests;
`bash scripts/package-macos.sh` produces a separate ReleaseSafe Mac bundle.

## Prerequisites

The current tree targets Zig 0.17.0 and Linux. `build.zig` translates
`src/libc.h` into a Zig module for the disk collector's `statvfs` bindings,
links libc for that call, and links the system zlib for Kitty image compression.
Building therefore requires libc headers and the zlib development library.
Runtime feature availability also depends on:

- procfs mounted at `/proc`;
- sysfs mounted at `/sys`;
- a UTF-8, truecolor terminal with Braille/block glyphs;
- optionally, NVIDIA's NVML shared library for NVIDIA GPU telemetry; or
- an Intel `xe` DRM device exposing GT idle residency for Intel GPU telemetry.

No external command-line monitoring programs are runtime dependencies.

## Build and test

From the repository root:

```sh
zig build test
zig build -Doptimize=ReleaseFast
```

In a constrained or shared development environment, keep Zig caches in `/tmp`:

```sh
ZIG_GLOBAL_CACHE_DIR=/tmp/tiz-zig-global-cache \
ZIG_LOCAL_CACHE_DIR=/tmp/tiz-zig-local-cache \
zig build test

ZIG_GLOBAL_CACHE_DIR=/tmp/tiz-zig-global-cache \
ZIG_LOCAL_CACHE_DIR=/tmp/tiz-zig-local-cache \
zig build -Doptimize=ReleaseFast
```

The installed executable is produced through the normal Zig build steps. Run
with compiled/default configuration or an explicit development file:

```sh
zig build run
zig build run -- -c "$PWD/tiz.example.conf"
```

Intel Xe shared-memory usage requires the narrow Linux performance-monitoring
capability. Apply it to the final installed file, and reapply it whenever that
file is replaced:

```sh
sudo setcap cap_perfmon=ep /usr/local/bin/tiz
getcap /usr/local/bin/tiz
```

Frequency and utilization remain available without this capability. Do not use
`CAP_SYS_ADMIN` merely for memory accounting.

Because tiz takes over the terminal, automated smoke tests should preferably
use a PTY rather than redirecting stdin from a plain pipe.

## CPU sensor access

Rock64 CPU temperature is read directly from `soc_thermal` hwmon or the
`soc-thermal` thermal zone; installing or invoking `lm_sensors` is unnecessary.

If CPU watts work as root but not as your normal user, the RAPL package
`energy_uj` counter is permission-restricted. Tiz now reports `Pwr denied`
when discovery encounters this and no readable hwmon fallback exists. The
`CAP_PERFMON` capability used for Intel GPU memory accounting does not grant
filesystem read access to this counter.

Inspect the actual package path and your primary group:

```sh
find -L /sys/class/powercap -maxdepth 3 -name energy_uj -ls
cat /sys/class/powercap/intel-rapl:0/name
id -gn
```

For a `package-0` counter at that example path, grant group read access using
the group reported by `id -gn` in place of `YOUR_GROUP`:

```sh
sudo chgrp YOUR_GROUP /sys/class/powercap/intel-rapl:0/energy_uj
sudo chmod g+r /sys/class/powercap/intel-rapl:0/energy_uj
cat /sys/class/powercap/intel-rapl:0/energy_uj
```

Run the final `cat` and restart tiz as your normal user. This grants read access
to that group's members while retaining root ownership. Sysfs permissions reset
when the device is recreated, including after reboot. An Intel RAPL udev rule
can reapply the same permissions; save the following, with `YOUR_GROUP`
replaced, as `/etc/udev/rules.d/99-tiz-powercap.rules` on the affected machine:

```udev
ACTION=="add", SUBSYSTEM=="powercap", KERNEL=="intel-rapl*", ATTR{name}=="package-*", RUN+="/usr/bin/chgrp YOUR_GROUP /sys%p/energy_uj", RUN+="/usr/bin/chmod g+r /sys%p/energy_uj"
```

Reload rules with `sudo udevadm control --reload-rules`; the rule applies to
subsequent device-add events. The commands above apply the current-session
permissions immediately. MMIO package paths can be used the same way. Neither
battery power nor USB adapter power is substituted for CPU package power.

## Source navigation

Start with these files according to the task:

| Change | Primary files |
| --- | --- |
| Add/read a Linux metric | Its collector module, then `main.zig` integration |
| Change graph geometry | `graph.zig`, then focused render tests |
| Change a color ramp, box, or pane content | `render.zig` |
| Change allocation or pane proportions | layout functions in `main.zig`, render compact modes |
| Add a key or theme color | `config.zig`, `tiz.example.conf`, `themes/default.theme`, config tests |
| Change keyboard behavior | `terminal.zig` decoder and `main.zig` dispatch |
| Change process sorting, search, or selection | `process.zig` for sorting, `process_table.zig` for search and selection, `main.zig` for input dispatch |
| Change build linkage | `build.zig` |

Use [MODULES.md](MODULES.md) for source semantics and
[REGRESSIONS.md](REGRESSIONS.md) before changing a graph helper.

## Adding a pane

A new pane should normally be implemented in this order:

1. **Define a compact sample.** Decide which fields are instantaneous,
   cumulative, derived deltas, or optional.
2. **Write the collector.** Read direct Linux interfaces; establish the first
   counter baseline; handle disappearance and wrap; avoid presentation logic.
3. **Add collector tests.** Test parsers with small fixture strings where
   possible rather than depending only on the development machine.
4. **Add configuration.** Include visibility and necessary source choices,
   validate limits, and document defaults/aliases.
5. **Choose history semantics.** Fixed/dynamic capacity, raw versus capture-time
   normalized, and tall versus mini graph must be explicit.
6. **Integrate conditional sampling.** Hidden panes should not do expensive work
   unless another visible consumer requires their data.
7. **Add layout.** Specify collapsed, compact, minimum, preferred, and missing
   behavior. Test whole-screen effects at realistic small sizes.
8. **Render from sample state.** Keep kernel/device reads out of `render.zig`.
9. **Add the pane to dynamic numbering.** The label and key action must use the
   same module-order source.
10. **Test absence.** Unsupported hardware, permissions, unmounted sources, and
    transient read failures must not corrupt neighboring layout.
11. **Profile idle and refresh cost.** Especially if the collector enumerates
    many paths or devices.

Do not assume that `panel = false`, user collapse, and source unavailable are
the same state. GPU demonstrates why these states can have different layout
semantics.

## Adding a new view of existing data

For a new orientation or graph style:

1. reuse the existing collector sample;
2. add a small enum/bool config key with a clear default;
3. branch in layout/rendering, not collection;
4. state its minimum/preferred dimensions;
5. test both old and new styles; and
6. verify resize transitions in both directions.

The horizontal/vertical memory modes and CPU line/block meter are current
examples. A future vertical disk or alternate network view should follow the
same pattern.

## Graph implementation guide

### Select the right time model

Use `graph.zig` for tall aggregate graphs and `mini_graph.zig` for one-row
graphs. Both retain two adjacent samples per terminal cell. In the Braille
fallback, mini samples map to the left and right dot columns of a completed
glyph. The glyph receives one direct foreground color because ANSI cannot color
its two dot columns independently.

Right-align the logical mini history so the newest sample occupies the final
dot column. On consecutive refreshes an impulse moves exactly one Braille dot
column to the left. Every mini position must contribute a baseline dot,
including idle; do not use seek-back overlays, underline planes, phase caches,
or generation-gated render state.

Glyph height and color remain separate. Positive activity fills one through
four Braille rows using `ceil(activity * 4)`. Active glyphs use their heat color
directly, without interpolating from idle gray. The Kitty backend uses the same
logical samples but draws them independently into exact, integer-aligned cell
pixels through `kitty_graphics.zig`; exact PTY geometry is preferred and a
`CSI 16 t` cell-size reply covers terminals whose window totals include
padding. Multi-row histories use one canvas for the whole graph, never one
image per terminal row.

### Ring order

Treat `head` as the next write position. Iterate oldest to newest from `head`,
take only the samples that fit, and left-pad shorter histories so the newest
sample remains at the right edge. Test wrap-around explicitly; an incorrect
starting index can look like lateral jitter. Both graph types read their rings
statelessly, so repeated redraws are identical by construction.

### Percentages versus rates

Percentages have a fixed natural scale `[0, 1]` or `[0, 100]` and can remain raw
in history. Byte rates require an adaptive display scale. If the goal is for a
point's shape to remain unchanged as it travels, store its normalized height at
capture time.

### Color ownership

A history sample determines one half of a Braille glyph mask. ANSI cannot
assign different foreground colors within one terminal cell, so the fallback
chooses color only after both mini samples have been composed. Pixel graphics
may color the samples independently because they do not share a glyph.

### Label widths

Reserve stable columns for numbers whose formatted length changes. Recompute a
meter's width from pane geometry and its fixed field budget, not the current
text length.

### Minimum test patterns

Every graph helper should cover:

- all zero;
- one low nonzero sample;
- a single maximum impulse surrounded by zero;
- alternating low/high samples;
- wrap-around;
- width one and a normal width; and
- color equality/monotonicity if it owns a ramp.

## Configuration changes

When adding a key:

1. place a typed field and default in `Config`;
2. add a strict parser branch before the deferred-key fallback;
3. validate range and cross-field relationships;
4. add parser success/failure tests;
5. add a commented example to `tiz.example.conf` if users should discover it there;
6. update [CONFIGURATION.md](CONFIGURATION.md); and
7. record a durable semantic choice in [DECISIONS.md](DECISIONS.md) when
   appropriate.

Do not rely on the deferred prefix behavior as an implementation. It only keeps
some older names from rejecting a config while work is incremental.

When adding a color, also update `Colors`, `applyColor`, the default theme, and
the color table in the config documentation. Renderer literals should be
limited to ANSI mechanics, not semantic RGB values.

## Performance review

For each recurring refresh path, ask:

- Does it run while its pane is hidden?
- Does it allocate after initialization?
- Does it scan an unbounded namespace?
- Can a system file block or return a much larger value than expected?
- Is a cumulative counter baseline handled correctly?
- Are strings bounded before being retained?
- Does render output cause a full clear unnecessarily?
- Does a 100 ms configured interval expose avoidable repeated work?

The process collector warrants special attention because `/proc` work scales
with process count. A new per-process field multiplies file reads by every PID.
Prefer extending an already-open parse when possible.

## Manual terminal verification

Unit tests validate glyph sequences and layout calculations, but interactive
changes should also be checked under changing load and geometry:

1. resize wider/narrower and taller/shorter repeatedly;
2. collapse and reopen every numbered pane;
3. test both GPU-present and GPU-absent numbering when possible;
4. hold Up/Down through a changing process list, then press Enter;
5. cycle process sorts with Left/Right;
6. generate a single burst and confirm it moves left one cell at a time;
7. observe idle graphs long enough to find blank/missing cells;
8. change a rate label across byte/KiB/MiB units and confirm graph width stays
   fixed;
9. mount/unmount a configured filesystem and verify disk row appearance; and
10. create CPU, memory, or I/O contention and verify the Pressure current meter
    and history advance; and
11. run at a representative 140×50 size to ensure network does not force an
    unnecessary CPU tiny fallback.

For rendering bugs, save both a screenshot and the smallest history sample
sequence that reproduces the issue. The sample sequence is what should become a
test.

## Documentation expectations

The documentation set has distinct roles:

- `CURRENT_STATE.md` says what a user can rely on now.
- `ARCHITECTURE.md` describes the system-wide design.
- `MODULES.md` records data-source semantics.
- `CONFIGURATION.md` is the public key/theme contract.
- `DECISIONS.md` preserves rationale.
- `REGRESSIONS.md` prevents repeated failure modes.

Update the smallest relevant set, but do not leave public config or known
limitations only in code comments.
