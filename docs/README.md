# Tiz engineering notes

For installation, keyboard controls, and help interpreting the graphs, see
the [Tiz user manual](MANUAL.md).

This directory records the design and implementation state of **tiz** ("top in
Zig"). Tiz is a small, responsive Linux system monitor inspired primarily by
btop and earlier Tiz prototypes.

An initial native Apple Silicon collector port shares the existing UI and graph
engines. See [MACOS.md](MACOS.md) for the test binary, supported metrics,
cross-build instructions, and remaining device validation.

These notes describe the code as it exists now. They are intended both as a
handoff and as guardrails for later work: new panes and graph styles should fit
the existing collector/render split, remain configurable, and avoid adding idle
CPU cost.

## Documentation map

- [MANUAL.md](MANUAL.md) — setup, everyday use, and troubleshooting.
- [ARCHITECTURE.md](ARCHITECTURE.md) — runtime design, data flow, rendering,
  layout, and performance strategy.
- [CURRENT_STATE.md](CURRENT_STATE.md) — implemented features, controls,
  limitations, and unfinished areas.
- [MODULES.md](MODULES.md) — collector-by-collector details and Linux data
  sources.
- [CONFIGURATION.md](CONFIGURATION.md) — configuration precedence, every
  active option, aliases, themes, and examples.
- [DECISIONS.md](DECISIONS.md) — the important choices made so far and their
  rationale.
- [REGRESSIONS.md](REGRESSIONS.md) — graph and interaction bugs already
  encountered, their causes, and the invariants that prevent recurrence.
- [DEVELOPMENT.md](DEVELOPMENT.md) — repository map, build/test commands, and
  guidance for extending tiz safely.
- [MACOS.md](MACOS.md) — Apple Silicon port and native device testing.

## Repository map

```text
.
├── build.zig
├── tiz.example.conf
├── tiz.macos.conf
├── themes/
│   └── default.theme
├── src/
│   ├── main.zig
│   ├── config.zig
│   ├── terminal.zig
│   ├── render.zig
│   ├── graph.zig
│   ├── mini_graph.zig
│   ├── kitty_graphics.zig
│   ├── cpu.zig
│   ├── temperature.zig
│   ├── power.zig
│   ├── battery.zig
│   ├── uptime.zig
│   ├── gpu.zig
│   ├── memory.zig
│   ├── disk.zig
│   ├── pressure.zig
│   ├── network.zig
│   ├── process.zig
│   └── process_table.zig
└── docs/
    └── ...these notes
```

## Design shorthand

When these documents say:

- **collector**, they mean code that reads `/proc`, `/sys`, libc, or a device API and
  returns data without knowing how it will be drawn;
- **renderer**, they mean code that converts already-collected state into ANSI
  terminal output without reading the system;
- **pane**, they mean one independently visible or collapsible module;
- **mini graph**, they mean the stateless two-samples-per-cell one-row graph
  used for cores, process rows, page activity, disk activity, and pressure;
  Kitty graphics is preferred when available and Braille is the text fallback;
- **tall graph**, they mean the two-samples-per-cell multi-row model used for
  aggregate CPU, GPU, selected-process, and network histories; the preferred
  backend is Kitty graphics and the fallback is Braille.

## Documentation maintenance

Update these notes with the code:

1. Add configuration keys to `CONFIGURATION.md` when adding them to the parser.
2. Record intentional behavior changes in `DECISIONS.md`.
3. Add graph failures and their protecting invariant or test to
   `REGRESSIONS.md`.
4. Keep `CURRENT_STATE.md` honest about limitations; do not document a planned
   feature as implemented.
5. Keep implementation specifics in `MODULES.md` or `ARCHITECTURE.md`, rather
   than expanding this index.
