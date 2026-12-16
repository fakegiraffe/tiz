# Design decisions

This is a lightweight decision log. It records choices that are easy to undo
accidentally when implementing the next pane or matching a new screenshot.

## D001 — Use direct Linux interfaces

**Decision:** Read `/proc`, `/sys`, libc, and optional device libraries directly.
Do not invoke utilities such as `ps`, `free`, `df`, `sensors`, or `nvidia-smi`.

**Why:** Subprocess startup and parsing would cost more CPU, add locale and
format dependencies, and make the refresh path less predictable.

**Consequence:** Tiz owns Linux-specific parsing and must test it carefully.

## D002 — Keep a single poll-driven thread

**Decision:** One thread samples, lays out, renders, and handles input. `poll(2)`
sleeps until stdin or the next refresh deadline.

**Why:** This keeps state ownership simple and eliminates locks and wakeup
coordination while still responding to input immediately.

**Consequence:** A slow collector delays a frame; collector work must remain
bounded and visibility-aware.

## D003 — Separate collectors from renderers

**Decision:** Metric modules return data; `render.zig` draws it. No renderer
opens procfs/sysfs and no collector prints ANSI.

**Why:** The user explicitly wants future horizontal/vertical and alternate
graph styles. One sample model must support multiple views.

**Consequence:** Layout-specific derived values belong near rendering/main, not
inside the kernel parser.

## D004 — Prefer minimal concrete code over a widget framework

**Decision:** Keep pane logic explicit rather than building a generic UI object
system before it is needed.

**Why:** The stated priority is minimal code, speed, and ease of understanding.

**Consequence:** Some integration remains centralized in `main.zig`. Common
primitives should be extracted only when real duplication justifies them.

## D005 — Retain the existing `key = value` syntax

**Decision:** Continue the earlier tiz configuration family rather than invent
a new syntax. Accept useful aliases and temporarily tolerate deferred keys.

**Why:** Existing configuration knowledge and files remain useful, and the
syntax is enough for the current flat option set.

**Consequence:** If nested per-device configuration eventually becomes
necessary, migration must be explicit rather than silently changing grammar.

## D006 — Keep themes separate but locally overridable

**Decision:** Load a theme file first, then allow color entries in `tiz.conf` to
override it. Ship the base palette as `themes/default.theme`.

**Why:** Themes are reusable palettes; operational settings should not need to
duplicate dozens of colors. Small personal overrides remain convenient.

**Consequence:** Relative theme paths are based on the config directory and
theme files reject unknown keys.

## D007 — Treat btop as a design reference, not a code/UI clone

**Decision:** Follow btop where its behavior is proven—lazy process sorting,
Braille density, pane affordances, GPU content—but preserve tiz-specific choices.

**Why:** The requested monitor should feel familiar without inheriting every
btop layout or implementation constraint.

**Examples:** Collapsed tiz panes retain a header; the process pane is primary;
compressed RAM is presented distinctly; missing GPU is omitted.

## D008 — Collapse ordinary panes; omit unavailable hardware panes

**Decision:** A user-collapsed pane normally remains as a small bordered header.
An unavailable GPU disappears entirely.

**Why:** A collapsed installed module should be discoverable and reversible.
Showing a collapsed-looking GPU that cannot function wastes space and implies a
false toggle state.

## D009 — Number panes dynamically

**Decision:** CPU is always `1`, GPU is `2` only if available, and later pane
numbers close the gap.

**Why:** There should be no dead key for hardware the machine does not have.

**Consequence:** Title labels and input dispatch must come from one mapping.

## D010 — Make processes the default layout primary

**Decision:** `layout_primary = process` is the default, with CPU, memory, disk,
pressure, network, and balanced alternatives.

**Why:** CPU originally consumed most of a tall terminal, while the process
table—the densest and most interactive pane—was cramped. The btop-inspired
proportions are more useful.

## D011 — Let storage panes have unequal natural heights

**Decision:** RAM, disk, and pressure do not split height equally. Horizontal
RAM shrinks to fit its content, disk follows visible filesystem count, pressure
uses one row per resource, and network consumes remaining space from the bottom
upward.

**Why:** Stretching a few horizontal meters wastes rows. Exact equality matters
less than readable content and a useful network graph.

**Consequence:** A deliberate dead zone can appear under compact horizontal RAM.

## D012 — Pin network to the lower-left edge

**Decision:** Network occupies the bottom of the storage column and may grow
upward to meet memory/disk/pressure.

**Why:** This matches the intended visual hierarchy and makes traffic graphs
more useful when surplus height exists.

## D013 — Right-align and vertically center the CPU core inlay

**Decision:** The inlay stays against the right edge, targets 40% of CPU width
by default, may be configured from 33% up to a hard one-half ceiling, and
defaults to middle vertical alignment. The aggregate graph therefore retains
at least half of the pane.

**Why:** It separates aggregate history from per-core detail while maintaining
balanced whitespace. Forty percent gives multi-column core layouts meaningfully
longer histories without letting them dominate the aggregate view. The width
remains responsive rather than fixed.

## D014 — Keep adjacent Braille time columns independent

**Superseded for mini graphs by D034. Tall graphs still follow this rule.**

**Decision:** Both tall and single-row Braille graphs pack two chronological
samples into the left/right dot columns of a cell. Mini graphs quantize each
sample to a four-dot height but do not mirror it into the neighboring column.

**Why:** One full symmetric cell per mini sample made every update visibly two
dot columns wide. Earlier pairing failures came from incorrect phase and color
ownership, not from two-sample packing itself.

**Consequence:** The newest mini sample is right-aligned. On the next refresh it
moves to the left half, then to the right half of the preceding cell. The phase
buffer implementation formerly used for this was superseded by D031.

## D015 — Always provide an idle mini-graph baseline by default

**Superseded by D031, restored by D032, and replaced by D034's opaque glyph.**

**Decision:** A fully idle cell draws a dim `⣀` line, with an opt-out for the
core inlay. In a mixed active/idle pair, the idle half is blank so the active
sample remains one dot column wide.

**Why:** Blank holes looked like rendering loss and made histories visually
unstable. A dull baseline distinguishes idle from broken.

## D016 — Make mini-graph brightness deterministic and monotonic

**Shape rules superseded by D034; the monotonic color behavior remains.**

**Decision:** Glyph height and brightness are calculated separately. CPU usage
is quantized compatibly with its displayed percentage. Height-one mini graphs
use btop's 5%, 30%, 55%, and 80% level boundaries. Because ANSI provides one
foreground color per Braille character, a paired mini cell uses the stronger
activity/heat of its two independent samples for its color.

**Why:** Users observed 5% dimmer than 4%, identical 3% rows with different
blues, and reversed brightness. A maximum-based pair color remains monotonic
and avoids allowing an idle half to dim an active half.

**Consequence:** Identical sample pairs render equal shades, adding activity to
either half must not make a cell dimmer, and sub-5% noise remains an intact idle
baseline. Process activity from 0.1% through 4.9% is floored to the first visible
level, matching btop, without changing the numeric readout.

## D017 — Use hot pink as the hot endpoint

**Decision:** CPU, temperature, GPU, high disk-use, cursor, and configured hot
ramps end at the theme's hot pink (`#FF0080` by default).

**Why:** This is an explicit visual preference and provides a strong critical
signal distinct from blue, green, and orange.

## D018 — Offer usage and temperature core heat modes

**Decision:** Core graph color may follow either core usage or CPU temperature.
Percentage text separately begins a hot ramp at 75% when enabled.

**Why:** Total computational pressure and thermal pressure answer different
questions; both requested scenarios are valid.

**Consequence:** Temperature mode currently applies the available package CPU
temperature to the core histories, because per-core temperature is not always
available.

## D019 — Keep CPU meter style configurable

**Decision:** The aggregate inlay meter defaults to the thin line style shown in
the reference, with blocks as an option.

**Why:** The line better fits the desired compact design, while blocks remain a
useful accessibility/aesthetic alternative.

## D020 — Default temperature to Fahrenheit and frequency to GHz

**Decision:** Ship Fahrenheit with a 90°F cold / 150°F critical heat ramp and
GHz frequency display. Support Celsius, Kelvin, and MHz.

**Why:** These are the requested defaults for the target setup while preserving
portable user choice.

## D021 — Treat compressed RAM as part of used RAM but identify it

**Decision:** Combine available zram and zswap compressed bytes, bound them by
used RAM, and draw a separate dimmer segment by default. Control it with
`memory_show_compressed`; when enabled, show `Used (comp)` and dim the `(comp)`
suffix.

**Why:** Compression is neither free RAM nor an independent capacity pool. The
distinct segment conveys its contribution without overpowering primary memory
text.

## D022 — Use histories, not static bars, for page activity

**Decision:** Page-in/page-out use Braille mini histories rather than aggregate
fill bars.

**Why:** They are rates over time, so direction and bursts matter more than a
single fraction of an arbitrary maximum.

**Consequence:** Rate text is fixed width and normalization is captured per
sample to prevent graph geometry from changing under old data.

## D023 — Match configured disk mounts exactly and omit unmounted paths

**Decision:** Users list paths, not auto-discovered devices. Only exact active
mounts display; trailing slashes normalize.

**Why:** The user controls noise and ordering. A configured backup/clone target
should appear when mounted and vanish when not, without editing config.

## D024 — Use btop-style lazy CPU sorting by default

**Decision:** Preserve stable process ordering from lifetime/prior rank while
promoting processes that become clearly hot. Also offer direct CPU sorting.

**Why:** Pure instantaneous CPU sorting jumps excessively; the earlier tiz lazy
behavior was not satisfactory. Stability must not prevent a genuinely active
process from rising.

## D025 — Separate process cursor from committed selection

**Decision:** Up/Down highlights an exact PID; Enter commits it to the detail
pane and removes the highlight.

**Why:** Watching the detail pane alone gives no navigation feedback, and names
are ambiguous when several processes share one executable name.

## D026 — Keep a larger independent selected-process history

**Decision:** The selected PID has a 512-sample graph separate from its 16-cell
table history.

**Why:** The bordered detail area should show meaningful activity across its
larger width without coupling it to row rendering.

## D027 — Normalize unbounded rate histories at capture time

**Decision:** Page and network histories store a normalized value using the
scale active for that sample.

**Why:** Keeping raw values and applying today's scale to yesterday's points
made spikes shrink, grow, and change glyph shape as they moved left.

**Tradeoff:** A historical point's exact byte rate cannot be recovered from the
normalized ring alone, and the current scale label is not one physical scale
for every historical point.

## D028 — Prefer graceful compact modes over pane overlap

**Decision:** Panes switch through full, compact, tiny, or summary forms based
on geometry. The core inlay shows a tiny-terminal message when necessary.

**Why:** Removing labels or stacking related meters is preferable to writing
across borders or rendering half-glyph artifacts.

## D029 — Keep the theme fully user-configurable

**Decision:** Every semantic color currently used by CPU, GPU, memory, disk,
pressure, network, and process views has a configuration key.

**Why:** Palette is user preference and terminal-dependent. Rendering logic
should reference semantic theme fields instead of embedding RGB literals.

## D030 — Retain frame and pane buffers across refreshes

**Decision:** Use allocating writers whose capacity is reused, plus buffered
stdout.

**Why:** A full-frame renderer is simple, but it should not create equivalent
heap pressure on every tick.

## D031 — Minify the working full-height graph

**Superseded by D033.**

**Decision:** CPU-core, process-row, page-activity, and disk-I/O graphs use the
same chronological ring view and Braille mask builder as aggregate CPU, GPU,
selected-process, and network graphs. Their only geometric difference is
`height = 1`.

**Why:** A separate phase cache, quantizer, activity floor, and idle overlay
repeatedly made one-row histories update differently from the known-good main
graphs. Sharing the renderer makes sample ownership and motion identical by
construction.

**Consequence:** Mini-graph banks and sampling generations are gone. The normal
full-height rounding determines the four possible dot levels at height one;
presentation additions that do not change time geometry remain permitted.

## D032 — Layer the baseline and process brightness over shared geometry

**Superseded by D033.**

**Decision:** One-row graphs paint a dull-gray `⣀` baseline before overlaying
nonzero masks from the shared graph renderer. Process histories additionally
raise activity from 0.1% through the first natural dot threshold to one visible
dot and choose each cell's color from its own historical activity.

**Why:** The baseline makes idle history legible, and a dim-to-bright ramp makes
small process activity distinguishable without returning to the broken phase
cache. Both are presentation layers; neither changes ring order, sample pairing,
or left/right mask ownership.

**Consequence:** Fully idle mini graphs remain continuous and dull gray. Tiny
real process activity begins close to that gray, brightens through 10%, and
then follows the normal usage heat ramp.

## D033 — Port btop's height-one state and keep fading presentational

**Superseded by D034.**

**Decision:** CPU-core, process-row, page-activity, and disk-I/O graphs use a
dedicated `mini_graph.Graph` modeled on btop's height-one `Draw::Graph`. It
retains two representations, advances one per collector generation, uses
btop's `+0.3` height-one quantization and 5x5 symbols, and renders the inactive
baseline through a fixed gray colored underline. Raw historical activity
controls a separate foreground idle-to-active color interpolation.

**Why:** Reconstructing pairs statelessly from ring parity repeatedly changed
the phase of the visible history. A seek-back underlay assumed terminal glyphs
were transparent and exposed holes. Composing the baseline into the active
foreground removed holes but forced both horizontal dots to share one color,
creating a two-dot gray/bright pulse. The underline plane gives the baseline an
independent color channel.

**Consequence:** Redraws cannot advance graph time, the baseline remains gray,
and active foreground dots move one half-column at a time. Process samples from
0.1%-4.9% use btop's first visible shape while fading from gray toward their
usage color. A terminal without dotted-underline support may show a straight
baseline; colored-underline support is required to keep its color independent.
Tall graphs remain independent and stateless.

## D034 — Give each mini sample a complete terminal cell

**Superseded by D035.**

**Decision:** CPU-core, process-row, page-activity, and disk-I/O mini graphs use
one complete symmetric Braille cell per chronological sample. The only shapes
are `⣀`, `⣤`, `⣶`, and `⣿`; zero activity is a dull-gray `⣀`, and positive
activity owns the glyph's single foreground color. Mini rendering is stateless
and right-aligned.

**Why:** A terminal replaces and colors a whole character cell. Half-cell time
packing therefore cannot simultaneously provide independent left/right color,
an opaque fixed-color baseline, and portable rendering. Phase buffers and
colored underlines moved the conflict between layers but did not eliminate the
visible holes and wobble.

**Consequence:** Mini histories advance one terminal cell per collector sample
and have half the horizontal sample density of tall Braille graphs. Graph banks,
per-PID render state, phase switching, collector-generation plumbing, btop
height-one quantization, and styled-underline baselines are removed. Tiny
activity remains distinguishable through the existing monotonic color fade.

## D035 — Prefer native Kitty graphics and simplify the Braille fallback

**Decision:** One-row histories retain two chronological samples per terminal
cell. Direct Kitty and Ghostty sessions use native-resolution Kitty graphics by
default when the PTY reports exact integral cell-pixel dimensions. Zellij and
unsupported or ambiguous terminals use Braille: the older sample owns the left
dot column, the newer owns the right, and the completed glyph receives one
direct foreground color with no idle-to-active fade.

**Why:** Pixel graphics removes the terminal glyph's indivisible color and
replacement constraint, so the two samples can have independent hard-edged
geometry and color. The fallback cannot do that, but removing the fade makes
its whole-cell color ownership explicit and permits the requested single-dot-
column sampling density without overlay, underline, phase, or retained-render
state.

**Consequence:** The Kitty encoder is a separate module with reusable buffers,
fast zlib compression, bounded protocol chunks, and synchronized frame output.
It refuses guessed or non-integral pixel geometry rather than allowing blur
from resampling. Braille retains a continuous idle baseline and twice the
horizontal history density of D034, but both half-columns necessarily share a
glyph color. Tall aggregate graphs remained unchanged until D040 generalized
the native backend.

## D036 — Hide the complementary disk Free bar by default

**Presentation superseded as the default by D048; the Free-row and height
policy remains active.**

**Decision:** Disk entries show mount header, I/O history, and Used capacity by
default. `disk_show_free = true` restores the complementary Free-capacity bar.

**Why:** Used and Free express the same capacity split, so showing both consumes
one row per mounted filesystem without adding independent information.

**Consequence:** The default disk pane uses three content rows per mount instead
of four and returns the saved rows to the responsive layout. Collection still
retains both values; this option changes only presentation and preferred height.

## D037 — Derive current pressure from PSI stall-counter deltas

**Decision:** The Pressure pane reads the kernel `some` record for CPU, memory,
and I/O. Its current value and history use the cumulative stall-time delta over
Tiz's actual sampling interval. The first sample uses `avg10` until a baseline
exists. Current meters stay on a fixed 0–100% scale and use the same gradient
square cells as Memory and Disk.

**Why:** Kernel rolling averages are useful trends but can smooth short stalls.
The cumulative counter exists specifically to expose spikes and custom time
windows. A fixed scale preserves the meaning of percentage fill; dynamic
auto-scaling could make a harmless peak look like 100%. The exact percentage
and mini history retain visibility when pressure is smaller than one bar cell.

**Consequence:** Each refresh performs three small bounded `/proc/pressure`
reads only while the pane is visible. The original three 256-sample rings were
expanded by D040 to cover the renderer's maximum supported width. Unsupported
kernels render an unavailable state, and the module remains independently
collapsible between Disk and Network.

## D038 — Give pressure resources the Disk pane's visual grammar

**Superseded as the full-height default by D048. Retained as the configuration
rollback and as the basis of compact fallbacks.**

**Decision:** At its natural height, each CPU, Memory, and I/O pressure section
has a header with `avg10`, a framed history row, and a separate `Now:` bar row.
Seven- and five-row compact modes retain the combined single-row presentation.

**Why:** Treating each resource like a Disk filesystem entry creates a clearer
hierarchy and makes the two lower-left panes visually consistent. The smoothed
kernel average belongs in the section header, while the interval delta remains
the explicitly labeled live measurement.

**Consequence:** Pressure's preferred height grows from seven to eleven rows,
but its five-row minimum is unchanged. Responsive layout therefore preserves
all three measurements on short terminals instead of forcing neighboring panes
to collapse solely for the expanded presentation.

## D039 — Round native mini-sample caps without antialiasing

**Decision:** Active Kitty/Ghostty mini-graph samples use a symmetric one-pixel
inset at both top corners by default. `mini_graph_cap = block` restores the
previous rectangular rasterization. Idle baselines and the Braille fallback are
unchanged.

**Why:** A tiny native sample is too narrow for a large curve, but clipping its
two top corners reads as rounded while preserving exact height, width, and
chronological ownership. Avoiding antialiasing keeps the graph as sharp as
terminal text.

**Consequence:** The option originally affected every native one-row mini graph
uniformly and adds no antialiasing or fractional pixels. D040 applies the same
cap rule to tall native histories. Very narrow samples that cannot spare both
corner pixels remain rectangular.

## D040 — Use native graphics for every history plot, with text fallback

**Decision:** When Kitty graphics support and exact PTY cell geometry are
available, aggregate CPU, GPU, selected-process, and mirrored network histories
join the existing one-row histories on the native backend. Labels, borders,
tables, and current-value bars remain terminal text. `graph_renderer` is the
preferred configuration name; `mini_graph_renderer` remains an alias.

**Why:** The native mini graphs proved that exact integer-aligned pixels remove
the glyph color and replacement constraints behind the hole-punching and
wobble regressions. A multi-row history can use one canvas for the full graph,
preserving the same chronological two-samples-per-cell model without emitting
one image per terminal row.

**Consequence:** Kitty/Ghostty receive compressed RGBA history canvases and
Braille remains a complete fallback. Direct Kitty/Ghostty is detected by the
environment; other terminals and multiplexers must answer a one-time protocol
query, allowing supporting Zellij versions without trusting inherited outer
terminal variables. Fixed page, disk, pressure, network, and selected-process
rings are 1024 samples so a 512-column graph cannot permanently stop short.
This adds less than 100 KiB of collector history while visible raster scratch
memory remains proportional to the largest current graph canvas.

## D041 — Keep native rendering bulk-oriented and allocation-stable

**Decision:** Store raster pixels as packed RGBA values, fill horizontal spans
instead of assigning four channels per pixel, calculate tall-graph gradient
colors once per canvas row, and compress each finished canvas with one
`compress2` call from the system zlib. Pixel and compressed buffers retain
their capacity between graphs and frames.

**Why:** A representative ReleaseFast workload showed that rasterization was
duplicating gradient calculations across samples and that the standard-library
streaming compressor dominated total frame construction. The bulk operations
express the work more directly and let optimized system routines handle the
large loops without changing graph geometry or protocol semantics.

**Consequence:** On the development machine, the representative frame fell
from roughly 12.35 ms and 147 KiB to roughly 7.2 ms and 114 KiB. Rasterization
alone fell from roughly 0.89 ms to 0.48 ms. Exact results remain machine- and
layout-dependent. Tiz now has a build-time and runtime dependency on system
zlib in addition to libc; no C header import is required by the Zig source.

## D042 — Put automatic host status in the CPU border

**Decision:** Put a ten-segment battery meter with its exact percentage at the
center of the CPU top border and uptime against its right edge. Discover one
reasonable system battery at startup, reject `scope=Device` power supplies, and
omit the field entirely when none is found. Permit the segments to be disabled
without removing the percentage. On narrow borders, preserve uptime and drop
colliding optional left-side utilization or battery text.

**Why:** Uptime belongs to the host as a whole, and a compact border label costs
no graph area. Linux also exposes peripheral batteries through the same sysfs
class as laptop batteries, so selecting by `type=Battery` alone produces
misleading results on desktops with wireless controllers or headsets.

**Consequence:** Battery discovery is bounded startup work and only a discovered
battery is sampled thereafter. `/proc/uptime` is read once per refresh and the
result is shared with process lifetime calculations. The meter defaults to
discrete blue, yellow, orange, red, and hot-pink depletion bands; its colors and
active band count can be overridden in the theme or main configuration. Systems
without batteries keep the existing uncluttered center border. Power state uses
a Nerd Font icon paired with a short text label, retaining meaning even when the
glyph is absent.
Its colors are independent of the meter ramp: AC and ordinary discharge are
neutral, charging is green, critical discharge and unknown are orange, and the
fixed 5% danger state is red. The critical threshold defaults to 15% and is
configurable. Discharging time prefers the kernel's direct seconds value and
falls back to matching energy/power or charge/current units. The compact
estimate is optional and is the first battery field dropped on a narrow border.

## D043 — Use configurable discrete thermal and battery color bands

**Superseded as the default by D045. Retained as a configuration rollback.**

**Decision:** Temperature and battery meters select from five explicit colors:
blue, yellow, orange, red, and hot pink. Temperature advances in that order as
heat rises; battery charge advances in that order as charge falls. Separate
configuration keys select two through five active bands, always retaining the
cool/full and critical/empty endpoints.

**Why:** Interpolating directly between distant RGB colors can pass through
muddy brown or gray values that do not read clearly as either cool or hot.
Explicit bands preserve the intended visual meaning and let themes choose every
displayed color.

**Consequence:** Aggregate CPU temperature, temperature-colored core histories,
and the battery meter change color at stable band boundaries. The default
five-band sequence is fully configurable without affecting charge-state warning
colors, temperature thresholds, or meter geometry.

## D044 — Report actionable configuration parse errors before startup

**Decision:** Configuration and theme parsing retain the source line, key, and
value associated with an error. Before exiting, startup writes a concise
diagnostic containing the source path and line number. Once that diagnostic is
written, the generic Zig error-name footer is suppressed.

**Why:** An error name such as `UnknownConfigKey` identifies the parser category
but not the setting the user must fix. Configuration is loaded before terminal
session setup, so ordinary stderr diagnostics are safe and do not disrupt the
interactive screen.

**Consequence:** Unknown keys, unknown theme color keys, malformed lines,
invalid values, duplicate theme declarations, and inverted temperature ranges
now identify their actionable context. Other startup failures retain normal Zig
error propagation.

## D045 — Keep temperature and battery gradients positional

**Decision:** CPU temperature and battery meters continuously interpolate the same configurable
blue-green-hot-pink ramp as CPU graphs. Each filled cell keeps the color assigned
to its position rather than taking one uniform current-value color. Temperature
runs cool-to-hot from left to right. Battery reverses the positional mapping so
its last remaining segment is pink and its high-charge end is blue.

**Why:** Reusing the CPU ramp makes the meters visually consistent with the
surrounding graph. Fixed cell colors also let a partially filled meter reveal a
stable portion of the complete gradient instead of recoloring every active cell
on each threshold crossing.

**Consequence:** Every available meter cell gets its own ramp sample, avoiding
wide repeated-color bands. The two-to-five color counts now apply only when
`temperature_bar_gradient=false` or `battery_bar_gradient=false`; those switches
restore the prior uniform band behavior without reverting source or theme files.

## D046 — Derive disk direction from the existing diskstats sample

**Decision:** The disk I/O row shows a color-configurable Nerd Font up arrow
when sector deltas are read-dominant and a down arrow when they are
write-dominant. Equal, idle, initial, and counter-reset intervals show a blank
indicator.

**Why:** Direction is useful at a glance, while full read/write rates would add
layout and scaling complexity. `/proc/diskstats` already supplies both counters
in the line read for device busy time.

**Consequence:** The feature adds no file reads, polling, allocation, thread, or
history overhead; it parses two formerly skipped fields and compares their
deltas. `color_disk_read` and `color_disk_write` control visibility and theme
fit. `disk_io_direction=false` restores the previous unmarked `IO%` row.

## D047 — Inset lower-pane gauges responsively

**Decision:** Disk and Pressure histories, plus the legacy full-layout Pressure
`Now:` bars, reserve up to two trailing cells inside their pane rows. The inset
falls to one and then zero before a gauge would shrink below four cells.

**Why:** Full-width frames visually crowded the right pane border, especially
when several Disk and Pressure sections were stacked. A small blank interval
separates the components without changing pane allocation or sampling.

**Consequence:** Normal-width gauges are two cells shorter, while compact
layouts retain their previous minimum data width. Set `lower_gauge_max_inset`
to zero for the source-level rollback; all inset policy is centralized there.
D057 later supersedes this policy for default Disk cards while retaining it for
Pressure and the legacy Disk view.

## D048 — Use quiet cards for full Disk and Pressure layouts

**Decision:** At their existing preferred heights, Disk mounts and Pressure
resources use two information rows followed by a blank separator. Disk combines
mount, percentage, a short capacity bar, and used/total values before an
indented I/O history. Pressure combines current value, a short fixed-scale
meter, and `avg10` before an indented history. Repeated labels, internal rules,
and history brackets are omitted.

**Why:** The prior layouts exposed the right data but gave labels, frames,
background bars, separators, and values nearly equal visual weight. Replacing
one data row with whitespace improves grouping and lets the current values be
scanned without increasing pane size or removing collector data.

**Consequence:** Preferred heights, compact fallbacks, histories, sampling, and
collector work are unchanged. Positive Pressure values retain one visible cell
in the short meter while their exact percentage remains authoritative. D057
later aligns the default Disk history with its capacity bar.
`disk_pressure_cards=false` routes both panes through the complete prior
renderers for immediate rollback.

## D049 — Query exact cell pitch when PTY pixel totals are unusable

**Decision:** Prefer exact integral cell dimensions derived from
`TIOCGWINSZ`, but request the terminal's `CSI 16 t` cell-size report when the
PTY omits pixel totals or reports totals that do not divide evenly by the text
grid. Recognize direct Ghostty sessions from `TERM_PROGRAM=ghostty` as well as
its resource-directory marker and terminal name.

**Why:** A terminal surface can include padding outside its cell grid, so the
reported window pixel totals need not divide cleanly even though the terminal
supports exact native Kitty graphics. Ghostty also exports `TERM_PROGRAM` in
environments where its other identifying variables are not dependable.

**Consequence:** Direct Ghostty retains the native backend without weakening
the no-scaling rule. The cell query runs only at startup and after a resize,
and only when PTY geometry is unusable. A missing or malformed reply still
selects the Braille fallback rather than inferring dimensions.

## D050 — Derive Intel Xe usage from GT idle residency

**Decision:** Keep NVML as the first GPU backend, then discover Intel DRM cards
bound to the Linux `xe` driver. Derive Intel utilization from the complement of
each GT's `idle_residency_ms` delta and display the busiest GT; read the actual
graphics clock from `freq0/act_freq`.

**Why:** Lunar Lake's Arc 130V/140V uses the Xe driver rather than NVML. The
idle-residency interface provides useful device activity through a small,
unprivileged sysfs read, without launching `intel_gpu_top`, requiring perf
permissions, or scanning every process fdinfo entry.

**Consequence:** Supported Intel Xe laptops gain a GPU pane with utilization
history and actual graphics frequency. Fields not exposed for an integrated
GPU remain unavailable rather than being inferred. Existing NVML selection,
rendering, pane heights, and layout allocation are unchanged; the existing
responsive allocator simply includes the newly detected pane on the laptop.

## D051 — Compact CPU height only under a constrained post-GPU budget

**Decision:** When fewer than 64 terminal rows remain after GPU reservation,
lower-primary layouts prefer a CPU height sized for two columns of logical
cores, with a ten-row floor and the existing 22-row ceiling. Keep the 22-row
preference at larger heights and when `cpu_compact = false`.

**Why:** A newly visible laptop GPU pane made the fixed 22-row CPU allocation
consume rows needed for useful RAM detail, while much of the aggregate CPU
history was expendable. The core renderer already supports multiple columns,
so reducing height produces an eight-core four-by-two inlay without removing
per-core data.

**Consequence:** Constrained eight-core laptops return twelve rows to the lower
panes. A 32-thread workstation still requests 22 CPU rows even on the compact
path, and all terminals with at least 64 post-GPU rows retain the previous
layout. The configuration switch provides an immediate, restart-only rollback.

## D052 — Make integrated Intel GPU presentation match reliable capabilities

**Decision:** Identify the active GPU backend in layout and rendering. Preserve
the nine-row NVIDIA telemetry pane, but render integrated Intel Xe in five rows
with utilization and graphics clock only. Omit VRAM, memory utilization, memory
clock, temperature, and power rows rather than showing unavailable placeholders.

**Why:** Arc 140V uses shared system memory and has no dedicated VRAM. Laptop
diagnostics found no `drm-memory-*` fdinfo counters, no unprivileged RAPL energy
counter, and no temperature source identified as GPU. Substituting package or
unlabelled platform sensors would attach false semantics to real measurements.

**Consequence:** Intel returns four rows to the overall layout. When at least 58
rows remain after that reservation, the responsive CPU preference uses two of
them, growing from ten to twelve rows while retaining the eight-core four-by-two
inlay; the other two remain available to lower panes. NVIDIA rendering and
height are byte-for-byte structurally unchanged. The pre-change source snapshot
is `.rollback/before-intel-gpu-compact-20260824.tgz`.

## D053 — Rebalance constrained surplus toward CPU and Intel GPU

**Decision:** Grow the integrated Intel pane from five to seven rows. Below the
64-row post-GPU threshold, scale the compact CPU preference with the remaining
height while retaining its core-count minimum and 22-row ceiling.

**Why:** After unsupported Intel telemetry was removed, a five-row GPU and
twelve-row CPU still looked compressed. With Pressure collapsed, the shared
lower region gave all reclaimed surplus to an oversized Network graph and a
long Process table. Those panes can lose rows without dropping RAM or Disk's
preferred content.

**Consequence:** At the laptop's 64-row terminal, the split becomes seven GPU
panel rows, sixteen CPU panel rows, and forty-one lower rows. The CPU still has
eight cores, displayed as one C0–C7 stack. Compared with the preceding layout,
GPU gains two rows, CPU gains four, and both Network and Process lose six rows.
The NVIDIA workstation remains at nine GPU and 22 CPU rows. The rollback snapshot is
`.rollback/before-laptop-cpu-gpu-rebalance-20260824.tgz`.

## D054 — Always vertically center the CPU core inlay

**Decision:** Keep the per-core mini-graph panel right-aligned and always
center it within the CPU graph's available height. Continue accepting the
legacy `inlay_vpos` values so existing configuration files do not fail.

**Why:** The eight-core laptop now has enough CPU height for one C0–C7 stack,
but a saved `inlay_vpos = top` setting pinned that shorter inlay to the upper
right and made the panel look unbalanced.

**Consequence:** Laptop and workstation inlays receive equal or near-equal
empty rows above and below regardless of old `top`, `middle`, or `bottom`
configuration values. Horizontal alignment, sizing, core flow, and aggregate
graph allocation are unchanged. The rollback snapshot is
`.rollback/before-core-inlay-always-centered-20260824.tgz`.

## D055 — Match nvtop's Intel Xe frequency source

**Decision:** Read Intel Xe graphics frequency from
`tile0/gt0/freq0/cur_freq` rather than `act_freq`.

**Why:** The Arc 140V diagnostics showed `act_freq = 0` while `cur_freq = 400`
MHz, and nvtop's Xe backend explicitly uses `cur_freq` for its displayed GPU
clock. A readable `act_freq` therefore passed discovery but supplied an
unhelpful zero value.

**Consequence:** Tiz reports the same current Xe graphics clock source as
nvtop with no additional polling, subprocesses, or panel space. NVIDIA remains
unchanged. The rollback snapshot is
`.rollback/before-intel-xe-cur-frequency-20260825.tgz`.

## D056 — Expose Intel Xe shared system-memory accounting explicitly

**Decision:** Query the Xe system-memory region with
`DRM_XE_DEVICE_QUERY_MEM_REGIONS` and render its estimated used bytes against
the driver-reported usable total under the label `Shared`. Keep the Intel pane
at seven rows and never relabel this value as VRAM.

**Why:** Windows btop exposed the laptop's shared GPU memory limit and current
usage. Linux Xe provides the closest device-level pair through its memory-region
query even though this was absent from the unprivileged per-process fdinfo
captured by the original diagnostic script.

**Consequence:** With effective `CAP_PERFMON`, the Intel pane gains a compact
shared-memory value and blue-green-pink usage meter. Without that capability,
it shows the total, `--` for usage, and `needs CAP_PERFMON` instead of a false
zero. The query uses one retained DRM descriptor and two small ioctls per
refresh, adds no subprocess or runtime libdrm dependency, and does not alter
NVML collection, NVIDIA rendering, or workstation layout. The rollback snapshot
is `.rollback/before-intel-xe-shared-memory-20260825.tgz`.

## D057 — Pair each Disk activity history with current device throughput

**Decision:** In the default Disk card, align the busy-history graph with the
Used-capacity bar and give it exactly the same width. Show the combined
read-plus-write byte rate from the latest sample interval in the same
left-aligned value column as the capacity figures above, with the direction
arrow anchored immediately after the graph.

**Why:** A full-row history visually outweighed the short capacity meter and
left no numeric context for how much I/O the specific device is handling now.
The sector counters already collected for direction provide the rate without
an additional procfs read.

**Consequence:** The default card's two tracks now form a stable aligned pair;
the bare rate combines current reads and writes using Linux diskstats' fixed
512-byte sector unit and the actual refresh interval. The legacy framed layout
remains unchanged. The pre-change snapshot is
`.rollback/before-disk-io-total-20260825.tgz`.

## D058 — Pair Pressure histories with their longer kernel averages

**Decision:** In each natural-height Pressure card, align the current-interval
history with the first-row meter and give both exactly the same width. Use the
history row's right edge for PSI `avg60` and `avg300`, labelled `1m` and `5m`;
drop `5m` first when space contracts.

**Why:** The previous full-row history visually outweighed its short meter, and
the collector already retained two useful kernel averages that were not shown.
Together, current pressure, `avg10`, `1m`, and `5m` provide progressively
smoothed context without introducing a cumulative total or an ambiguous trend
indicator.

**Consequence:** Pressure's natural cards now share Disk's paired-track grammar
while preserving Pressure-specific values. The normal track width is 22 cells,
which preserves a text separator even at the longest formatted averages.
Compact and legacy renderers remain unchanged. The pre-change snapshot is
`.rollback/before-pressure-history-averages-20260825.tgz`; the later joint
Disk/Pressure polish snapshot is
`.rollback/before-disk-pressure-polish-20260825.tgz`.

## D059 — Replace native graph frames before retiring them

**Decision:** In direct terminal sessions, alternate Kitty image placements
between two z-index banks. Send the complete replacement bank first, then
delete and free only the preceding bank before ending synchronized output.
Keep the frame-wide clear-first transaction when graphics support is reached
through a multiplexer.

**Why:** Deleting every visible image at the start of a refresh creates a real
blank graph state before the replacement payload has been received and
validated. Synchronized output reduces exposure of that state but does not make
delete-before-replace a safe direct-terminal lifecycle.

**Consequence:** A direct refresh keeps the prior native graphs present until
their replacements are complete. Image storage remains bounded because the old
bank is retired in the same frame. Mnfld's retained Tiz subset remains
compatible, since it consumes the older frame-wide delete and owns composition
onto the outer terminal. `screen-*` and `tmux-*` terminal names are treated as
multiplexed even if they inherited a direct-terminal marker. Braille rendering
is unchanged. The pre-change snapshot is
`.rollback/before-graph-frame-drop-20260917-100247.tgz`.

**Scope qualification:** This decision does not make a retained multiplexer
frame atomic. The direct-terminal ordering fix is bypassed under mnfld, where
Tiz still emits `d=A` before the replacement images. A retaining multiplexer
must preserve the prior committed image set until it has received the complete
synchronized Tiz frame. The current mnfld path can publish an intermediate
store revision when PTY draining reaches `EAGAIN`, which leaves later images in
the frame—notably the GPU history—absent until the next drain. R044 records the
unresolved integration failure and required transaction-level guard.

## D060 — Share presentation with compile-time Darwin collectors

The initial Apple Silicon port preserves sample shapes, histories, sorting,
layout, and rendering while selecting native collectors at compile time.
Darwin process accounting converts Mach absolute time using the queried
timebase, independently of Linux CPU ticks. Memory uses the native page size.
Public IOPowerSources provides internal-battery data. System framework and
zlib symbols are loaded on macOS so Linux can cross-link a self-contained
development package using Zig's Darwin headers/libSystem stubs. Unsupported
sensor/disk activity fields remain unavailable until implemented and
validated on the device; macOS memory pressure is not relabeled as Linux PSI.

See [MACOS.md](MACOS.md) for exact accounting and packaging instructions.

## D061 — Use Apple driver utilization counters for the macOS GPU history

The Apple Silicon GPU backend reads the IOAccelerator driver's
PerformanceStatistics dictionary through IOKit. Device Utilization % feeds the
shared history engine, while Alloc system memory is explicitly labeled GPU
allocations and physical RAM remains a separate System RAM value. Idle zero is
valid; missing, negative, or out-of-range utilization is unavailable. Optional
allocation data never prevents a usable utilization graph. Services and keys
are cached, properties are released each refresh, and the native GPU test
checks availability without a privileged helper. The binary must still be
validated against the M1's Golden Gate driver.

## D062 — Graph macOS disk throughput with explicit source scope

Use native byte deltas for macOS disk history instead of relabeling cumulative
read/write service times as Linux busy percentage. Resolve each mounted volume
using Disk Arbitration and its IOService parent graph; deduplicate physical
storage drivers and cache their handles. Prefer backing-device counters and
label their scope `Disk I/O`; readable volume-only counters use `Vol I/O`.
Exact byte rates remain authoritative, while histories use capture-time
normalization and an adaptive scale. Missing counters remain unavailable,
readable zero remains idle, and counter resets establish a new baseline.

## D063 — Use CPU-specific Apple thermal and power sources

CPU temperature uses CPU HID services with a read-only SMC die-sensor fallback.
The inlay displays the hottest readable CPU sensor using existing unit/color
settings. CPU power prefers PCPC/PCPR package sensors, then IOReport CPU energy;
aggregate and component counters are never double-counted and whole-board or
battery power is excluded. Energy publication cadence is observed separately
from refresh cadence, with bounded retention and rebaselining across stalled
counters. Missing private APIs remain explicitly unavailable.

## D064 — Subscribe to M1 energy sources independently and share GPU presentation

IOReport Energy Model and PMP Energy Counters are independent optional sources;
absence or stalling of one cannot prevent another from being sampled. CPU/GPU
aggregate and cluster/rail representations have independent publication meters
and are never added together. Each counter's declared energy unit is converted
explicitly, including GPU Energy's nanojoules. CPU cluster totals exclude
overlapping per-core/fabric rails. The diagnostic mode exposes source errors,
raw counters, units, and sampled deltas before terminal/config initialization.

The Apple GPU pane follows NVIDIA's preferred graph height and telemetry rows.
Frequency is active-residency-weighted against the device's DVFS table, rejecting
table/state mismatches; measured idle is zero and missing data is unavailable.
GPU temperature uses GPU-only HID/SMC sensors. Unified-memory allocation keeps
explicit labels and the power row does not invent an enforced power limit.

## D065 — Use verified CLPC CPU reports when macOS 27 freezes named energy

The M1 Pro capture on macOS 27.0 build 26A428 shows frozen CPU aggregate/rail
counters, unavailable PMP subscriptions, and a live GPU Energy counter. Add a
separate CLPC CPU aggregate subscription selected by the running driver's bundle
and registry ID. Limit opaque report mappings to known M1-family bundles and
macOS 27.0/27.0.1; unknown identities retain the existing fallbacks. Preserve
IOReport root metadata but replace the channel list before subscribing. Select
the returned report by its own metadata and unit, never by its array position.
Do not substitute system or GPU power for missing CPU watts.

GPU DVFS state arrays can include unused trailing slots. Accept those only
when their measured residency is zero; missing mapped states or activity in
unmapped slots remains unavailable. The recorded six-step/P1..P15 M1 Pro
layout is a compile-time regression fixture.

## D066 — Graph native macOS memory and thermal pressure as qualitative states

The initial two-card presentation is superseded by D067's explicitly requested
CPU/Mem/I/O layout and labeled activity estimates.

macOS pressure uses the kernel's memory-pressure state and public Foundation
thermal state, with independent bars and histories. Preserve the native
labels and discrete severity order. The plotted 0–1 coordinates are graph
positions, not Linux stalled-time percentages, memory occupancy, or invented
PSI averages; macOS has no CPU/I/O PSI rows in this presentation. Missing or
unknown readings are unavailable, while readable Normal/Nominal is valid zero.
Reset native history across a hidden interval or a missing reading. Pressure
is enabled by default on macOS while explicit configuration remains authoritative.
Share the existing Kitty/Braille engine and pressure theme. Diagnose raw states
and framework errors outside the normal terminal UI.

## D067 — Share Linux pressure cards and label native activity estimates

The user requested Linux's CPU/Mem/I/O cards, each with a current bar and a
history immediately beneath it, and selected labeled activity estimates for
macOS CPU/I/O. Use the shared renderer for identical track alignment, spacing,
theme, and compact/legacy fallbacks. CPU uses Mach active-time utilization.
Memory retains its native qualitative pressure state. Root storage throughput
feeds I/O with capture-time adaptive normalization and a visible scale/rate.
CPU/I/O are activity estimates, never PSI stalls or storage saturation; no
rolling PSI figures are invented. System thermal state remains a CPU-history
annotation. Collect independently of other pane visibility, preserve missing
versus idle, and reset native delta baselines across a hidden interval.

## D068 — Feed measured M1 cluster clocks into the existing CPU inlay range

Use CPU Stats complex performance-state residency and the running M1-family
device's efficiency/performance DVFS tables. Share table decoding/IORegistry
access with GPU frequency while preserving its sampling behavior. CPU frequency
is optional and cannot disable Mach utilization. Cache recognized cluster
identities and reject incomplete readings or table/state mismatches. Exclude
fabric/per-core channels and tolerate only zero-residency unused state slots.
The existing GHz/MHz range shows min/max active-cluster interval averages;
idle clusters do not lower an active range, and all-idle is valid 0–0. Missing
data clears the range. Do not substitute a nominal or model-rated clock.
The native probe prints tables, states, per-cluster clocks, and discovery errors.

## D069 — Make the per-core mini-graph activity threshold configurable

The per-core histories use a 5% display threshold to reduce the visual noise
from light background work. Both renderers draw samples below
`inlay_graph_min_percent` at the idle baseline. At or above the threshold,
each positive sample uses its measured height and configured heat source.
The collector records the full utilization range for every setting.

## D070 — Keep live process search separate from graph focus

Typing after `/` filters the current sorted sample without triggering another
system read. Each edit highlights the first matching row. Refreshes and sorts
preserve that cursor by PID when possible. Enter commits the highlighted PID.
Escape clears browsing and search without changing the focused graph. While
editing, printable shortcuts such as `q` and pane numbers become query text.

## Adding a decision

Add a numbered entry when a change establishes a durable rule, especially for:

- data-source semantics;
- graph history representation;
- layout ownership;
- key behavior;
- compatibility or configuration promises; and
- performance-sensitive lifecycle choices.

Routine implementation details belong in [MODULES.md](MODULES.md), while actual
failures and their guards belong in [REGRESSIONS.md](REGRESSIONS.md).
