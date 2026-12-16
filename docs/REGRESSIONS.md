# Regression history and invariants

This file is intentionally specific. Several graph bugs looked fixed under one
load pattern and returned after a helper was reused elsewhere. Preserve the
invariants and tests below, not merely the current screenshot.

## Graph invariants

Before the chronology, these are the non-negotiable rules established by the
fixes:

1. Tall Braille histories use **two independent samples per cell**.
2. Single-row histories retain **two chronological samples per cell**.
3. The newest mini sample is right-aligned and advances exactly one Braille dot
   column per collector update.
4. One-row graphs are stateless and have no phase or generation bookkeeping.
5. Every mini sample contributes at least its baseline dot; a fully idle cell
   is the dull-gray `⣀` bar.
6. The Braille fallback composes both sample columns before coloring the glyph.
7. Positive process activity uses its active color directly, without an idle
   fade or a change to the stored sample.
8. Unbounded-rate samples are normalized **when captured**, not when rendered.
9. Numeric labels have reserved/fixed widths and do not steal graph columns as
   their value changes.

Aggregate CPU, GPU, selected-process, and network graphs retain their tall
two-sample model. Core, process-row, page, and disk graphs use the separate
two-sample mini model with Kitty graphics preferred and Braille as fallback.

## R001 — Low core usage filled the whole line

**Symptom:** A core at one or two percent appeared fully lit across its row.

**Cause:** Brightness/activity and glyph occupancy were conflated, so a small
nonzero value selected a filled-looking base form rather than one low dot row.

**Resolution:** Separate four-level glyph height from within-level color
brightness. Small activity remains on the bottom row and brightens before a
higher dot row is added.

**Guard:** Mini-graph stack tests in `render.zig` cover low levels and the
transition to the next row.

## R002 — New pixels dimmed already-lit horizontal pixels

**Symptom:** When a row gained more than one horizontal Braille dot, an existing
dot appeared to dim.

**Cause:** A cell-wide shade was influenced by occupancy/pair composition rather
than representing monotonic sample activity.

**Resolution:** Shade selection is monotonic and owned by the current sample.
Increasing a sample within a height band cannot select a darker color.

**Guard:** `render.zig` has a no-dimming-on-next-row test.

## R003 — 5% was dimmer than 4%; equal 3% rows differed

**Symptom:** Reference screenshots showed C9/C8 and C28/C29 with inverted or
inconsistent blue shades, and C17 sometimes appeared to ramp backward.

**Cause:** Color charge depended on raw fractions and neighboring Braille pair
state while the label displayed a rounded whole percentage. Two labels that
looked equal could therefore color differently, and cell phase could reverse
the apparent ramp.

**Resolution:** Quantize core usage compatibly with the displayed whole
percentage and calculate a deterministic usage charge. Glyph and shade no
longer depend on a partner sample.

**Guard:** Tests assert that four percent remains idle, five percent is visible,
and equal displayed percentages produce equal shades.

## R004 — Histories looked unnaturally uniform

**Symptom:** Most per-core lines were almost solid even though btop showed more
short-lived variation.

**Cause:** The earlier representation emphasized a current fill/steady state
instead of showing one fresh history observation per update.

**Resolution:** Each core owns a proper time ring and appends one sample per
refresh. The entire available graph width is history, not a repeated current
meter.

**Guard:** Dynamic history sizing and chronological ring iteration tests.

## R005 — Mini graph did not use dynamic width

**Symptom:** The inlay grew wider but individual core histories retained a
short, fixed graph area.

**Cause:** Inlay pane width and per-line history width were calculated
independently.

**Resolution:** Layout derives the core line width from available inlay width;
the corresponding rings resize on geometry changes. The inlay remains
right-justified and vertically centered.

**Guard:** Core layout tests cover width computation and tiny-terminal fallback.

## R006 — Idle cells sometimes disappeared entirely

**Symptom:** CPU and process mini histories occasionally contained no Braille
glyph—not even the desired dull-gray line.

**Cause:** Zero normalized activity emitted a space or zero-dot mask.

**Resolution:** The default fully idle mask is `0xc0`, the Braille bottom row
`⣀`, colored with `color_inlay_idle`. In a mixed active/idle pair, the idle half
is blank to avoid duplicating the active cell color. A configuration option
allows the CPU inlay to choose blanks for fully idle cells too.

**Guard:** Tests check the idle glyph and an unbroken baseline.

## R007 — Green regions shifted left and right every update

**Symptom:** The lower-right green portion of a mini graph oscillated laterally
on consecutive frames.

**Cause:** A two-sample helper chose cell color from one member of the pair while
the apparent active dots could come from the other. Advancing the pair phase
changed which sample owned the color.

**Resolution at the time:** Single-row graphs were changed to one full cell per
sample so one value owned both mask and color.

**Superseded by R021:** Full-cell samples fixed the color oscillation but
duplicated every sample across both dot columns. Paired mini cells now choose
color from the stronger member rather than from a fixed left/right side.

## R008 — GPU activity was always two Braille columns wide

**Symptom:** Even a one-refresh GPU event occupied both dot columns of a tall
Braille cell.

**Cause:** In correcting single-row graphs, the GPU renderer duplicated one
sample into both halves instead of preserving the tall graph's two-sample model.

**Resolution:** GPU remains a tall graph. Its left and right Braille columns use
two independent chronological samples.

**Guard:** A GPU test explicitly verifies independent columns.

## R009 — Page/disk graphs shifted, morphed, and alternated gaps

This regression appeared in several stages.

### Stage A: changing shape while moving left

**Symptom:** A spike changed height or shade on later frames rather than moving
left intact.

**Cause:** Raw page rates were stored, then every old point was divided by the
newest adaptive maximum on every render.

**Fix:** Store the normalized value at capture time.

### Stage B: draw, jump left, draw again

**Symptom:** A point stayed/drew, moved in a two-step rhythm, then drew again.

**Cause:** Two-sample packing advanced logical time in pairs while refreshes
arrived singly.

**Fix at the time:** Adopt the one-cell/one-sample process mini-graph model.

### Stage C: dot, empty, dot, empty

**Symptom:** An attempted fixed-left-column workaround produced alternating
occupied and empty halves.

**Cause:** The implementation was still treating half-cells as time positions,
only pinning one side.

**Resolution at the time:** Page in/out and disk I/O rendered a full cell per
history sample. No pair phase existed.

**Superseded by R021:** The full-cell workaround itself made samples two dot
columns wide. Current pairing is based on the right-aligned logical ring order,
not a fixed side or a two-refresh phase.

## R010 — Page rate text changed meter size

**Symptom:** A `0B/s` reading left a longer graph than a larger value such as
`200KiB/s`.

**Cause:** Label width was derived from the formatted string, so the meter got
whatever columns remained.

**Resolution:** Page rate fields reserve a fixed width (`page_rate_width`), and
spacing is part of layout rather than incidental formatting.

**Guard:** Compact memory/page rendering tests.

## R011 — Selected-process graph inherited mini-graph motion bugs

**Symptom:** The larger selected-process plot exhibited jumping/doubling similar
to the page graphs.

**Cause:** Its time packing did not consistently match its taller graph model.

**Resolution:** The selected process uses its own chronological 512-sample ring
and the correct large-graph single-column progression within its renderer.

**Guard:** The selected-process graph test checks a one-column event rather than
a duplicated event.

## R012 — Very light processes were invisible

**Symptom:** Process mini graphs technically retained a dim-to-bright model but
could not visibly distinguish low nonzero activity from idle gray.

**Cause:** The general usage charge was too close to the idle endpoint for tiny
process percentages.

**Resolution:** Process rows use a small `process_activity_floor` for color
visibility while retaining their honest numeric CPU value.

**Guard:** Process mini-graph rendering tests and the idle baseline test.

## R013 — Arrow keys did not navigate processes

**Symptom:** Up/Down had no effect in some terminals/multiplexers.

**Cause:** Input decoding recognized only one of the common cursor-key escape
formats.

**Resolution:** Accept both CSI and SS3 arrow sequences.

**Guard:** `terminal.zig` escape-sequence test.

## R014 — Process selection was invisible or ambiguous

**Symptom:** Arrow movement changed the selected detail but did not highlight a
row. With multiple processes sharing a name, the user could not tell which one
would be chosen.

**Cause:** Navigation and committed detail were modeled as one state and could
be inferred by name rather than presented as an exact PID cursor.

**Resolution:** Maintain `cursor_pid` and `selected_pid`. Up/Down highlights the
exact PID; Enter commits it and clears the cursor/highlight.

**Guard:** Main-level selection tests cover cursor movement, exact PID commit,
and cursor clearing.

## R015 — Selected detail visually merged with the table

**Symptom:** The singled-out process was difficult to distinguish from process
rows and did not resemble the requested reference.

**Resolution:** Add an enclosing border, larger CPU history, labeled fields,
wrapped command information, and a stippled separator before the table header.

**Guard:** Selected process detail and process layout tests in `render.zig`.

## R016 — Static pane numbers broke when GPU was absent

**Symptom:** If GPU was unavailable, `2` would have referred to a nonexistent
pane or later panes would keep confusing gaps.

**Resolution:** Construct numbers from runtime module availability. CPU stays
`1`; memory becomes `2` without GPU.

**Guard:** Main-level numbering tests cover GPU-present and GPU-absent maps.

## R017 — Horizontal RAM consumed excessive height

**Symptom:** A handful of horizontal memory meters stretched across a large
vertical pane, squeezing process content.

**Cause:** Layout treated memory as a proportional region rather than giving its
orientation a natural height.

**Resolution:** Horizontal RAM selects full/compact/tiny forms and stops growing
after its preferred content height. Dead space is acceptable. Storage panes may
be asymmetric.

**Guard:** Short/horizontal memory layout tests and lower-layout tests.

## R018 — Adding network squeezed CPU into tiny fallback

**Symptom:** At a representative 140×50 terminal, reserving network height
caused the CPU core inlay to display `terminal too tiny` unnecessarily.

**Cause:** The lower-region height estimator summed generous preferred heights
before allowing compact memory and natural disk sizes.

**Resolution:** Budget compact minima first (roughly memory 6, disk 4, network
6), let disk follow visible mounts, then give remaining lower-left space to the
bottom-pinned network graph.

**Guard:** Live 140×50 verification and layout tests. Future pane additions must
test their effect on the whole screen, not just their local rectangle.

## R019 — CPU model included unwanted core-count marketing text

**Symptom:** The inlay title used an AMD model string with an appended core-count
phrase, even though exact model without core count was requested.

**Resolution:** Remove the AMD `N-Core Processor` suffix while leaving product
terms such as Intel `Core` intact.

**Guard:** CPU model cleanup test.

## R020 — Missing GPU was treated like collapsed GPU

**Symptom:** A nonfunctional GPU header could reserve rows or a pane number.

**Resolution:** Availability and user collapse are separate. Discovery failure
removes GPU geometry and numbering entirely.

**Guard:** GPU pane/layout and number mapping tests.

## R021 — Mini histories duplicated every update across both dot columns

**Symptom:** CPU core, process row, page-in/page-out, and disk-I/O histories
updated in two Braille dot columns at once while aggregate CPU, GPU, and network
advanced one column per refresh.

**Cause:** The mini renderer used symmetric masks (`0xc0`, `0xe4`, `0xf6`, and
`0xff`) for each scalar history sample. One ring entry advanced per refresh, but
rendering copied that entry into both halves of a Braille character. Tests and
documentation incorrectly protected the full-cell workaround from R007/R009.

**Resolution at the time:** Pack two chronological samples per mini cell. Right-align an
odd sample count, leave an inactive half blank when its partner is active, and
select the character color from the stronger active sample because ANSI has
only one foreground color per character. Fully idle cells retain the dim
baseline. Per-core history capacity was doubled so its visible time span does
not shrink.

**Superseded by R023:** Pair geometry alone was insufficient; retaining btop's
two independently evolving phases is also required.

**Guard:** Focused core, process, page, and disk tests render a single impulse
with consecutive ring heads and verify right-half to left-half movement. A
history-sizing test verifies two retained samples per CPU mini cell.

## R022 — Low mini-graph noise exposed the left/right phase as a blinking dot

**Symptom:** After R021 removed the duplicated half-column, ordinary low CPU,
process, page, and disk samples appeared as a lone bottom dot alternating sides.
The missing partner also looked like a blank punched into the idle baseline.

**Cause:** Tiz used `ceil(value * 4)` for a height-one graph. That promoted every
positive value, including 1–4%, into an active one-sided glyph. R021's geometry
was correct, but its quantization made the phase conspicuous under normal idle
noise. The earlier notes incorrectly treated geometry as the complete fix.

**Resolution at the time:** Port btop's height-one biased rounding. Visible
levels now begin at 5%, 30%, 55%, and 80%; lower non-process samples retain the
complete dim baseline. As in btop, a genuinely non-idle process sample between
0.1% and 4.9% is floored to the first visible level without changing its
numeric CPU value.

**Superseded by R023:** The quantization was correct, but the conclusion that a
full redraw could reconstruct btop's phase from ring order was not.

**Guard:** Boundary tests cover 4/5, 29/30, 54/55, and 79/80 percent, both low
half orientations must collapse to the same complete idle glyph, and process
floor tests cover the 0.1% visibility boundary.

## R023 — Stateless re-pairing made the entire mini history change phase

**Symptom:** Core, process, paging, and disk histories no longer duplicated a
sample, but dots still appeared to oscillate left/right and the idle line
looked punctured as the frame updated.

**Cause:** Tiz rebuilt every mini cell from the complete ring on every frame and
treated ring-head parity as btop's selected phase. That is not how btop's
height-one graph works. Btop retains two independently evolving graph
representations and advances only one of them for each new value. Stateless
re-pairing can change the left/right ownership of the complete visible history,
and it can advance again during a redraw even though no collector sample was
added.

**Resolution:** Remove the stateless mini renderer and replace it with
`mini_graph.Graph`. The new component retains two sample-cell buffers, switches
one buffer per monotonic collector generation, and returns the current buffer
unchanged for same-generation redraws. Initialization, resize, and missed
generations rebuild from chronological ring data. Rendering uses btop's exact
height-one 5×5 Braille table and composes the inactive row into each final
glyph.

**Guard:** Module tests assert the persistent sequence right half → left half →
right half of the preceding cell, and assert that a same-generation sync does
not toggle the selected phase. Focused render tests exercise that state through
core, process, page, and disk call sites.

**Current again after R026:** The phase model was correct in principle, but its
implementation was later replaced and then reintroduced through incompatible
layers. R026 records the clean source-guided rebuild.

## R024 — Separate mini graphs kept diverging from main graphs

**Symptom:** RAM page-in/page-out, disk I/O, process rows, and CPU-core graphs
continued to appear to update two Braille columns at a time or change phase,
while aggregate CPU and GPU histories moved correctly.

**Cause:** One-row graphs had a separate stateful implementation with phase
buffers, special height boundaries, low-process promotion, baseline overlays,
and sampling-generation synchronization. Its time model was no longer the
same code path as the working full-height graphs.

**Resolution:** Delete `mini_graph.zig` and all graph-bank/generation plumbing.
Move chronological ring windowing and Braille masks to `graph.zig`. All
Braille renderers now use that code, with one-row call sites passing
`height = 1`.

**Guard:** Shared-geometry tests cover right alignment, wrap-around, independent
left/right samples, and use of the full-height masks at height one. Focused RAM,
disk, process, core, GPU, network, and selected-process tests exercise the
common path.

## R025 — Shared geometry lost the idle and low-process presentation

**Superseded by R026.** The seek-back underlay described here was not a valid
composition operation in a terminal cell.

**Symptom:** The phase bug improved after R024, but the dull-gray baseline was
gone and low process activity no longer transitioned visibly from dim to
bright.

**Cause:** Removing the old mini-graph subsystem also removed presentation
behavior that did not depend on its broken state model. Raw height-one rounding
cannot display process activity below its first natural dot threshold.

**Resolution:** Paint `color_inlay_idle` `⣀` cells as an underlay, seek back,
and overlay only nonzero masks from the shared renderer. At the process render
boundary, activity of at least 0.1% is given one visible dot and each cell is
colored by a monotonic idle-to-usage charge based on its historical value.

**Guard:** Tests assert the exact all-idle baseline, baseline presence in core
graphs, the 0.1% process visibility boundary, monotonic process brightness, and
continued right-half/left-half sample motion.

## R026 — Overlay writes punched holes through idle mini graphs

**Symptom:** A later shared-geometry rewrite briefly improved motion, then idle
core, process, paging, and disk graphs again showed blank holes. The dull-gray
baseline and low-process dim-to-bright behavior also disappeared or varied
between iterations.

**Cause:** Two defects were conflated. Ring-parity reconstruction did not
reproduce btop's persistent switching representations. After that was fixed,
the renderer still painted `⣀`, sought backward, and wrote an active glyph as
if its unset Braille dots were transparent. A terminal replaces the complete
character, so a right-only glyph erased the left baseline dot and the next
phase erased the right one. That created both the hole and the apparent idle
left/right wobble.

**Resolution at the time:** Remove the stateless mini renderer and rebuild
`mini_graph.zig` directly from btop's `Draw::Graph` height-one behavior. The new
module owns two cached cell buffers, toggles only on a new collector generation,
uses btop's 5x5 symbol mapping and `+0.3` bias, and rebuilds deterministically on
resize or a missed generation. `render.zig` writes every cell once and ORs the
inactive `⣀` bits into every active mask before encoding it. At the first
visible level, left-active and right-active masks therefore both display the
same complete baseline glyph; activity is conveyed by the fade color without
a phase wobble. Fading interpolates only the foreground color from inactive
gray to the normal heat color.

**Guard at the time:** `mini_graph.zig` tests exact quantization boundaries, odd and wrapped
history rebuilds, phase advancement, and same-generation stability. Render
tests cover continuous idle output, identical left/right first-level frames,
baseline-bit preservation, monotonic fading, and stateful core, process, page,
and disk movement. Debug tests and ReleaseFast builds exercise the production
graph bank and generation plumbing.

**Superseded in presentation by R027:** OR-ing the baseline into the foreground
mask removed holes but made both horizontal dots share the activity color.

## R027 — Foreground baseline composition moved color two dots at a time

**Symptom:** Video inspection showed that holes were gone, but mini graphs still
moved in two-pixel blocks and changed two adjacent baseline dots gray → bright
→ gray on updates.

**Cause:** ANSI assigns one foreground color to the entire character. The R026
renderer combined the two-dot baseline and the one-sided activity mask into one
Braille glyph, so both baseline dots necessarily inherited the active sample's
color. Preserving the baseline shape had destroyed independent half-column
color motion.

**Resolution:** Put the dull-gray baseline in the terminal's independent
underline-color plane (SGR 58) and request a dotted underline. Emit only btop's
raw activity mask as the foreground glyph. Empty cells are underlined spaces;
active cells retain the same underline while one left or right Braille column
moves and fades independently. Standard underline is enabled before the dotted
extension, providing a straight-line shape fallback when styled underlines are
unsupported.

**Guard:** The idle test asserts the exact underline-color/style lifecycle. The
first-visible-level test asserts consecutive frames contain right-only then
left-only masks, the same activity color, and the same independent baseline.
Core, process, page, and disk movement tests continue to protect raw btop masks.

**Superseded by R029:** Styled underlines and half-cell motion were removed from
mini graphs entirely.

## R028 — Compact RAM bars had value-dependent lengths

**Symptom:** The Free RAM bar could be one or more cells longer than Used,
Available, or Cached even though all rows occupied the same pane width.

**Cause:** Each row calculated its bar width by subtracting the current
formatted value's character count. A shorter value such as `1.3G` therefore
left more cells for its bar than a value such as `47.6G`.

**Resolution:** Compact RAM rows now reserve fixed-width label and value
columns. Used, Available, Cached, Free, and optional Swap bars consequently use
the same number of cells at every update. Compressed RAM remains enabled by
default through `memory_show_compressed`; its presence is identified by
`Used (comp)` with the `(comp)` suffix dimmed.

**Guard:** Render tests compare compact Used and Free bar cell counts across
different value widths, verify the dimmed compressed label in compact, full,
and vertical layouts, and verify that disabling compressed presentation removes
both the segment and its labels.

## R029 — Half-cell mini graphs still punched holes and wobbled

**Superseded by R030.**

**Symptom:** Even after matching btop's phase buffers and moving the baseline to
the underline plane, real terminals still showed missing baseline segments and
left/right motion that read as wobble rather than smooth history movement.

**Cause:** The design asked one indivisible terminal cell to behave like two
independently colored time columns. Braille dots do not have independent color
or replacement semantics: writing a glyph replaces the whole cell, and styled
underline support varies between terminals. The phase cache preserved that
fundamental mismatch instead of removing it.

**Resolution:** Replace the mini-graph subsystem from scratch. A mini history is
now a stateless, chronological, right-aligned window with one sample per
terminal cell. Each sample emits one complete symmetric Braille bar (`⣀`, `⣤`,
`⣶`, or `⣿`) and owns the cell's single foreground color. Idle positions emit
dull-gray `⣀`; no spaces, overlays, underlines, graph banks, PID caches, phase
buffers, or collector generations participate in rendering.

**Tradeoff:** Mini graphs use half the horizontal sample density of tall
Braille graphs. In return, an impulse moves one stable terminal cell per refresh
without changing side, shape, or baseline composition.

**Guard:** Module and render tests cover complete-cell masks, idle opacity,
right alignment, wrap-around, whole-cell impulse motion, invalid input, low
process fading, and the core/process/page/disk call sites.

## R030 — Full-cell Braille lost density and scaled pixel graphs looked soft

**Symptom:** Assigning a full Braille character to every sample stopped the
replacement conflict but halved useful horizontal history density. The first
Kitty graphics prototype restored density but appeared out of focus because a
small logical bitmap was scaled to a terminal-cell rectangle.

**Cause:** Density and color ownership had been treated as the same problem.
Braille can retain two dot-column samples if the final glyph is colored once;
pixel graphics can color them independently. The prototype blur was ordinary
image resampling, not a protocol limitation.

**Resolution:** Retain two mini samples per cell. The Braille fallback composes
left and right masks, then assigns one direct color with no fade. Direct Kitty
and Ghostty sessions prefer a separate graphics backend that rasterizes at the
exact PTY-reported cell pixels, aligns sample boundaries to integers, and never
enables itself when that geometry would require scaling. Unsupported terminals
and multiplexers fall back to Braille.

**Guard:** Tests cover left/right Braille masks, one-dot-column motion, direct
active colors, exact cell-size validation, native RGBA geometry, opaque hard
bars, compressed protocol metadata, cursor preservation, and every mini-graph
call site.

## R031 — Wide disk histories permanently stopped short

**Symptom:** A disk I/O history occupied only part of a wide pane even after Tiz
had run long enough to fill its complete ring.

**Cause:** Each configured disk retained only 64 samples while the renderer can
show two samples in each of as many as 512 graph columns. Right alignment was
correct, but the permanent left padding made the fixed-capacity history visibly
short.

**Resolution:** Disk histories now retain 1024 samples, and the other fixed
full-width histories use the same maximum. The legacy Disk I/O view is framed
as `IO% [ … ]`, matching legacy Pressure and making the exact graph boundary
unambiguous. D047 later added a deliberate responsive inset and D048's quiet
cards intentionally omit the brackets; neither is history exhaustion.

**Guard:** The disk pane test verifies legacy brackets and the quiet card's
usage/activity width equality, and collector capacities match the renderer's
two-samples-per-cell maximum. Native multi-row tests verify that a whole graph
is emitted as one exact-size placement.

## R032 — Peripheral batteries could masquerade as a laptop battery

**Symptom:** A desktop with a battery-powered controller, mouse, or headset
could show that device's charge in the CPU border as though it were the host's
battery.

**Cause:** Linux exposes both system and peripheral batteries through
`/sys/class/power_supply`, and both commonly report `type=Battery`.

**Resolution:** Battery discovery rejects `scope=Device`, prefers explicitly
system-scoped entries, uses conventional battery names as a secondary signal,
and disables the field when no suitable candidate exists.

**Guard:** Battery tests cover candidate ranking, device-scope rejection,
capacity fallbacks, and status parsing. CPU-border tests cover exact-centered
battery placement, ten stable segment cells, retained percentage-only mode,
configurable charge colors, explicit discharge/AC/charging/unknown states,
critical and danger boundary colors, right-aligned uptime, and narrow-width
collision handling. Time-to-empty tests cover rate conversion, compact
formatting, and dropping only the estimate when space is constrained.

## R033 — Interpolated temperature colors looked muddy when cool

**Superseded as the default by R035. The resolution remains the rollback path.**

**Symptom:** A low CPU temperature could appear brownish instead of reading as
cool blue. The battery depletion ramp had similarly limited control over its
intermediate colors.

**Cause:** The renderer interpolated directly between a small number of distant
RGB endpoints. Intermediate channel values did not necessarily pass through
the intended thermal colors.

**Resolution:** CPU temperature and battery charge now use configurable
discrete bands selected from explicit blue, yellow, orange, red, and hot-pink
theme colors. Separate settings select two through five active bands while
retaining both endpoints.

**Guard:** Parser tests validate every new color and the band-count range.
Renderer tests pin all five temperature and battery bands as well as reduced
three-band selection.

## R034 — Configuration failures exposed only a generic error name

**Symptom:** A configuration mismatch on another machine exited with only
`UnknownConfigKey`, leaving the user to guess which file and setting failed.

**Cause:** The parser returned plain Zig errors without retaining the source
line, key, or value that produced them.

**Resolution:** Detailed parsing records the current source context and emits a
single stderr diagnostic before terminal startup. Reported parse errors exit
without appending the redundant generic Zig error footer.

**Guard:** Configuration tests assert exact diagnostics for an unknown main
configuration key, an invalid value, and an unknown theme color key. A release
startup check verifies the same output through the executable.

## R035 — Uniform meter colors hid the intended gradient

**Symptom:** CPU temperature and battery bars selected one color for every
filled cell. Even with good threshold colors, the meter did not visually match
the persistent blue-green-pink gradient used by CPU graphs.

**Cause:** Meter fill and meter color were both derived from the current scalar
value. Cell position did not participate in color selection.

**Resolution:** Filled cells now take fixed colors continuously interpolated
from the CPU graph ramp. Temperature reveals blue through green to pink as heat rises. Battery
uses the reverse positional mapping so low remaining charge stays pink and the
high-charge end stays blue. Every meter cell receives its own ramp sample rather
than sharing one of five broad colors. Boolean settings retain the uniform five-band
behavior as an immediate rollback.

**Guard:** Renderer tests verify ordered blue-green-pink temperature output,
ordered pink-green-blue battery output, a pink final battery segment, and the
uniform rollback palette. Parser tests cover both rollback switches.

## R036 — Ghostty fell back to Braille despite supporting Kitty graphics

**Symptom:** `kitten icat` displayed images in Ghostty, while Tiz selected its
Braille graph renderer in the same terminal.

**Cause:** Direct-terminal detection did not include Ghostty's
`TERM_PROGRAM=ghostty` marker. In addition, native rendering required
`TIOCGWINSZ` window pixel totals to divide evenly by rows and columns; totals
that included terminal padding disabled graphics even when the exact cell pitch
was available from the terminal.

**Resolution:** Direct detection now includes the Ghostty marker. Tiz continues
to prefer divisible PTY geometry, then requests the exact cell dimensions with
`CSI 16 t` before falling back to text.

**Guard:** Terminal tests cover direct Ghostty environment detection and
fragmented cell-size replies using both seven-bit and eight-bit CSI forms. The
existing geometry test still rejects non-integral PTY totals so guessed image
scaling cannot return.

## R037 — Intel Arc 140V was treated as though no GPU existed

**Symptom:** A Lunar Lake laptop omitted the GPU pane even though its Intel Arc
140V was active and managed by the kernel.

**Cause:** GPU discovery implemented only NVIDIA NVML. The Arc 140V uses the
Linux `xe` DRM driver and therefore could never satisfy the NVML path.

**Resolution:** After trying NVML, discovery now accepts Intel Xe DRM cards
whose GT idle-residency counters are readable. Utilization is derived from the
idle delta, and actual graphics frequency is read from Xe sysfs.

**Guard:** Collector tests cover idle-delta normalization, clamping, exact DRM
card-name filtering, Xe uevent matching, and the Lunar Lake device label. A
main-level compact-height test verifies that adding a detected GPU preserves
the terminal row budget and all lower-pane allocations. The layout algorithms
and NVIDIA-first backend order remain unchanged.

## R038 — A visible laptop GPU squeezed RAM into its tiny fallback

**Symptom:** Once the Intel GPU pane appeared on a shorter terminal, the fixed
22-row CPU pane left RAM with only its summary fallback even though the large
aggregate CPU history had expendable vertical space.

**Cause:** Lower-primary layout allocation used the same CPU preference at
every terminal height. The core inlay could already flow into columns, but the
allocator never supplied a shorter pane that would activate that layout.

**Resolution:** Below a 64-row post-GPU budget, the CPU preference now targets
two core columns with a ten-row minimum. Eight logical cores therefore render
as two stacks of four in a ten-row CPU pane, returning twelve rows to RAM and
the other lower panes. Larger budgets retain 22 rows, as does the 32-thread
workstation even on the compact path.

**Guard:** Layout tests assert the laptop's 10/45 CPU-to-lower split, restored
RAM preferred height, exact two-by-four core arrangement, 32-thread workstation
height, threshold behavior, and the `cpu_compact = false` 22-row rollback.

## R039 — Integrated Intel displayed empty discrete-GPU telemetry

**Symptom:** The Arc 140V pane devoted most of its right column to `--` values
for power, temperature, VRAM, memory utilization, and memory clock.

**Cause:** GPU rendering used NVIDIA's fixed nine-row information grammar for
every backend even though the Intel collector intentionally returned only
utilization and graphics clock.

**Resolution:** Backend identity now selects both preferred height and telemetry
grammar. Integrated Intel uses a seven-row pane and never prints the unsupported
dedicated-resource labels. Its reclaimed height remains available to the
responsive overall layout.

**Guard:** Renderer tests require Intel's utilization and graphics clock while
forbidding `VRAM`, `PWR`, `Temp`, and `Mem` labels. Height tests preserve nine
rows for NVIDIA, seven for Intel, and sixteen CPU rows at the laptop's new budget.

## R040 — Lower-pane surplus left CPU and GPU over-compressed

**Symptom:** On the Arc laptop, Network became very tall when Pressure was
collapsed and Process displayed far more rows than needed, while CPU and GPU
remained difficult to scan.

**Cause:** The five-row Intel target minimized GPU unconditionally, and the
compact CPU target only covered the two-column core inlay. Lower-primary layout
then sent every remaining row to the shared Network/Process region.

**Resolution:** Intel now receives seven panel rows and compact CPU height also
scales with the available post-GPU budget. The laptop resolves to a 7/16/41
panel-row split while still reporting its actual eight cores as a single stack;
only lower surplus is trimmed.

**Guard:** Integrated layout tests assert the exact split, full RAM height, and
the unchanged 22-row workstation CPU target. The source snapshot named in D053
provides full rollback.

## R041 — Saved vertical position pinned the laptop core inlay to the top

**Symptom:** The one-column C0–C7 mini-graph stack sat in the CPU pane's upper
right instead of balancing the aggregate graph vertically.

**Cause:** Core layout still honored the historical `inlay_vpos` setting, so a
saved `top` value overrode the newer responsive laptop geometry.

**Resolution:** Regular and tiny core layouts now always compute their top row
from the unused height and center themselves. The compatibility setting remains
accepted to avoid breaking existing configuration files.

**Guard:** Layout tests pass both legacy `top` and `bottom` settings into the
eight-core geometry and require the same centered result.

## R042 — Intel Xe frequency remained at zero while nvtop showed a clock

**Symptom:** The Arc 140V GPU pane showed no useful graphics frequency even
though nvtop displayed one.

**Cause:** Tiz read Xe's `freq0/act_freq`, which was present but returned zero
on the laptop. Nvtop reads `freq0/cur_freq`; the same diagnostic snapshot showed
that attribute returning 400 MHz.

**Resolution:** The Xe sampler now uses `cur_freq`, matching nvtop while
retaining the same single small sysfs read per refresh.

**Guard:** The collector test fixes `cur_freq` as the Xe frequency attribute;
the existing renderer test verifies the resulting MHz value is displayed.

## R043 — Intel shared-memory capability failure could look like zero usage

**Symptom:** A straightforward Xe memory-region query reports a valid system
memory total but zero used bytes when tiz lacks performance-monitoring
permission, making unavailable accounting indistinguishable from genuine idle.

**Cause:** The Xe UAPI intentionally masks the region's `used` estimate without
`CAP_PERFMON` or `CAP_SYS_ADMIN`.

**Resolution:** Tiz checks its effective capability mask. It accepts either
kernel-supported capability but documents only narrow `CAP_PERFMON`; when
neither is effective, it preserves the total while rendering usage as `--` and
prints `needs CAP_PERFMON`.

**Guard:** Collector tests cover the UAPI layout, system-region selection,
privileged zero, unprivileged zero, and both capability bits. Renderer tests
cover shared values and the permission hint while continuing to forbid Intel
`VRAM`, power, temperature, and memory-clock fields and all shared-memory text
from NVIDIA output.

## R044 — Native graphs disappeared for one or two frames

**Symptom:** An otherwise intact pane occasionally showed only its black
background for one or two refreshes, after which the complete graph returned.

**Cause:** Every native refresh began by deleting all visible Kitty image
placements, then transmitted the replacement images. That destructive ordering
made a missing-image interval part of every frame and relied on synchronized
output to hide it completely.

**Resolution:** Direct native frames now alternate z-index banks. Tiz transmits
the complete replacement bank before deleting and freeing only the preceding
bank, so the old graph remains available until its replacement is complete.
Multiplexers retain their frame-wide compatibility transaction and own the
outer graphics replay.

**Guard:** Kitty frame-lifecycle tests require direct replacement transmission
to precede targeted deletion of the prior z-index, forbid a destructive delete
on the first direct frame, and preserve the clear-first transaction selected
for retained multiplexers. Terminal detection tests prevent inherited Kitty
markers from bypassing probes under `screen-*`.

**Still reproducible through mnfld:** The resolution above closes only the
direct-terminal path. Tiz deliberately selects `clear_before_replace` for a
`screen-*`/multiplexer environment because the retained mnfld graphics subset
accepts frame-wide `d=A` deletion but not targeted `d=Z` bank retirement. After
the newer mnfld negotiates Kitty graphics successfully, this compatibility path
is active again and still starts every Tiz refresh by destructively clearing
the retained image set.

Mnfld currently applies that clear immediately and commits each subsequently
completed image independently. It does not use Tiz's enclosing synchronized
output `CSI ? 2026 h`/`CSI ? 2026 l` pair as an atomic retained-frame boundary.
Its server drains all bytes currently available from the pane PTY, but a large
frame can temporarily reach `EAGAIN` after the clear and CPU images and before
the GPU image's final chunk. Publishing the graphics-store revision at that
point produces a valid partial frame with no GPU history; the next PTY event
commits the GPU image and makes it return. This matches the observed occasional
whole-GPU-graph blink rather than a torn or incorrectly sampled graph.

The robust boundary fix belongs in the retaining multiplexer: stage graphics
mutations between synchronized-output begin/end, atomically replace the
committed pane image set at the end marker, and publish one graphics revision.
A regression must retain the previous complete CPU/GPU set while feeding
`sync-on`, `d=A`, a replacement CPU image, and an incomplete GPU image; only
after the GPU's final chunk and `sync-off` may the replacement set become
visible. Tiz must not select its z-index-bank strategy through mnfld until the
multiplexer also understands and bounds `d=Z` retirement.

## R045 — Rock64 temperature source was excluded

Rock64 exposes its RK3328 SoC temperature as hwmon `soc_thermal` and thermal
zone `soc-thermal`. Discovery rejected the hwmon name and accepted only the
underscore variant in the thermal fallback, leaving both paths unavailable.

Both spellings now qualify as CPU/SoC temperature sources. Filesystem fixtures
exercise hwmon discovery, thermal fallback after the hwmon input disappears,
and exclusion of GPU thermal zones. Inputs consistently use millidegrees
Celsius, including readings near zero, and non-finite values are rejected.

## R046 — CPU power discovery assumed one RAPL transport and layout

The power collector probed only hard-coded `intel-rapl:N` and `amd-rapl:N`
paths. MMIO and nested package counters could be missed, while access-denied
package counters looked identical to hardware without power telemetry.

The reported laptop issue was confirmed as an access restriction: the existing
collector displayed watts when run as root. The discovery changes cover other
RAPL layouts; they do not remove Linux filesystem permissions. Group-read setup
is documented in `DEVELOPMENT.md` and must be applied on the affected laptop.

Discovery now enumerates Intel/AMD RAPL entries and bounded control-directory
children. Tests cover flat MMIO packages, nested Intel packages, exclusion of
core/system domains, permission denial, and readable hwmon fallback. Energy
tests cover baseline, wrap, unknown-range resets, and non-advancing timestamps.
The CPU footer distinguishes discovery-time denial with `Pwr denied`.

Temperature and power modules must be explicitly referenced by the root test
suite: imports used only by the application entry point did not include these
collector tests in `zig build test`.

## R047 — Darwin CPU time and page sizes differ from Linux assumptions

Darwin's proc_taskinfo CPU totals use Mach absolute time, whose tick rate is
not nanoseconds on M1. Convert through mach_timebase_info before dividing by
the actual monotonic refresh interval. Use wide intermediate arithmetic and
preserve CPU normalization (one busy core is 100% in per-core mode).
VM counters must use the runtime page size, including 16 KiB M1 pages, and
compressed-memory meters must use physical compressor occupancy.

Portable tests cover M1's 125/3 timebase, overflow, CPU normalization, truncated
argv, exclusion of environment data, 16 KiB memory accounting, battery states,
and unavailable disk activity. Native macOS tests exercise the actual
collectors when the transferable test executable runs on the Mac.

## R048 — M1 Pro CPU power froze and padded GPU states hid the clock

**Evidence:** MacBookPro18,1 / Apple M1 Pro / macOS 27.0 build 26A428. Ten
one-second samples showed zero deltas for CPU Energy and CPU cluster rails;
both PMP energy subscriptions failed. GPU Energy advanced by about 0.04–0.09 J
per sample and already produced readable GPU watts. GPU temperature was readable.

**Cause:** Named CPU energy discovery succeeds despite frozen values. The
earlier base-M1 PMP fallback does not provide a usable subscription on this M1
Pro. The GPU driver exposes P1..P15, while its six-step frequency table covers
P1..P6; the collector rejected even the unused trailing zero-residency states.

**Guard:** Request the independently verified CLPC CPU report using the live
M1-family driver's registry ID on recognized macOS versions, preserve legacy
fallbacks, and expose report IDs/errors/deltas in the device probe. A native
metadata test checks descriptor interpretation. Compile-time tests check exact
M1 driver/OS report selection and the captured padded GPU-state layout; nonzero
residency outside the frequency table is still rejected. The new CLPC readings
and GPU clock fix require another device run. GPU power collection is unchanged.

## R049 — macOS pressure only displayed a Linux-only unavailable message

**Symptom:** Expanding Pressure on the M1 Pro showed `Linux PSI unavailable`
with no native bars or histories, after CPU power was confirmed working.

**Cause:** The Darwin pressure collector returned an empty Linux-shaped sample
and the renderer had only PSI semantics. macOS pressure also defaulted off.

**Guard:** Dispatch explicitly by sample kind. Native memory and thermal
states have independent availability, labels, meters, and histories. Never
route them through PSI percentage/average formatting, and never substitute CPU
usage or disk activity for stall time. Compile-time rendering checks cover
both histories, qualitative labels, missing readings, and every row's width
across compact and narrow panes. State/history tests distinguish healthy zero
from unavailable data. A native macOS test reads both APIs and checks history
reset without creating artificial system pressure. The device APIs remain to
be validated on the M1 Pro.

## R050 — macOS pressure cards diverged from the Linux reference layout

**Symptom:** The native Memory/Thermal pane was visible but lacked Linux's
three CPU/Mem/I/O cards with a current meter and immediately aligned history.

**Guard:** Remove the separate native card renderer. Both platforms use the
same card and compact/legacy geometry; per-resource metric tags select labels
and units. The user explicitly chose labeled CPU/I/O activity estimates. Mach
CPU tick deltas and root storage throughput supply independent histories, while
memory keeps its native state. Never format adaptive I/O throughput as stalled
time or disk capacity. Compile-time tests compare each Linux/macOS track's
column, require three equal meters/histories, cover both layout modes and narrow
widths, and exercise counter wrap, first/missing deltas, valid idle, and I/O scale.
Native tests read CPU/root I/O without depending on other panes. Device checks
should confirm all three rows update and Disk can be collapsed independently.

## R051 — macOS CPU inlay omitted its frequency range

**Symptom:** After the M1 Pro's other panes were working, the CPU mini-graph
title had no frequency reading, unlike the Linux port.

**Cause:** The Darwin CPU collector always returned null frequency. The shared
inlay already supported GHz/MHz ranges but received no live value.

**Guard:** Add an optional M1 IOReport CPU cluster-frequency collector using
the device DVFS tables. Compile-time tests cover channel selection, active-time
weighting, unused slots versus mismatched activity, all-idle versus missing
data, active-cluster range construction, and the actual inlay title in both
units. A native test exercises the integrated CPU sampler over multiple polls.
Diagnostics include table/state/cluster data even if source discovery fails.
CPU-frequency availability and response still require the M1 Pro device run.

## Tests that encode visual behavior

Test names can evolve, but the suite currently covers these categories:

- block versus Braille selection;
- direct Ghostty native-graphics detection and exact cell-size reply parsing;
- Braille dot mapping for tall graphs and left/right mini columns;
- right-aligned chronological ring windows and wrap-around;
- opaque mini glyphs without underline or overlay escapes;
- continuous idle baselines and direct low-process active color;
- hot-pink heat endpoint, persistent thermal/charge gradients, rollback bands,
  and the 75% text ramp;
- CPU bar styles, temperature units, frequency units, and footer;
- centered segmented battery/percentage and right-aligned uptime border fields;
- responsive core-inlay layout;
- independent GPU columns;
- Intel Xe utilization math and compact GPU-present layout allocation;
- compressed/vertical/short RAM rendering and equal compact bar lengths;
- page activity dot-column movement;
- disk quiet cards, equal usage/activity track widths, current combined device
  throughput in the capacity-value column, graph-attached direction colors,
  complete legacy rollback, and dot-column I/O movement;
- disk I/O framing and full-width history capacity;
- usage-aligned Disk history and meter-aligned Pressure history;
- Pressure quiet cards, 22-cell paired tracks, `1m`/`5m` averages,
  narrow-width fallback, positive-value short meters, and complete legacy
  rollback;
- network counters, pane content, and mirrored upload;
- process mini graphs and selected detail graph width;
- process layout, detail, separator, and selection transitions;
- dynamic pane numbering and lower-pane layout.

## Regression checklist for graph changes

Before accepting a graph-helper refactor, verify at least:

1. an all-zero mini history is a continuous dull-gray `⣀` baseline;
2. a visible single impulse advances exactly one Braille dot column per refresh;
3. the impulse never duplicates while moving left/right through a glyph;
4. alternating low/high samples stay alternating without phase drift;
5. short histories are left-padded and keep the newest sample at the right edge;
6. wrap-around preserves chronological order;
7. formatted rate changes do not resize history width; and
8. each mini sample remains confined to its assigned left or right dot column;
9. positive process activity is visible with no idle-to-active fade; and
10. Kitty images match exact cell pixels and retain cursor position;
11. fixed history capacities cover the maximum visible two-sample width; and
12. CPU-border battery and uptime fields do not overlap at narrow widths.

When a visual regression is found, add a minimal history pattern test before or
with the fix. Screenshots are useful evidence, but deterministic glyph/color
tests are what prevent recurrence.
