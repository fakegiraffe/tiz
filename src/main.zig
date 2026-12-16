const std = @import("std");
const battery_module = @import("battery.zig");
const config_module = @import("config.zig");
const cpu = @import("cpu.zig");
const disk_module = @import("disk.zig");
const gpu_module = @import("gpu.zig");
const kitty_graphics = @import("kitty_graphics.zig");
const memory_module = @import("memory.zig");
const mini_graph = @import("mini_graph.zig");
const network_module = @import("network.zig");
const power = @import("power.zig");
const pressure_module = @import("pressure.zig");
const process_module = @import("process.zig");
const ProcessTable = @import("process_table.zig");
const render = @import("render.zig");
const temperature = @import("temperature.zig");
const terminal = @import("terminal.zig");
const uptime_module = @import("uptime.zig");
const selected_process_history_len = 1024;

const Pane = enum {
    cpu,
    gpu,
    memory,
    disk,
    pressure,
    network,
    process,
};

const PaneNumbers = struct {
    gpu: ?u8,
    memory: u8,
    disk: u8,
    pressure: u8,
    network: u8,
    process: u8,
};

const History = struct {
    values: std.ArrayList(f32) = .empty,
    head: usize = 0,

    fn deinit(self: *History, allocator: std.mem.Allocator) void {
        self.values.deinit(allocator);
    }

    fn resize(self: *History, allocator: std.mem.Allocator, capacity: usize) !void {
        const new_capacity = @max(capacity, 1);
        if (self.values.items.len == new_capacity) return;
        try self.values.resize(allocator, new_capacity);
        @memset(self.values.items, 0);
        self.head = 0;
    }

    fn push(self: *History, value: f32) void {
        self.values.items[self.head] = value;
        self.head = (self.head + 1) % self.values.items.len;
    }

    fn reset(self: *History) void {
        @memset(self.values.items, 0);
        self.head = 0;
    }
};

const CoreHistory = struct {
    values: std.ArrayList(f32) = .empty,
    cores: usize = 0,
    length: usize = 0,
    head: usize = 0,

    fn deinit(self: *CoreHistory, allocator: std.mem.Allocator) void {
        self.values.deinit(allocator);
    }

    fn resize(self: *CoreHistory, allocator: std.mem.Allocator, cores: usize, length: usize) !void {
        if (self.cores == cores and self.length == length) return;
        try self.values.resize(allocator, cores * length);
        @memset(self.values.items, 0);
        self.cores = cores;
        self.length = length;
        self.head = 0;
    }

    fn push(self: *CoreHistory, usage: []const f32) void {
        if (self.length == 0) return;
        const count = @min(self.cores, usage.len);
        for (usage[0..count], 0..) |value, core| {
            self.values.items[core * self.length + self.head] = value;
        }
        self.head = (self.head + 1) % self.length;
    }
};

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    if (@import("darwin.zig").enabled) {
        const args = try init.minimal.args.toSlice(init.arena.allocator());
        if (args.len == 2 and (std.mem.eql(u8, args[1], "--sensor-diagnostics") or std.mem.eql(u8, args[1], "--power-diagnostics"))) {
            return @import("macos_diagnostics.zig").run(init);
        }
    }
    var config = config_module.load(init) catch |err| {
        if (config_module.errorWasReported(err)) std.process.exit(1);
        return err;
    };
    const refresh_ns: u64 = config.refresh_ms * std.time.ns_per_ms;
    const cpu_model = cpu.modelName(init.io, init.arena.allocator()) catch "CPU";
    var battery_sensor = battery_module.Sensor.discover(init.io);
    defer if (battery_sensor) |*sensor| sensor.deinit();
    var battery_reading = if (battery_sensor) |*sensor| sensor.read(init.io) else null;
    var uptime_seconds = uptime_module.readSeconds(init.io);

    var session = try terminal.Session.start(init.io);
    defer session.stop();

    var sampler = cpu.Sampler.init(allocator);
    defer sampler.deinit();
    var gpu_sampler = if (config.gpu_panel) gpu_module.Sampler.discover(init.io) else null;
    defer if (gpu_sampler) |*active| active.deinit(init.io);
    const gpu_kind: ?gpu_module.Kind = if (gpu_sampler) |*active| active.kind() else null;
    const gpu_detected = gpu_kind != null;
    const pane_numbers = paneNumbers(gpu_detected);
    var memory_sampler: memory_module.Sampler = .{};
    var disk_sampler: disk_module.Sampler = .{};
    defer disk_sampler.deinit();
    var pressure_sampler: pressure_module.Sampler = .{};
    defer pressure_sampler.deinit();
    var network_sampler: network_module.Sampler = .{};
    var process_sampler = try process_module.Sampler.init(allocator, init.io);
    defer process_sampler.deinit();
    var history: History = .{};
    defer history.deinit(allocator);
    var core_history: CoreHistory = .{};
    defer core_history.deinit(allocator);
    var temperature_history: History = .{};
    defer temperature_history.deinit(allocator);
    var gpu_history: History = .{};
    defer gpu_history.deinit(allocator);
    var process_detail_history: History = .{};
    defer process_detail_history.deinit(allocator);
    try process_detail_history.resize(allocator, selected_process_history_len);
    var temperature_sensor = if (config.core_inlay)
        temperature.Sensor.discover(init.io)
    else
        null;
    var latest_temperature: ?f32 = null;
    defer if (temperature_sensor) |*sensor| sensor.deinit();
    const power_discovery: power.Discovery = if (config.core_inlay)
        power.Sensor.discoverWithStatus(init.io)
    else
        .{};
    var power_sensor = power_discovery.sensor;
    defer if (power_sensor) |*sensor| sensor.deinit();
    var latest_power: ?f32 = null;
    var gpu_stats: ?gpu_module.Stats = null;
    var load_average: ?cpu.LoadAverage = null;
    var memory_stats: ?memory_module.Stats = null;
    var memory_activity: ?memory_module.PageActivity = null;
    var disk_sample: disk_module.Sample = .{};
    var pressure_sample: pressure_module.Sample = .{ .kind = if (@import("darwin.zig").enabled) .macos else .linux_psi };
    var network_sample: network_module.Sample = .{ .interface = config.configuredNetworkInterface() };
    var process_table: ProcessTable = .{};
    defer process_table.deinit(allocator);
    var process_selected_io: ?process_module.IoStats = null;

    var graphics = kitty_graphics.Context.init(allocator);
    defer graphics.deinit();
    graphics.setCap(config.mini_graph_cap);
    graphics.setFrameStrategy(if (terminal.insideMultiplexer(init.environ_map))
        .clear_before_replace
    else
        .replace_before_delete);

    var frame: std.Io.Writer.Allocating = .init(allocator);
    defer frame.deinit();
    var lower_left: std.Io.Writer.Allocating = .init(allocator);
    defer lower_left.deinit();
    var lower_right: std.Io.Writer.Allocating = .init(allocator);
    defer lower_right.deinit();

    var output_buffer: [4096]u8 = undefined;
    var output_writer = std.Io.File.stdout().writer(init.io, &output_buffer);
    const output = &output_writer.interface;

    var next_refresh: i96 = 0;
    var size = terminal.getSize();
    const graphics_available = switch (config.graph_renderer) {
        .braille => false,
        .auto => terminal.detectKittyGraphics(init.io, init.environ_map),
        .kitty => if (terminal.insideMultiplexer(init.environ_map))
            terminal.detectKittyGraphics(init.io, init.environ_map)
        else
            true,
    };
    configureGraphics(&graphics, size, graphics_available, init.io);
    try history.resize(allocator, render.cpuHistoryLength(size, config.cpu_graph));
    if (gpu_sampler != null) try gpu_history.resize(allocator, render.gpuHistoryLength(size));
    var usage: f32 = 0;
    var frequency_range: ?cpu.FrequencyRange = null;
    var core_usage: []const f32 = &.{};
    var cpu_visible = true;
    var gpu_visible = gpu_detected;
    var memory_visible = config.memory_panel;
    var disk_visible = config.disk_panel;
    var pressure_visible = config.pressure_panel;
    var network_visible = config.network_panel;
    var process_visible = config.process_panel;
    var key_decoder: terminal.KeyDecoder = .{};
    var redraw = true;
    var clear_screen = true;

    main_loop: while (!terminal.stopRequested()) {
        const now = std.Io.Clock.awake.now(init.io).nanoseconds;
        if (now >= next_refresh) {
            uptime_seconds = uptime_module.readSeconds(init.io) orelse uptime_seconds;
            if (battery_sensor) |*sensor| battery_reading = sensor.read(init.io);
            const sample = try sampler.update(init.io);
            usage = sample.total;
            frequency_range = sample.frequency;
            core_usage = sample.per_core;
            load_average = cpu.loadAverage(init.io);
            if (power_sensor) |*sensor| {
                const reading = sensor.read(init.io);
                latest_power = if (@import("darwin.zig").enabled) reading else reading orelse latest_power;
            }
            if (gpu_visible) {
                if (gpu_sampler) |*active| {
                    if (active.update(init.io)) |stats| {
                        gpu_stats = stats;
                        gpu_history.push(stats.usage);
                    }
                }
            }
            if (memory_visible) {
                memory_stats = memory_sampler.update(init.io, now, config.memory_page_activity);
                memory_activity = memory_sampler.activity();
            }
            if (disk_visible) {
                const previous_count = disk_sample.count;
                disk_sample = disk_sampler.update(init.io, now, config.configuredDiskMounts());
                if (disk_sample.count != previous_count) clear_screen = true;
            }
            if (pressure_visible) {
                pressure_sample = pressure_sampler.update(init.io, now);
            }
            if (network_visible) {
                network_sample = network_sampler.update(init.io, now, config.configuredNetworkInterface());
            }
            if (process_visible) {
                const processes = try process_sampler.update(
                    init.io,
                    uptime_seconds orelse 0,
                    sample.total_delta_ticks,
                    sample.per_core.len,
                    config.process_per_core,
                    config.process_sort,
                );
                const previous_selected_pid = process_table.selected_pid;
                try process_table.update(allocator, processes.entries);
                if (process_table.selected_pid != previous_selected_pid) {
                    process_detail_history.reset();
                    if (process_table.selected_pid != null)
                        seedProcessHistory(&process_detail_history, process_table.entries[process_table.selected_index]);
                } else if (process_table.selected_pid != null) {
                    process_detail_history.push(process_table.entries[process_table.selected_index].cpu);
                }
                process_selected_io = if (process_table.selected_pid) |pid| process_module.readIo(init.io, pid) else null;
            }
            history.push(sample.total);
            if (config.core_inlay) {
                const mini_history_length = miniHistoryLength(size, config);
                try core_history.resize(allocator, sample.per_core.len, mini_history_length);
                core_history.push(sample.per_core);
            }
            if (temperature_sensor) |*sensor| {
                const current_temperature = sensor.read(init.io) orelse latest_temperature;
                if (current_temperature) |value| {
                    latest_temperature = value;
                    if (config.inlay_heat_source == .temperature) {
                        const mini_history_length = miniHistoryLength(size, config);
                        const reset_history = temperature_history.values.items.len != mini_history_length;
                        try temperature_history.resize(allocator, mini_history_length);
                        if (reset_history) @memset(temperature_history.values.items, value);
                        temperature_history.push(value);
                    }
                }
            }
            if (cpu_visible or gpu_visible or memory_visible or disk_visible or pressure_visible or network_visible or process_visible) redraw = true;
            next_refresh = std.Io.Clock.awake.now(init.io).nanoseconds + refresh_ns;
        }

        const new_size = terminal.getSize();
        if (new_size.rows != size.rows or new_size.cols != size.cols or
            new_size.pixel_width != size.pixel_width or new_size.pixel_height != size.pixel_height)
        {
            size = new_size;
            configureGraphics(&graphics, size, graphics_available, init.io);
            try history.resize(allocator, render.cpuHistoryLength(size, config.cpu_graph));
            if (gpu_sampler != null) try gpu_history.resize(allocator, render.gpuHistoryLength(size));
            if (core_history.cores > 0) {
                const mini_history_length = miniHistoryLength(size, config);
                try core_history.resize(allocator, core_history.cores, mini_history_length);
                if (temperature_history.values.items.len > 0) {
                    try temperature_history.resize(allocator, mini_history_length);
                    if (latest_temperature) |value| @memset(temperature_history.values.items, value);
                }
            }
            redraw = true;
            clear_screen = true;
        }

        if (redraw) {
            frame.clearRetainingCapacity();
            try graphics.beginFrame(&frame.writer);
            if (clear_screen) try frame.writer.writeAll("\x1b[2J");
            const graph_renderer = if (graphics.enabled()) &graphics else null;
            const gpu_rows = gpuPanelHeight(size.rows, gpu_kind, gpu_visible);
            const non_gpu_size: terminal.Size = .{ .rows = size.rows -| gpu_rows, .cols = size.cols };
            const lower_rows = lowerPanelHeight(non_gpu_size, cpu_visible, memory_visible, disk_visible, pressure_visible, network_visible, process_visible, disk_sample.count, core_usage.len, config);
            const cpu_rows = non_gpu_size.rows -| lower_rows;
            try render.cpu(&frame.writer, .{
                .size = .{ .rows = cpu_rows, .cols = size.cols },
                .history = history.values.items,
                .history_head = history.head,
                .usage = usage,
                .visible = cpu_visible,
                .core_usage = core_usage,
                .core_history = core_history.values.items,
                .core_history_len = core_history.length,
                .core_history_head = core_history.head,
                .temperature_history = temperature_history.values.items,
                .temperature_history_head = temperature_history.head,
                .temperature_celsius = latest_temperature,
                .cpu_model = cpu_model,
                .frequency_range = frequency_range,
                .power_watts = latest_power,
                .power_permission_denied = power_discovery.permission_denied,
                .load_average = load_average,
                .battery = battery_reading,
                .uptime_seconds = uptime_seconds,
                .settings = &config,
                .graphics = graph_renderer,
            });
            try frame.writer.writeAll("\n");
            if (gpu_rows > 0) {
                try render.gpu(&frame.writer, .{
                    .size = .{ .rows = gpu_rows, .cols = size.cols },
                    .number = pane_numbers.gpu.?,
                    .kind = gpu_kind.?,
                    .name = if (gpu_sampler) |*active| active.name() else "GPU",
                    .history = gpu_history.values.items,
                    .history_head = gpu_history.head,
                    .stats = gpu_stats,
                    .visible = gpu_visible,
                    .settings = &config,
                    .graphics = graph_renderer,
                });
                try frame.writer.writeAll("\n");
            }
            const storage_visible = memory_visible or disk_visible or pressure_visible or network_visible;
            const storage_frame: StorageFrame = .{
                .memory_number = pane_numbers.memory,
                .disk_number = pane_numbers.disk,
                .pressure_number = pane_numbers.pressure,
                .network_number = pane_numbers.network,
                .memory_stats = memory_stats,
                .memory_activity = memory_activity,
                .disk_entries = disk_sample.mounted(),
                .pressure_sample = pressure_sample,
                .network_sample = network_sample,
                .memory_visible = memory_visible,
                .disk_visible = disk_visible,
                .pressure_visible = pressure_visible,
                .network_visible = network_visible,
                .settings = &config,
                .graphics = graph_renderer,
            };
            if (!process_visible) {
                try renderStorageColumn(&frame.writer, size.cols, lower_rows, storage_frame);
            } else {
                const storage_cols = if (storage_visible) size.cols / 2 else 0;
                if (storage_visible) {
                    lower_left.clearRetainingCapacity();
                    lower_right.clearRetainingCapacity();
                    try renderStorageColumn(&lower_left.writer, storage_cols, lower_rows, storage_frame);
                }
                try render.processes(if (storage_visible) &lower_right.writer else &frame.writer, .{
                    .size = .{ .rows = lower_rows, .cols = size.cols - storage_cols },
                    .number = pane_numbers.process,
                    .table = &process_table,
                    .selected_io = process_selected_io,
                    .selected_history = process_detail_history.values.items,
                    .selected_history_head = process_detail_history.head,
                    .memory_total = if (memory_stats) |stats| stats.total else null,
                    .visible = true,
                    .settings = &config,
                    .graphics = graph_renderer,
                });
                if (storage_visible)
                    try writeSideBySide(&frame.writer, lower_left.written(), lower_right.written(), storage_cols);
            }

            try graphics.endFrame(&frame.writer);
            try output.writeAll(frame.written());
            try output.flush();
            redraw = false;
            clear_screen = false;
        }

        var descriptors = [_]std.posix.pollfd{.{
            .fd = std.posix.STDIN_FILENO,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        const current = std.Io.Clock.awake.now(init.io).nanoseconds;
        const deadline = @min(next_refresh, key_decoder.escape_deadline orelse next_refresh);
        const timeout = nanosecondsToPollTimeout(@max(deadline - current, 0));
        const ready = std.posix.poll(&descriptors, timeout) catch 0;
        var keys: [128]u8 = undefined;
        const count = if (ready > 0 and (descriptors[0].revents & std.posix.POLL.IN) != 0)
            std.posix.read(std.posix.STDIN_FILENO, &keys) catch 0
        else
            0;
        var input: []const u8 = keys[0..count];
        const input_time = std.Io.Clock.awake.now(init.io).nanoseconds;
        while (key_decoder.next(&input, input_time)) |key| {
            switch (key) {
                .character => |byte| {
                    if (process_table.searching) {
                        try process_table.edit(allocator, byte);
                        redraw = true;
                        continue;
                    }
                    if (byte == 'q' or byte == 'Q') break :main_loop;
                    if (byte == '/' and process_visible) {
                        process_table.startSearch();
                        redraw = true;
                        continue;
                    }
                    if (byte < '1' or byte > '7') continue;
                    const number = byte - '0';
                    if (paneForNumber(number, gpu_detected)) |pane| switch (pane) {
                        .cpu => {
                            cpu_visible = !cpu_visible;
                            redraw = true;
                            clear_screen = true;
                        },
                        .gpu => {
                            gpu_visible = !gpu_visible;
                            if (gpu_visible) next_refresh = 0;
                            redraw = true;
                            clear_screen = true;
                        },
                        .memory => {
                            memory_visible = !memory_visible;
                            memory_sampler.resetPageActivity();
                            memory_activity = null;
                            if (memory_visible) next_refresh = 0;
                            redraw = true;
                            clear_screen = true;
                        },
                        .disk => {
                            disk_visible = !disk_visible;
                            if (disk_visible) next_refresh = 0;
                            redraw = true;
                            clear_screen = true;
                        },
                        .pressure => {
                            pressure_visible = !pressure_visible;
                            pressure_sampler.resetIntervals();
                            if (pressure_visible) next_refresh = 0;
                            redraw = true;
                            clear_screen = true;
                        },
                        .network => {
                            network_visible = !network_visible;
                            network_sampler.resetRates();
                            if (network_visible) next_refresh = 0;
                            redraw = true;
                            clear_screen = true;
                        },
                        .process => {
                            process_visible = !process_visible;
                            if (!process_visible) process_table.cancel();
                            if (process_visible) next_refresh = 0;
                            redraw = true;
                            clear_screen = true;
                        },
                    };
                },
                .escape => if (process_table.searching or process_table.cursor_pid != null) {
                    process_table.cancel();
                    redraw = true;
                },
                .backspace => if (process_table.searching) {
                    try process_table.edit(allocator, null);
                    redraw = true;
                },
                .up, .down => if (process_visible) {
                    process_table.move(key == .down);
                    redraw = true;
                },
                .left, .right => if (process_visible) {
                    config.process_sort = cycleProcessSort(config.process_sort, key == .right);
                    next_refresh = 0;
                    redraw = true;
                },
                .enter => if (process_visible and process_table.commit()) {
                    process_detail_history.reset();
                    seedProcessHistory(&process_detail_history, process_table.entries[process_table.selected_index]);
                    process_selected_io = process_module.readIo(init.io, process_table.selected_pid.?);
                    redraw = true;
                },
            }
        }
    }
}

fn cycleProcessSort(current: config_module.ProcessSort, forward: bool) config_module.ProcessSort {
    const modes = [_]config_module.ProcessSort{ .cpu_lazy, .memory, .pid, .name };
    const index: usize = switch (current) {
        .cpu_lazy, .cpu_direct => 0,
        .memory => 1,
        .pid => 2,
        .name => 3,
    };
    return modes[if (forward) (index + 1) % modes.len else (index + modes.len - 1) % modes.len];
}

fn seedProcessHistory(history: *History, entry: process_module.Entry) void {
    if (entry.history.len == 0) return;
    var offset: usize = 0;
    while (offset < entry.history.len) : (offset += 1) {
        history.push(entry.history[(entry.history_head + offset) % entry.history.len]);
    }
}

const StorageFrame = struct {
    memory_number: u8,
    disk_number: u8,
    pressure_number: u8,
    network_number: u8,
    memory_stats: ?memory_module.Stats,
    memory_activity: ?memory_module.PageActivity,
    disk_entries: []const disk_module.Entry,
    pressure_sample: pressure_module.Sample,
    network_sample: network_module.Sample,
    memory_visible: bool,
    disk_visible: bool,
    pressure_visible: bool,
    network_visible: bool,
    settings: *const config_module.Config,
    graphics: ?*kitty_graphics.Context,
};

const StorageHeights = struct { memory: usize, disk: usize, pressure: usize, network: usize };

fn renderStorageColumn(writer: anytype, width: usize, height: usize, frame: StorageFrame) !void {
    const heights = storagePanelHeights(
        height,
        frame.memory_visible,
        frame.disk_visible,
        frame.pressure_visible,
        frame.network_visible,
        frame.disk_entries.len,
        frame.settings.*,
    );
    var used: usize = 0;
    if (heights.memory >= 2) {
        try render.memory(writer, .{
            .size = .{ .rows = heights.memory, .cols = width },
            .number = frame.memory_number,
            .stats = frame.memory_stats,
            .page_activity = frame.memory_activity,
            .stack_page_activity = frame.memory_visible and frame.disk_visible,
            .visible = frame.memory_visible,
            .settings = frame.settings,
            .graphics = frame.graphics,
        });
        used += heights.memory;
    }
    if (heights.disk >= 2) {
        if (used > 0) try writer.writeAll("\n");
        try render.disk(writer, .{
            .size = .{ .rows = heights.disk, .cols = width },
            .number = frame.disk_number,
            .entries = frame.disk_entries,
            .visible = frame.disk_visible,
            .settings = frame.settings,
            .graphics = frame.graphics,
        });
        used += heights.disk;
    }
    if (heights.pressure >= 2) {
        if (used > 0) try writer.writeAll("\n");
        try render.pressure(writer, .{
            .size = .{ .rows = heights.pressure, .cols = width },
            .number = frame.pressure_number,
            .sample = frame.pressure_sample,
            .visible = frame.pressure_visible,
            .settings = frame.settings,
            .graphics = frame.graphics,
        });
        used += heights.pressure;
    }
    while (used + heights.network < height) : (used += 1) {
        if (used > 0) try writer.writeAll("\n");
        try writeSpaces(writer, width);
    }
    if (heights.network >= 2) {
        if (used > 0) try writer.writeAll("\n");
        try render.network(writer, .{
            .size = .{ .rows = heights.network, .cols = width },
            .number = frame.network_number,
            .sample = frame.network_sample,
            .visible = frame.network_visible,
            .settings = frame.settings,
            .graphics = frame.graphics,
        });
        used += heights.network;
    }
    while (used < height) : (used += 1) {
        if (used > 0) try writer.writeAll("\n");
        try writeSpaces(writer, width);
    }
}

fn lowerPanelHeight(
    size: terminal.Size,
    cpu_visible: bool,
    memory_visible: bool,
    disk_visible: bool,
    pressure_visible: bool,
    network_visible: bool,
    process_visible: bool,
    disk_count: usize,
    core_count: usize,
    settings: config_module.Config,
) usize {
    if (size.rows <= 6) return @min(size.rows, 2);
    if (!memory_visible and !disk_visible and !pressure_visible and !network_visible and !process_visible) return 2;
    if (!cpu_visible) return size.rows - 2;

    const storage_height = storagePreferredHeight(memory_visible, disk_visible, pressure_visible, network_visible, disk_count, settings);
    const process_height = if (process_visible) render.processPreferredHeight() else 2;
    const preferred_lower = @max(storage_height, process_height);
    const preferred_cpu_rows = preferredCpuRows(size.rows, core_count, settings.cpu_compact);
    const min_lower_rows: usize = 2;
    const max_lower_rows = size.rows - 4;

    const requested = switch (settings.layout_primary) {
        .process => if (process_visible)
            lowerPrimaryHeight(size.rows, preferred_cpu_rows, preferred_lower)
        else
            cpuPrimaryLowerHeight(size.rows, preferred_cpu_rows, preferred_lower),
        .memory => if (memory_visible)
            lowerPrimaryHeight(size.rows, preferred_cpu_rows, preferred_lower)
        else
            cpuPrimaryLowerHeight(size.rows, preferred_cpu_rows, preferred_lower),
        .disk => if (disk_visible)
            lowerPrimaryHeight(size.rows, preferred_cpu_rows, preferred_lower)
        else
            cpuPrimaryLowerHeight(size.rows, preferred_cpu_rows, preferred_lower),
        .pressure => if (pressure_visible)
            lowerPrimaryHeight(size.rows, preferred_cpu_rows, preferred_lower)
        else
            cpuPrimaryLowerHeight(size.rows, preferred_cpu_rows, preferred_lower),
        .network => if (network_visible)
            lowerPrimaryHeight(size.rows, preferred_cpu_rows, preferred_lower)
        else
            cpuPrimaryLowerHeight(size.rows, preferred_cpu_rows, preferred_lower),
        .cpu => cpuPrimaryLowerHeight(size.rows, preferred_cpu_rows, preferred_lower),
        .balanced => size.rows / 2,
    };
    return std.math.clamp(requested, min_lower_rows, max_lower_rows);
}

fn preferredCpuRows(available_rows: usize, core_count: usize, compact: bool) usize {
    const full_rows: usize = 22;
    const compact_threshold: usize = 64;
    const compact_minimum: usize = 10;
    const core_panel_overhead: usize = 6;

    if (!compact or available_rows >= compact_threshold) return full_rows;
    const two_column_rows = core_count / 2 + core_count % 2 + core_panel_overhead;
    const scaled_rows = available_rows / 4 + 2;
    return @min(full_rows, @max(compact_minimum, @max(two_column_rows, scaled_rows)));
}

fn storagePreferredHeight(memory_visible: bool, disk_visible: bool, pressure_visible: bool, network_visible: bool, disk_count: usize, settings: config_module.Config) usize {
    const stacked = disk_visible or pressure_visible or network_visible;
    const memory_height = if (!memory_visible)
        2
    else if (stacked)
        6
    else
        render.memoryPreferredHeight(settings);
    const disk_height = if (disk_visible) render.diskPreferredHeight(disk_count, settings) else 2;
    const pressure_height = if (pressure_visible) render.pressurePreferredHeight() else 2;
    const network_height = if (!network_visible)
        2
    else if (memory_visible or disk_visible or pressure_visible)
        render.networkMinimumHeight()
    else
        render.networkPreferredHeight();
    return memory_height + disk_height + pressure_height + network_height;
}

fn sharedMemoryPreferredHeight(settings: config_module.Config) usize {
    if (settings.memory_graph == .vertical) return 12;
    if (settings.memory_page_activity)
        return if (settings.memory_show_swap) 12 else 10;
    return if (settings.memory_show_swap) 8 else 7;
}

fn storagePanelHeights(
    available: usize,
    memory_visible: bool,
    disk_visible: bool,
    pressure_visible: bool,
    network_visible: bool,
    disk_count: usize,
    settings: config_module.Config,
) StorageHeights {
    if (available < 8) {
        const memory_rows = @min(available, 2);
        const disk_rows = @min(available - memory_rows, 2);
        const pressure_rows = @min(available - memory_rows - disk_rows, 2);
        return .{
            .memory = memory_rows,
            .disk = disk_rows,
            .pressure = pressure_rows,
            .network = available - memory_rows - disk_rows - pressure_rows,
        };
    }
    const stacked = disk_visible or pressure_visible or network_visible;
    const preferred_memory = if (!memory_visible)
        2
    else if (stacked)
        sharedMemoryPreferredHeight(settings)
    else
        render.memoryPreferredHeight(settings);
    const preferred_disk = if (disk_visible) render.diskPreferredHeight(disk_count, settings) else 2;
    const preferred_pressure = if (pressure_visible) render.pressurePreferredHeight() else 2;
    const minimum_memory: usize = if (memory_visible) 6 else 2;
    const minimum_disk: usize = if (disk_visible) 4 else 2;
    const minimum_pressure: usize = if (pressure_visible) render.pressureMinimumHeight() else 2;
    const minimum_network: usize = if (network_visible) render.networkMinimumHeight() else 2;
    const minimum_total = minimum_memory + minimum_disk + minimum_pressure + minimum_network;

    var result: StorageHeights = .{ .memory = 2, .disk = 2, .pressure = 2, .network = 2 };
    if (available < minimum_total) {
        var extra = available - 8;
        if (network_visible) {
            const add = @min(extra, minimum_network - 2);
            result.network += add;
            extra -= add;
        }
        if (pressure_visible) {
            const add = @min(extra, minimum_pressure - 2);
            result.pressure += add;
            extra -= add;
        }
        if (memory_visible) {
            const add = @min(extra, minimum_memory - 2);
            result.memory += add;
            extra -= add;
        }
        if (disk_visible) {
            const add = @min(extra, minimum_disk - 2);
            result.disk += add;
            extra -= add;
        }
        result.network += extra;
        return result;
    }

    result = .{ .memory = minimum_memory, .disk = minimum_disk, .pressure = minimum_pressure, .network = minimum_network };
    var extra = available - minimum_total;
    const disk_add = @min(extra, preferred_disk - minimum_disk);
    result.disk += disk_add;
    extra -= disk_add;
    const pressure_growth = preferred_pressure - minimum_pressure;
    const pressure_add: usize = if (extra >= pressure_growth)
        pressure_growth
    else if (pressure_visible and extra >= 2)
        2
    else
        0;
    result.pressure += pressure_add;
    extra -= pressure_add;
    const memory_add = @min(extra, preferred_memory - minimum_memory);
    result.memory += memory_add;
    extra -= memory_add;
    if (network_visible) result.network += extra;
    return result;
}

fn cpuPrimaryLowerHeight(rows: usize, preferred_cpu: usize, preferred_lower: usize) usize {
    if (rows >= preferred_cpu + preferred_lower) return preferred_lower;
    return rows -| preferred_cpu;
}

fn lowerPrimaryHeight(rows: usize, preferred_cpu: usize, preferred_lower: usize) usize {
    if (rows >= preferred_cpu + preferred_lower) return rows - preferred_cpu;
    return preferred_lower;
}

fn paneNumbers(gpu_detected: bool) PaneNumbers {
    return if (gpu_detected)
        .{ .gpu = 2, .memory = 3, .disk = 4, .pressure = 5, .network = 6, .process = 7 }
    else
        .{ .gpu = null, .memory = 2, .disk = 3, .pressure = 4, .network = 5, .process = 6 };
}

fn paneForNumber(number: u8, gpu_detected: bool) ?Pane {
    return switch (number) {
        1 => .cpu,
        2 => if (gpu_detected) .gpu else .memory,
        3 => if (gpu_detected) .memory else .disk,
        4 => if (gpu_detected) .disk else .pressure,
        5 => if (gpu_detected) .pressure else .network,
        6 => if (gpu_detected) .network else .process,
        7 => if (gpu_detected) .process else null,
        else => null,
    };
}

fn gpuPanelHeight(rows: usize, kind: ?gpu_module.Kind, visible: bool) usize {
    if (kind == null) return 0;
    if (!visible) return 2;
    return @min(render.gpuPreferredHeight(kind.?), @max(@as(usize, 2), rows / 4));
}

fn writePanelWithDeadZone(writer: anytype, panel: []const u8, width: usize, panel_rows: usize, total_rows: usize) !void {
    try writer.writeAll(panel);
    var row = panel_rows;
    while (row < total_rows) : (row += 1) {
        try writer.writeAll("\n");
        try writeSpaces(writer, width);
    }
}

fn writeSideBySide(writer: anytype, left: []const u8, right: []const u8, left_width: usize) !void {
    var left_lines = std.mem.splitScalar(u8, left, '\n');
    var right_lines = std.mem.splitScalar(u8, right, '\n');
    var first = true;
    while (true) {
        const left_line = left_lines.next();
        const right_line = right_lines.next();
        if (left_line == null and right_line == null) break;
        if (!first) try writer.writeAll("\n");
        if (left_line) |line|
            try writer.writeAll(line)
        else if (right_line != null)
            try writeSpaces(writer, left_width);
        if (right_line) |line| try writer.writeAll(line);
        first = false;
    }
}

fn writeSpaces(writer: anytype, count: usize) !void {
    const spaces = "                                                                ";
    var remaining = count;
    while (remaining > 0) {
        const length = @min(remaining, spaces.len);
        try writer.writeAll(spaces[0..length]);
        remaining -= length;
    }
}

fn miniHistoryLength(size: terminal.Size, settings: config_module.Config) usize {
    const capped_columns: usize = @min(size.cols, 512);
    const visible_samples = capped_columns * mini_graph.samples_per_cell;
    return @max(settings.inlay_line_w * mini_graph.samples_per_cell, visible_samples);
}

fn configureGraphics(
    graphics: *kitty_graphics.Context,
    size: terminal.Size,
    available: bool,
    io: std.Io,
) void {
    const terminal_cell = if (available) terminal.detectCellSize(io, size) else null;
    graphics.setCellSize(if (terminal_cell) |cell|
        .{ .width = cell.width, .height = cell.height }
    else
        null);
}

test "sensor collector regression tests are included" {
    std.testing.refAllDecls(temperature);
    std.testing.refAllDecls(power);
}

test "Darwin collector arithmetic and argument parser tests are included" {
    _ = @import("darwin.zig").processCpu(0, 0, 0, 1, true);
    _ = @import("darwin.zig").processArguments("");
    _ = @import("darwin.zig").machNanoseconds(0, 1, 1);
    _ = @import("macos_iokit.zig").batteryReading(50, 100, false, false, null);
}

test "macOS native collector tests are included" {
    _ = @import("macos_tests.zig");
}

test "mini history retains two samples per terminal cell" {
    try std.testing.expectEqual(@as(usize, 280), miniHistoryLength(.{ .rows = 50, .cols = 140 }, .{}));
    try std.testing.expectEqual(@as(usize, 1024), miniHistoryLength(.{ .rows = 50, .cols = 800 }, .{}));
}

fn nanosecondsToPollTimeout(value: i96) i32 {
    const milliseconds = @divTrunc(value + std.time.ns_per_ms - 1, std.time.ns_per_ms);
    return @intCast(@min(milliseconds, std.math.maxInt(i32)));
}

test "primary layout assigns surplus height" {
    const size: terminal.Size = .{ .rows = 80, .cols = 160 };
    var settings: config_module.Config = .{};

    try std.testing.expectEqual(@as(usize, 58), lowerPanelHeight(size, true, true, true, true, true, true, 3, 32, settings));
    settings.layout_primary = .cpu;
    try std.testing.expectEqual(@as(usize, 34), lowerPanelHeight(size, true, true, true, true, true, true, 3, 32, settings));
    settings.layout_primary = .memory;
    try std.testing.expectEqual(@as(usize, 58), lowerPanelHeight(size, true, true, true, true, true, true, 3, 32, settings));
    settings.layout_primary = .pressure;
    try std.testing.expectEqual(@as(usize, 58), lowerPanelHeight(size, true, true, true, true, true, true, 3, 32, settings));
    settings.layout_primary = .balanced;
    try std.testing.expectEqual(@as(usize, 40), lowerPanelHeight(size, true, true, true, true, true, true, 3, 32, settings));
}

test "hidden primary pane falls back to the CPU layout" {
    const size: terminal.Size = .{ .rows = 80, .cols = 160 };
    var settings: config_module.Config = .{};
    try std.testing.expectEqual(@as(usize, 34), lowerPanelHeight(size, true, true, true, true, true, false, 3, 32, settings));

    settings.layout_primary = .memory;
    try std.testing.expectEqual(@as(usize, 30), lowerPanelHeight(size, true, false, true, true, true, true, 3, 32, settings));
}

test "storage column gives compact panes their natural heights" {
    var settings: config_module.Config = .{};
    var heights = storagePanelHeights(58, true, true, true, true, 3, settings);
    try std.testing.expectEqual(@as(usize, 12), heights.memory);
    try std.testing.expectEqual(@as(usize, 11), heights.disk);
    try std.testing.expectEqual(@as(usize, 11), heights.pressure);
    try std.testing.expectEqual(@as(usize, 24), heights.network);

    heights = storagePanelHeights(20, true, true, true, true, 3, settings);
    try std.testing.expectEqual(@as(usize, 6), heights.memory);
    try std.testing.expectEqual(@as(usize, 3), heights.disk);
    try std.testing.expectEqual(@as(usize, 5), heights.pressure);
    try std.testing.expectEqual(@as(usize, 6), heights.network);

    heights = storagePanelHeights(32, true, true, true, true, 3, settings);
    try std.testing.expectEqual(@as(usize, 8), heights.memory);
    try std.testing.expectEqual(@as(usize, 11), heights.disk);
    try std.testing.expectEqual(@as(usize, 7), heights.pressure);
    try std.testing.expectEqual(@as(usize, 6), heights.network);

    settings.disk_show_free = true;
    heights = storagePanelHeights(58, true, true, true, true, 3, settings);
    try std.testing.expectEqual(@as(usize, 12), heights.memory);
    try std.testing.expectEqual(@as(usize, 14), heights.disk);
    try std.testing.expectEqual(@as(usize, 11), heights.pressure);
    try std.testing.expectEqual(@as(usize, 21), heights.network);
    settings.disk_show_free = false;

    heights = storagePanelHeights(58, true, false, false, false, 3, settings);
    try std.testing.expectEqual(@as(usize, 19), heights.memory);
    try std.testing.expectEqual(@as(usize, 2), heights.disk);
    try std.testing.expectEqual(@as(usize, 2), heights.pressure);
    try std.testing.expectEqual(@as(usize, 2), heights.network);

    settings.memory_show_swap = false;
    try std.testing.expectEqual(@as(usize, 10), sharedMemoryPreferredHeight(settings));
    settings.memory_page_activity = false;
    try std.testing.expectEqual(@as(usize, 7), sharedMemoryPreferredHeight(settings));
    settings.memory_graph = .vertical;
    try std.testing.expectEqual(@as(usize, 12), sharedMemoryPreferredHeight(settings));
}

test "GPU panel reserves no rows when discovery is unavailable" {
    try std.testing.expectEqual(@as(usize, 0), gpuPanelHeight(80, null, false));
    try std.testing.expectEqual(@as(usize, 2), gpuPanelHeight(80, .nvidia, false));
    try std.testing.expectEqual(render.gpuPreferredHeight(.nvidia), gpuPanelHeight(80, .nvidia, true));
    try std.testing.expectEqual(render.gpuPreferredHeight(.intel_xe), gpuPanelHeight(80, .intel_xe, true));
    try std.testing.expectEqual(@as(usize, 5), gpuPanelHeight(20, .nvidia, true));
}

test "compact Intel GPU shares reclaimed height with CPU and lower panes" {
    const rows: usize = 64;

    const intel_rows = gpuPanelHeight(rows, .intel_xe, true);
    const intel_size: terminal.Size = .{ .rows = rows - intel_rows, .cols = 160 };
    const intel_lower = lowerPanelHeight(intel_size, true, true, true, true, true, true, 3, 8, .{});
    try std.testing.expectEqual(@as(usize, 7), intel_rows);
    try std.testing.expectEqual(@as(usize, 16), intel_size.rows - intel_lower);
    try std.testing.expectEqual(@as(usize, 41), intel_lower);

    const storage = storagePanelHeights(intel_lower, true, true, true, true, 3, .{});
    try std.testing.expect(storage.memory >= sharedMemoryPreferredHeight(.{}));

    const workstation_size: terminal.Size = .{ .rows = 71, .cols = 160 };
    const workstation_lower = lowerPanelHeight(workstation_size, true, true, true, true, true, true, 3, 32, .{});
    try std.testing.expectEqual(@as(usize, 22), workstation_size.rows - workstation_lower);
}

test "visible GPU and lower panes stay within a compact laptop height" {
    const rows: usize = 48;
    const gpu_rows = gpuPanelHeight(rows, .intel_xe, true);
    const non_gpu_size: terminal.Size = .{ .rows = rows - gpu_rows, .cols = 160 };
    const lower_rows = lowerPanelHeight(non_gpu_size, true, true, true, true, true, true, 3, 8, .{});
    const cpu_rows = non_gpu_size.rows - lower_rows;
    try std.testing.expectEqual(rows, cpu_rows + gpu_rows + lower_rows);
    try std.testing.expect(cpu_rows >= 4);

    const storage = storagePanelHeights(lower_rows, true, true, true, true, 3, .{});
    try std.testing.expectEqual(lower_rows, storage.memory + storage.disk + storage.pressure + storage.network);
}

test "compact CPU height balances laptop and lower panes" {
    const size: terminal.Size = .{ .rows = 55, .cols = 160 };
    var settings: config_module.Config = .{};

    const lower_rows = lowerPanelHeight(size, true, true, true, false, true, true, 3, 8, settings);
    try std.testing.expectEqual(@as(usize, 40), lower_rows);
    try std.testing.expectEqual(@as(usize, 15), size.rows - lower_rows);
    try std.testing.expectEqual(@as(usize, 16), preferredCpuRows(57, 8, true));
    try std.testing.expectEqual(@as(usize, 22), preferredCpuRows(size.rows, 32, true));
    try std.testing.expectEqual(@as(usize, 22), preferredCpuRows(64, 8, true));
    const storage = storagePanelHeights(lower_rows, true, true, false, true, 3, settings);
    try std.testing.expect(storage.memory >= sharedMemoryPreferredHeight(settings));

    settings.cpu_compact = false;
    const rollback_lower = lowerPanelHeight(size, true, true, true, false, true, true, 3, 8, settings);
    try std.testing.expectEqual(@as(usize, 33), rollback_lower);
    try std.testing.expectEqual(@as(usize, 22), size.rows - rollback_lower);
}

test "pane numbers close gaps when no GPU is detected" {
    const with_gpu = paneNumbers(true);
    try std.testing.expectEqual(@as(?u8, 2), with_gpu.gpu);
    try std.testing.expectEqual(@as(u8, 3), with_gpu.memory);
    try std.testing.expectEqual(@as(u8, 4), with_gpu.disk);
    try std.testing.expectEqual(@as(u8, 5), with_gpu.pressure);
    try std.testing.expectEqual(@as(u8, 6), with_gpu.network);
    try std.testing.expectEqual(@as(u8, 7), with_gpu.process);
    try std.testing.expectEqual(Pane.gpu, paneForNumber(2, true).?);
    try std.testing.expectEqual(Pane.disk, paneForNumber(4, true).?);
    try std.testing.expectEqual(Pane.pressure, paneForNumber(5, true).?);
    try std.testing.expectEqual(Pane.network, paneForNumber(6, true).?);
    try std.testing.expectEqual(Pane.process, paneForNumber(7, true).?);

    const without_gpu = paneNumbers(false);
    try std.testing.expectEqual(@as(?u8, null), without_gpu.gpu);
    try std.testing.expectEqual(@as(u8, 2), without_gpu.memory);
    try std.testing.expectEqual(@as(u8, 3), without_gpu.disk);
    try std.testing.expectEqual(@as(u8, 4), without_gpu.pressure);
    try std.testing.expectEqual(@as(u8, 5), without_gpu.network);
    try std.testing.expectEqual(@as(u8, 6), without_gpu.process);
    try std.testing.expectEqual(Pane.memory, paneForNumber(2, false).?);
    try std.testing.expectEqual(Pane.disk, paneForNumber(3, false).?);
    try std.testing.expectEqual(Pane.pressure, paneForNumber(4, false).?);
    try std.testing.expectEqual(Pane.network, paneForNumber(5, false).?);
    try std.testing.expectEqual(Pane.process, paneForNumber(6, false).?);
    try std.testing.expectEqual(@as(?Pane, null), paneForNumber(7, false));
}

test "short left pane keeps the right pane aligned" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try writeSideBySide(&output.writer, "aa\nbb", "11\n22\n33", 2);
    try std.testing.expectEqualStrings("aa11\nbb22\n  33", output.written());

    output.clearRetainingCapacity();
    try writePanelWithDeadZone(&output.writer, "aa", 2, 1, 3);
    try std.testing.expectEqualStrings("aa\n  \n  ", output.written());
}

test "process sort arrows cycle and wrap four display modes" {
    try std.testing.expectEqual(config_module.ProcessSort.memory, cycleProcessSort(.cpu_lazy, true));
    try std.testing.expectEqual(config_module.ProcessSort.pid, cycleProcessSort(.memory, true));
    try std.testing.expectEqual(config_module.ProcessSort.name, cycleProcessSort(.pid, true));
    try std.testing.expectEqual(config_module.ProcessSort.cpu_lazy, cycleProcessSort(.name, true));
    try std.testing.expectEqual(config_module.ProcessSort.name, cycleProcessSort(.cpu_lazy, false));
    try std.testing.expectEqual(config_module.ProcessSort.memory, cycleProcessSort(.cpu_direct, true));
}
