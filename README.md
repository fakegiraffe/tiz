<h1 align="center">
  <img src="assets/tiz-logo.png" alt="tiz — Top in Zig" width="360">
</h1>

I wanted to learn Zig, so I built **tiz**, a terminal system monitor heavily
inspired by [btop](https://github.com/aristocratos/btop).

Tiz runs on Linux and Apple Silicon macOS. It displays CPU, GPU, memory,
disk, pressure, network, and process activity. Graphs use the Kitty graphics
protocol when supported and fall back to Unicode Braille.

## Build and run

Use Zig 0.17.x and a UTF-8 terminal with truecolor support. Linux builds need
libc headers and the zlib development library.

```sh
zig build test
zig build -Doptimize=ReleaseFast
./zig-out/bin/tiz
```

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

See the [configuration reference](docs/CONFIGURATION.md),
[macOS notes](docs/MACOS.md), and [engineering guide](docs/README.md).
