# Apple Silicon macOS port

This development build targets ARM64 macOS 13 or newer. Device testing is on
an M1 Pro MacBook Pro (MacBookPro18,1), Golden Gate 27.0 build 26A428. The
executable and test suite are cross-compiled. Core monitoring, GPU utilization,
disk activity, CPU temperature, CPU power, and GPU power are confirmed working.
The device probe also reads GPU temperature. The GPU frequency mapping was
corrected for padded driver states. The Linux-style CPU/Mem/I/O activity cards
have been accepted in device testing. This revision adds measured M1 CPU
frequency ranges to the existing inlay title; CPU clocks need device validation.

## Run

Copy `dist/tiz-macos-aarch64/tiz` to the Mac, then run:

```sh
chmod +x tiz
./tiz
```

No Homebrew libraries or root access are required. Tiz uses libSystem and loads
the system CoreFoundation, IOKit, Disk Arbitration frameworks and
`/usr/lib/libz.1.dylib`. Power and CPU/GPU frequency load system libIOReport.
Thermal pressure loads system Foundation and the Objective-C runtime.
The normal `$HOME/.config/tiz/tiz.conf` is honored if present; otherwise macOS
defaults apply. A standalone binary does not require a config or theme.

The complete `dist/tiz-macos-aarch64.tar.gz` bundle includes a config and native
test executable. After extracting it:

```sh
cd tiz-macos-aarch64
./tiz-tests
./tiz -c ./tiz.conf
```

The tests call real macOS APIs for CPU, memory, root capacity, network, process
enumeration, and the optional internal battery. They do not change system
settings. A Linux-only permission fixture is skipped on Mac. Battery tests are
skipped if no readable internal battery is discovered.

## Implemented

| Area | macOS source |
| --- | --- |
| CPU | Mach aggregate/per-core load counters, CPU model via sysctl, load average, and M1-family active-cluster clock ranges from IOReport/DVFS in the inlay title. |
| CPU temperature | Hottest readable CPU thermal sensor through IOHID, with a read-only AppleSMC CPU-die fallback. Existing temperature units and heat colors apply. |
| CPU power | CPU-package SMC sensors (PCPC/PCPR), then verified M1-family macOS 27 CLPC CPU aggregate reports; independent Energy Model/PMP fallbacks. CPU-only energy, explicit units, observed publication intervals. |
| GPU | IOAccelerator utilization/allocation counters; IOReport GPU performance-state frequency and GPU-only watts; hottest readable GPU HID/SMC temperature. NVIDIA-style graph height and telemetry layout, with unified-memory labels. |
| Memory | Mach VM statistics, physical RAM, swap, compressor occupancy, page-in/out histories. Native page size is respected, including 16 KiB M1 pages. |
| Pressure | Linux-style CPU/Mem/I/O cards, with a current bar and immediately aligned history. CPU active time, native memory state, and adaptive root storage throughput are labeled as activity/state; system thermal state remains an annotation. |
| Processes | libproc enumeration, CPU/RSS, cached user identity, bounded command arguments, elapsed time, sorting, selected-process detail and I/O totals. Mach absolute CPU time is converted to nanoseconds. |
| Filesystems | Exact mount matching via getmntinfo and statvfs capacity; read/write throughput histories from IOKit storage counters. Disk Arbitration and IOService ancestry resolve APFS backing devices. |
| Network | 64-bit NET_RT_IFLIST2 counters, rates/history, hardware address. Default interface: en0. |
| Battery | Public IOPowerSources internal-battery capacity, charging/AC state, available time estimate. |
| Uptime | kern.boottime, including sleep. |

The existing layout, themes, keyboard controls, and graph engines are shared.
Kitty graphics remains conditional on terminal support and exact cell geometry;
other supported terminals use the text graphs.

Memory Available is estimated as free + inactive pages; Cached represents
inactive pages and Used is total minus that estimate. This is different from
Linux MemAvailable and Activity Monitor accounting. Compressed is the physical
compressor footprint. APFS volumes share container capacity; capacities from
multiple configured volumes are not additive. Protected/disappearing processes
are skipped; unreadable commands fall back to executable paths. Environment
variables are excluded from command strings.

With Apple GPU counters available, pane numbers are CPU 1, GPU 2, Memory 3,
Disk 4, Pressure 5, Network 6, Processes 7. If counters are unavailable the GPU
pane is omitted and following numbers close the gap. Pressure is enabled by
default; an existing `pressure_panel = false` still applies. Press its displayed
number (normally 5) to expand/collapse it. Arrows browse/sort processes, Enter
commits the selection, and q quits.

## Not implemented in this first build

- GPU-specific in-use memory, as distinct from the driver's allocated system
  memory counter. Total system RAM is never presented as dedicated VRAM.
- CPU live clocks on chips outside the M1 family. CPU/GPU clocks use measured
  performance-state residency; nominal clocks are not substituted.
- GPU enforced power limit and separate VRAM clock/utilization. The Apple
  power row displays measured watts without a fabricated power-cap percentage.
- Linux-style physical-disk busy percentage. macOS disk graphs show byte
  throughput instead, with the exact current rate beside the graph.
- Linux PSI CPU/memory/I/O stalled-time percentages and rolling averages. The
  macOS pressure pane uses labeled CPU/I/O activity estimates and native memory state.

The Apple GPU collector validates numeric counter types/ranges, accepts a real
zero as idle, and omits the pane if the driver provides no usable counters.
IOKit services and property keys are cached and all copied properties are
released each refresh. The native test executable now includes a live GPU
test so missing counters fail visibly during device testing. Live clock/power
tests allow time for energy counters to advance.

GPU counter keys are driver-provided and require device validation on each
supported macOS version. The monitor
does not invoke powermetrics, top, ioreg, or other shell commands on refresh.

### CPU temperature and power

Temperature uses the hottest readable CPU sensor, excluding GPU, battery,
SSD, and enclosure readings. HID services and SMC key metadata are discovered
once and cached. The SMC reader issues only key-info and read commands and
decodes float/fixed-point values; no fan or power-limit settings are changed.
All sensor resources are released on exit.

`Pwr` prefers readable PCPC/PCPR CPU-package sensors, without adding these
overlapping readings. On macOS 27.0/27.0.1, the next source is the AppleCLPC
CPU aggregate report for a recognized M1 or M1 Pro/Max driver bundle. Discovery
obtains the live registry driver ID and requests only the verified CPU report,
with nanojoule units. Unknown bundles and OS versions leave this source disabled.
This handles the named CPU counters remaining frozen on the tested M1 Pro.
The report mappings come from
[macmon's CLPC firmware analysis](https://github.com/vladkens/macmon/blob/main/docs/clpc-discovery.md).

Legacy IOReport fallbacks select aggregate CPU energy, per-die CPU energy,
or complete efficiency/performance cluster totals. The
base M1's `PMP` / `Energy Counters` group is subscribed independently of
`Energy Model`; an absent or frozen aggregate cannot block the fallback.
Cluster totals exclude overlapping per-core and fabric counters. GPU, DRAM,
battery, and whole-board power are excluded. Energy units are converted to
joules explicitly before calculating watts. Overlapping sources are never added.

Some macOS 27 CPU energy channels stall or publish infrequently. The IOReport
reader observes a publication baseline first, computes watts over the observed
publication interval, and holds a valid figure for at most three seconds.
Gaps over ten seconds establish a new baseline rather than producing a spike.
Frozen, missing, or unsupported counters remain `--W`. The native tests include
CPU temperature and advancing-power checks, plus a native test that IOReport
interprets the CLPC descriptor's identity, format, and units correctly. CPU
temperature and CLPC CPU power have been confirmed working on the M1 Pro.
See the [SMC key reference](https://github.com/dkorunic/iSMC/blob/master/smc/sensors.go)
and [macOS 27 energy observations](https://github.com/kennss/SiliconScope/blob/main/docs/ioreport-channels.md).

### CPU frequency

The CPU mini-graph/inlay title now uses its existing frequency range and
`frequency_unit = ghz` / `mhz` formatting on M1-family chips. The collector
subscribes once to IOReport `CPU Stats` / `CPU Complex Performance States` and
reads the actual device's `voltage-states1-sram` and `voltage-states5-sram`
frequency tables (with unsuffixed fallbacks). GPU uses the same table decoder.
No model-specific maximum or nominal `hw.cpufrequency` is substituted.

Efficiency/performance cluster names (`ECPU`, `PCPU`, `PCPU1`, and numbered or
die-prefixed variants) select the appropriate table. Fabric/per-core channels
are excluded. Each cluster's MHz is the active-residency-weighted average over
the refresh interval; the inlay shows the lowest and highest active-cluster
averages. Idle clusters do not force the lower bound to zero. An entirely
measured idle interval is 0–0; missing samples or a mismatched active state
make the reading unavailable. Unused zero-residency padding is accepted.

All discovered clusters must provide valid measurements for a range to be
shown. Missing clocks clear the previous range, while CPU utilization remains
independent. Frameworks, tables, and channel identities are cached and released
on exit. The built-in probe prints tables, residency states, per-cluster MHz,
and the resulting range, with a broader CPU Stats dump if discovery fails.
Compile-time weighting/range/inlay tests pass; a native M1 test checks the
integrated CPU collector for advancing clocks. Device validation is pending.

### GPU telemetry

The GPU pane uses the NVIDIA pane's preferred height, utilization history,
temperature/graphics-clock row, and memory bar styling. `GPU alloc` is the
driver's allocated system memory; `Alloc` is its fraction of physical `System
RAM`. It is not a claim about dedicated VRAM or GPU-only memory-controller use.

Graphics frequency is the residency-weighted average while active. The DVFS
steps come from this Mac's `voltage-states9` (or `voltage-states9-sram`) property,
mapped to IOReport's `GPU Stats` / `GPU Performance States` / `GPUPH` channel.
A measured idle interval reads 0 MHz. The M1 Pro reports P1 through P15 but
has only six frequency steps: trailing zero-residency slots are accepted.
Missing mapped states or activity beyond the table reads `Gfx --`; the maximum
rated clock is never used as a substitute.

GPU watts prefer `GPU Energy`, converting its own unit (including nJ), with
GPU core/SRAM rails and base-M1 PMP GPU counters as alternatives. CPU, ANE,
DRAM, and board power are excluded. Temperature selects only GPU HID sensors,
with read-only M1 `Tg*` SMC die-sensor fallbacks. Existing temperature units and
colors apply. Optional telemetry failures preserve the working utilization graph.

If watts or frequency remain unavailable, run the built-in ten-second probe:

```sh
./tiz --sensor-diagnostics > tiz-sensors.txt
```

Send `tiz-sensors.txt` back. It reports source/subscription errors, CPU/GPU
channel names, units, raw counters, driver/report IDs, per-source energy deltas,
CPU/GPU frequency tables, residency states, cluster clocks, and sampled readings.
It runs without terminal UI,
configuration files, root access, or subprocesses. `--power-diagnostics` is an
alias. Arithmetic regressions for units, M1 rail selection, stale counters,
and CPU/GPU frequency weighting are evaluated during compilation; live API and
rendering tests run in the supplied native macOS test executable.

### Native pressure

The pane uses the Linux port's shared CPU, Mem, and I/O card renderer. At its
natural height, each current bar has a history immediately below it and a blank
separator; both tracks have the same horizontal position and 22-cell width.
The native title says `activity`, and each card identifies its measurement:

- **CPU activity:** active CPU ticks divided by total ticks from Mach host
  statistics, displayed as utilization. This estimates CPU activity, not CPU
  queueing or stalled task time. The public `NSProcessInfo.thermalState` appears
  beside the history when available.
- **Memory state:** `kern.memorystatus_vm_pressure_level` gives Normal,
  Warning, or Critical. The bar/history positions are 0/½/1, not percentages.
  The numeric slot uses Normal/Warn/Crit; the full state appears beside history.
- **I/O activity:** measured read+write bytes per second on the root volume's
  backing storage. It uses the existing disk collector and reports disk versus
  volume scope. The current value is a byte rate (K/M/G use powers of 1024).
  Bar/history height is relative to an adaptive scale, displayed beside history;
  it is not disk busy percentage, storage saturation, or task stall time.

CPU/I/O are explicitly labeled activity estimates, as requested during device
testing. No Linux PSI or rolling PSI averages are fabricated. Sources remain
independent of CPU/Disk pane visibility, so collapsing those panes does not stop
these histories. Services/selectors are cached; no commands or root are needed.
Each source fails independently. CPU/I/O require a delta baseline, so their
first sample can be unavailable. Reopening Pressure resets those baselines and
histories. Readable zero remains idle; missing readings remain unavailable.

Pressure is enabled by default and honors existing config overrides. The shared
Linux compact/legacy fallbacks apply. `--sensor-diagnostics` includes raw
memory/thermal states, CPU activity, I/O rate/scale, and initialization errors.
Compile-time checks compare Linux/macOS bar/history columns, verify every row's
width, and test counter wrap, idle rates, and missing data. Native tests read
CPU and root I/O independently without generating artificial pressure; the new
activity estimates still need the M1 Pro run.

### Disk activity scope

`Disk I/O` is the sum of read/write throughput for the volume's real backing
storage drivers. APFS volumes on the same disk can therefore show the same
physical activity; these rows must not be summed. Read and write dominance use
the same arrows as other Tiz disk graphs. If only volume counters are exposed,
the graph is labeled `Vol I/O` instead. Missing counters retain
`I/O unavailable`; a readable zero remains a valid idle baseline.

Rates use actual elapsed time. The adaptive history scale has a 1 MiB/s floor
and samples are normalized when captured, preserving old graph shapes. Legacy
framed rows use `B/s` rather than `IO%`. The first reading establishes a baseline;
rates appear after the next refresh. Counter resets and source changes establish
a new baseline without producing spikes.

Mount identity is resolved through Disk Arbitration, exact BSD matching, and
the sealed-volume `VolGroupMntFromName` property. No physical identifier is
guessed by stripping digits from APFS device names. Physical driver identities
are deduplicated when traversal reaches them through multiple parent paths.
Mappings, framework handles, and property keys are cached and released on
unmount or exit. Remote and unsupported filesystems retain capacity data even
when no activity counters are available.

## Build

Zig 0.17.0 is required. Compile and package from this project directory:

```sh
zig build check -Dtarget=aarch64-macos.13.0
bash scripts/package-macos.sh
```

The package script cross-compiles only macOS, retains runtime safety checks,
and does not replace `zig-out/bin/tiz`. Zig supplies Darwin libc headers/stubs;
no external Apple SDK or third-party build dependencies are used. A native Mac
can instead run `zig build test` and `zig build -Doptimize=ReleaseSafe`.
`zig build test-bin` installs the test executable for remote testing.

## Device checks

Run the supplied tests, then compare core count, CPU load, RAM, process RSS,
disk capacity, network, battery, and uptime with the Mac's system tools. Test
process navigation/selection, sorting, pane toggles, repeated resizing, and clean
terminal restoration after quitting. Check battery state both on AC and while
discharging. Check native graphs and `graph_renderer = braille`.

## API references

- [Apple Mach host statistics](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/host_info.h)
- [Apple libproc API](https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/libproc.h)
- [Apple CPU-time implementation](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/bsd_kern.c)
- [Apple power-source API](https://github.com/apple-oss-distributions/IOKitUser/blob/main/ps.subproj/IOPowerSources.h)
- [Apple power-source keys](https://github.com/apple-oss-distributions/IOKitUser/blob/main/ps.subproj/IOPSKeys.h)
- [M1 Max IORegistry GPU counter capture](https://gist.github.com/philipturner/48c72e3fcce0ce9489071eb083a5086e)
- [Apple block-storage counter definitions](https://github.com/apple-oss-distributions/IOStorageFamily/blob/main/IOBlockStorageDriver.h)
- [Apple APFS storage hierarchy](https://github.com/apple-oss-distributions/bless/blob/main/libbless/APFS/BLAPFSUtilities.c)
- [Apple Disk Arbitration API](https://github.com/apple-oss-distributions/DiskArbitration/blob/main/DiskArbitration/DADisk.h)
- [IOReport CPU/GPU channel and DVFS observations](https://github.com/kennss/SiliconScope/blob/main/docs/ioreport-channels.md)
- [Base-M1 PMP energy counters](https://github.com/kennss/SiliconScope/blob/main/Sources/SiliconScopeCore/PowerSampler.swift)
- [Apple Silicon CPU/GPU SMC sensor keys](https://github.com/dkorunic/iSMC/blob/master/smc/sensors.go)
- [macOS 27 CLPC energy discovery](https://github.com/vladkens/macmon/blob/main/docs/clpc-discovery.md)
- [Verified CLPC driver report IDs](https://github.com/vladkens/macmon/blob/main/src/clpc.rs)
- [Apple memory-pressure sysctl implementation](https://github.com/apple-oss-distributions/xnu/blob/xnu-11215.81.4/bsd/kern/kern_memorystatus_notify.c)
- [Apple system thermal-state API](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.property)
