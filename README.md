<h1 align="center">
  <img src="assets/tiz-logo.png" alt="tiz — System monitor made with Zig" width="360">
</h1>

I wanted to learn Zig, so I built **tiz**, a terminal system monitor heavily
inspired by [btop](https://github.com/aristocratos/btop).

Tiz runs on Linux and Apple Silicon macOS. It displays CPU, GPU, memory,
disk, pressure, network, and process activity.

**[User manual](docs/MANUAL.md)** · [Build and run](#build-and-run) ·
[Controls](#controls) · [Configuration](docs/CONFIGURATION.md)

## Terminal graphics

Tiz is designed for the [Kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/).
It draws graphs at the terminal's native pixel resolution, including the
small histories beside each CPU core and process.

These terminals support Kitty graphics on **both Linux and macOS**.

- [kitty](https://sw.kovidgoyal.net/kitty/)
- [Ghostty](https://ghostty.org/docs/features)
- [WezTerm](https://wezterm.org/features.html)

Start with `graph_renderer = auto` in a direct terminal session. Tiz falls
back to Unicode Braille if it can't detect graphics support or determine
the exact cell size. See [graph settings and troubleshooting](docs/MANUAL.md#terminal-graphics).

<p align="center">
  <a href="assets/tiz.png"><img src="assets/tiz.png" width="820" alt="Tiz on Linux showing eight CPU cores, Intel Arc GPU activity, memory, disk and network graphs, and a searchable process table focused on tiz"></a>
</p>

## Build and run

Use Zig 0.17.x and a UTF-8 terminal with truecolor support. Linux builds need
libc headers and the zlib development library.

```sh
zig build test
zig build -Doptimize=ReleaseFast
./zig-out/bin/tiz
```

Read the [user manual](docs/MANUAL.md) or open the local command reference
with `man ./zig-out/share/man/man1/tiz.1`.

Tiz loads `~/.config/tiz/tiz.conf` when present. To try the example settings,
run `./zig-out/bin/tiz -c "$PWD/tiz.example.conf"` on Linux or
`./zig-out/bin/tiz -c "$PWD/tiz.macos.conf"` on macOS. Adjust
`network_interface` and `disk_mounts` for your machine.

## Controls

| Key | Action |
| --- | --- |
| `1`–`7` | Toggle the pane with that number. |
| `↑` / `↓` | Browse process rows. |
| `←` / `→` | Change the process sort order. |
| `/` | Filter processes by name, command, user, or PID as you type. |
| `Backspace` | Delete the last search character. |
| `Enter` | Focus the highlighted process and return to the full table. |
| `Esc` | Cancel search or browsing and keep the focused process. |
| `q` | Quit outside search. |

See the [macOS notes](docs/MACOS.md) and [engineering guide](docs/README.md).

## No warranty

**This software is provided “as is.” Use it at your own risk.**

To the extent permitted by applicable law, the authors disclaim all warranties,
express or implied, including warranties of merchantability and fitness for a
particular purpose.
