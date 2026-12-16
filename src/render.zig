const std = @import("std");
const battery_module = @import("battery.zig");
const config = @import("config.zig");
const cpu_module = @import("cpu.zig");
const disk_module = @import("disk.zig");
const graph = @import("graph.zig");
const gpu_module = @import("gpu.zig");
const kitty_graphics = @import("kitty_graphics.zig");
const memory_module = @import("memory.zig");
const mini_graph = @import("mini_graph.zig");
const network_module = @import("network.zig");
const pressure_module = @import("pressure.zig");
const process_module = @import("process.zig");
const ProcessTable = @import("process_table.zig");
const terminal = @import("terminal.zig");

const blocks = [_][]const u8{ " ", "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" };
const horizontal_blocks = [_][]const u8{ "", "▏", "▎", "▍", "▌", "▋", "▊", "▉" };
const tiny_message = "terminal too tiny";
const min_aggregate_width = 12;
const min_line_width = 4;
const min_bar_outer_width = 19;
const lower_gauge_max_inset = 2;
const disk_card_label_width = 8;
const disk_card_bar_width = 24;
const pressure_card_label_width = 4;
const pressure_card_bar_width = 22;
const page_rate_width = 8;
const process_detail_rows = 9;
const memory_compact_label_width = 11;
const memory_compact_value_width = 7;
const battery_segment_count = 10;
const battery_percent_indicator_width = " BAT ".len + 5;
const battery_bar_indicator_width = battery_percent_indicator_width + battery_segment_count + 1;

const Rgb = config.Color;
const ColorRamp = struct { start: Rgb, middle: Rgb, end: Rgb };
const ColorBands = struct { colors: [5]Rgb, count: u8 };
const MemoryMeter = struct {
    label: []const u8,
    bytes: u64,
    amount: f32,
    compressed: f32 = 0,
    color: Rgb,
};

pub const CpuFrame = struct {
    size: terminal.Size,
    history: []const f32,
    history_head: usize,
    usage: f32,
    visible: bool,
    core_usage: []const f32,
    core_history: []const f32,
    core_history_len: usize,
    core_history_head: usize,
    temperature_history: []const f32,
    temperature_history_head: usize,
    temperature_celsius: ?f32,
    cpu_model: []const u8,
    frequency_range: ?cpu_module.FrequencyRange,
    power_watts: ?f32,
    power_permission_denied: bool = false,
    load_average: ?cpu_module.LoadAverage,
    battery: ?battery_module.Reading = null,
    uptime_seconds: ?u64 = null,
    settings: *const config.Config,
    graphics: ?*kitty_graphics.Context = null,
};

pub const MemoryFrame = struct {
    size: terminal.Size,
    number: u8 = 2,
    stats: ?memory_module.Stats,
    page_activity: ?memory_module.PageActivity,
    stack_page_activity: bool = false,
    visible: bool,
    settings: *const config.Config,
    graphics: ?*kitty_graphics.Context = null,
};

pub const DiskFrame = struct {
    size: terminal.Size,
    number: u8 = 3,
    entries: []const disk_module.Entry,
    visible: bool,
    settings: *const config.Config,
    graphics: ?*kitty_graphics.Context = null,
};

pub const PressureFrame = struct {
    size: terminal.Size,
    number: u8 = 4,
    sample: pressure_module.Sample,
    visible: bool,
    settings: *const config.Config,
    graphics: ?*kitty_graphics.Context = null,
};

pub const NetworkFrame = struct {
    size: terminal.Size,
    number: u8 = 5,
    sample: network_module.Sample,
    visible: bool,
    settings: *const config.Config,
    graphics: ?*kitty_graphics.Context = null,
};

pub const GpuFrame = struct {
    size: terminal.Size,
    number: u8 = 2,
    kind: gpu_module.Kind = .nvidia,
    name: []const u8,
    history: []const f32,
    history_head: usize,
    stats: ?gpu_module.Stats,
    visible: bool = true,
    settings: *const config.Config,
    graphics: ?*kitty_graphics.Context = null,
};

pub const ProcessFrame = struct {
    size: terminal.Size,
    number: u8 = 6,
    table: *const ProcessTable,
    selected_io: ?process_module.IoStats,
    selected_history: []const f32,
    selected_history_head: usize,
    memory_total: ?u64,
    visible: bool,
    settings: *const config.Config,
    graphics: ?*kitty_graphics.Context = null,
};

const CoreLayout = struct {
    visible: bool = false,
    tiny: bool = false,
    left: usize = 0,
    top: usize = 0,
    outer_width: usize = 0,
    outer_height: usize = 0,
    rows_per_column: usize = 0,
    columns: usize = 0,
    label_width: usize = 0,
    line_width: usize = 0,
    cell_width: usize = 0,
    left_padding: usize = 0,
};

const ProcessLayout = struct {
    tiny: bool = false,
    pid: usize = 0,
    program: usize = 0,
    command: usize = 0,
    user: usize = 0,
    memory: usize = 0,
    graph: usize = 0,
    cpu: usize = 0,
    columns: usize = 0,
};

pub fn cpu(writer: anytype, frame: CpuFrame) !void {
    const cols = @max(frame.size.cols, 10);
    const rows = @max(frame.size.rows, 4);
    const inner_width = cols - 2;
    const graph_height = rows - 2;
    const core_layout = makeCoreLayout(frame, inner_width, graph_height);

    var status_buffer: [24]u8 = undefined;
    const status = if (frame.visible)
        try std.fmt.bufPrint(&status_buffer, " {d:.1}% ", .{frame.usage * 100.0})
    else
        " off ";
    const label = "1 cpu";
    const colors = frame.settings.colors;

    var uptime_buffer: [48]u8 = undefined;
    const uptime_text = if (frame.uptime_seconds) |seconds|
        try formatUptimeIndicator(&uptime_buffer, seconds)
    else
        "";

    try writer.writeAll("\x1b[H");
    try drawCpuTopBorder(
        writer,
        inner_width,
        label,
        status,
        frame.battery,
        frame.settings.battery_bar,
        frame.settings.battery_critical_percent,
        frame.settings.battery_color_steps,
        frame.settings.battery_bar_gradient,
        uptime_text,
        colors,
    );

    if (!frame.visible) {
        try drawBottomBorder(writer, inner_width, colors.border);
        return;
    }

    const aggregate_width = if (core_layout.visible) core_layout.left else inner_width;
    var row: usize = 0;
    while (row < graph_height) : (row += 1) {
        try setRgb(writer, colors.border);
        try writer.writeAll("│");
        try setRgb(writer, colors.graph);
        try drawAggregateRow(writer, frame, graph_height, row, aggregate_width);

        if (core_layout.visible) {
            if (row >= core_layout.top and row < core_layout.top + core_layout.outer_height) {
                try drawCorePanelRow(writer, frame, core_layout, row - core_layout.top);
            } else {
                try writeSpaces(writer, core_layout.outer_width);
            }
        }

        try setRgb(writer, colors.border);
        try writer.writeAll("│\n");
    }

    try drawBottomBorder(writer, inner_width, colors.border);
}

const CpuHeaderLayout = struct {
    show_status: bool,
    battery_start: ?usize,
    uptime_start: ?usize,
};

fn cpuHeaderLayout(
    width: usize,
    label_len: usize,
    status_len: usize,
    battery_len: usize,
    uptime_len: usize,
) CpuHeaderLayout {
    const uptime_start: ?usize = if (uptime_len > 0 and label_len + 1 + uptime_len <= width)
        width - uptime_len
    else
        null;

    var battery_start: ?usize = null;
    if (battery_len > 0 and battery_len <= width) {
        const candidate = (width - battery_len) / 2;
        const battery_end = candidate + battery_len;
        const fits_right = if (uptime_start) |start| battery_end < start else battery_end <= width;
        if (candidate > label_len and fits_right) battery_start = candidate;
    }

    const next_start = battery_start orelse uptime_start orelse width;
    const show_status = if (battery_start != null or uptime_start != null)
        label_len + status_len < next_start
    else
        label_len + status_len <= width;
    return .{
        .show_status = show_status,
        .battery_start = battery_start,
        .uptime_start = uptime_start,
    };
}

fn drawCpuTopBorder(
    writer: anytype,
    width: usize,
    label: []const u8,
    status: []const u8,
    battery: ?battery_module.Reading,
    show_battery_bar: bool,
    battery_critical_percent: u8,
    battery_color_steps: u8,
    battery_bar_gradient: bool,
    uptime_text: []const u8,
    colors: config.Colors,
) !void {
    var time_buffer: [48]u8 = undefined;
    const battery_time = if (battery) |reading|
        if (reading.status == .discharging)
            if (reading.seconds_to_empty) |seconds| try formatBatteryTime(&time_buffer, seconds) else ""
        else
            ""
    else
        "";
    const base_battery_width = if (battery) |reading| batteryIndicatorWidth(reading, show_battery_bar, 0) else 0;
    var show_battery_time = battery_time.len > 0;
    var battery_width = base_battery_width + battery_time.len;
    var layout = cpuHeaderLayout(width, label.len, status.len, battery_width, uptime_text.len);
    if (show_battery_time and layout.battery_start == null) {
        show_battery_time = false;
        battery_width = base_battery_width;
        layout = cpuHeaderLayout(width, label.len, status.len, battery_width, uptime_text.len);
    }
    try setRgb(writer, colors.border);
    try writer.writeAll("╭");

    const shown_label = label[0..@min(label.len, width)];
    try setRgb(writer, colors.title);
    try writer.writeAll(shown_label);
    var column = shown_label.len;

    if (layout.show_status and column + status.len <= width) {
        try setRgb(writer, colors.text);
        try writer.writeAll(status);
        column += status.len;
    }
    if (layout.battery_start) |start| {
        try writeBorderDashes(writer, start - column, colors.border);
        try drawBatteryIndicator(
            writer,
            battery.?,
            show_battery_bar,
            battery_critical_percent,
            battery_color_steps,
            battery_bar_gradient,
            if (show_battery_time) battery_time else "",
            colors,
        );
        column = start + battery_width;
    }
    if (layout.uptime_start) |start| {
        try writeBorderDashes(writer, start - column, colors.border);
        try setRgb(writer, colors.text);
        try writer.writeAll(uptime_text);
        column = start + uptime_text.len;
    }
    try writeBorderDashes(writer, width - column, colors.border);
    try writer.writeAll("╮\n");
}

fn writeBorderDashes(writer: anytype, count: usize, color: Rgb) !void {
    try setRgb(writer, color);
    for (0..count) |_| try writer.writeAll("─");
}

const BatteryStatusIndicator = struct {
    icon: []const u8,
    label: []const u8,
    width: usize,
};

fn batteryStatusIndicator(status: battery_module.Status) BatteryStatusIndicator {
    return switch (status) {
        .discharging => .{ .icon = "󰁹", .label = "DIS", .width = 5 },
        .charging => .{ .icon = "", .label = "CHG", .width = 5 },
        .full, .not_charging => .{ .icon = "", .label = "AC", .width = 4 },
        .unknown => .{ .icon = "?", .label = "UNK", .width = 5 },
    };
}

fn batteryIndicatorWidth(reading: battery_module.Reading, show_bar: bool, time_width: usize) usize {
    const base = if (show_bar) battery_bar_indicator_width else battery_percent_indicator_width;
    return base + batteryStatusIndicator(reading.status).width + 1 + time_width;
}

fn drawBatteryIndicator(
    writer: anytype,
    reading: battery_module.Reading,
    show_bar: bool,
    critical_percent: u8,
    color_steps: u8,
    persistent_gradient: bool,
    battery_time: []const u8,
    colors: config.Colors,
) !void {
    try setRgb(writer, colors.text);
    try writer.writeAll(" BAT ");

    const status = batteryStatusIndicator(reading.status);
    try setRgb(writer, batteryStatusColor(reading, critical_percent, colors));
    try writer.writeAll(status.icon);
    try writer.writeAll(" ");
    try writer.writeAll(status.label);
    try setRgb(writer, colors.text);
    try writer.writeAll(" ");

    if (show_bar) {
        const filled = batteryFilledSegments(reading.percent);
        try drawBatteryBar(writer, reading.percent, filled, colors, color_steps, persistent_gradient);
        try setRgb(writer, colors.text);
        try writer.writeAll(" ");
    }
    if (reading.percent < 100) try writer.writeAll(" ");
    if (reading.percent < 10) try writer.writeAll(" ");
    try writer.print("{d}% ", .{reading.percent});
    try writer.writeAll(battery_time);
}

fn batteryFilledSegments(percent: u8) usize {
    if (percent == 0) return 0;
    return @min(battery_segment_count, (@as(usize, percent) * battery_segment_count + 99) / 100);
}

fn batteryLevelColor(percent: u8, colors: config.Colors, color_steps: u8) Rgb {
    const charge = @as(f32, @floatFromInt(@min(percent, 100))) / 100;
    return bandColor(1 - charge, batteryColorBands(colors, color_steps));
}

fn drawBatteryBar(
    writer: anytype,
    percent: u8,
    filled: usize,
    colors: config.Colors,
    color_steps: u8,
    persistent_gradient: bool,
) !void {
    if (!persistent_gradient) {
        try setRgb(writer, batteryLevelColor(percent, colors, color_steps));
        for (0..filled) |_| try writer.writeAll("■");
    } else {
        var previous_color: ?Rgb = null;
        var column: usize = 0;
        while (column < filled) : (column += 1) {
            try setRgbIfChanged(writer, gradientCellColor(column, battery_segment_count, usageRamp(colors), true), &previous_color);
            try writer.writeAll("■");
        }
    }
    try setRgb(writer, colors.mem_bar_background);
    for (filled..battery_segment_count) |_| try writer.writeAll("■");
}

fn batteryStatusColor(reading: battery_module.Reading, critical_percent: u8, colors: config.Colors) Rgb {
    return switch (reading.status) {
        .charging => colors.battery_charging,
        .discharging => if (reading.percent <= 5)
            colors.battery_danger
        else if (reading.percent <= critical_percent)
            colors.battery_critical
        else
            colors.text,
        .full, .not_charging => colors.text,
        .unknown => colors.battery_critical,
    };
}

fn formatBatteryTime(buffer: []u8, seconds: u64) ![]const u8 {
    const total_minutes = seconds / 60 + @intFromBool(seconds % 60 != 0);
    if (total_minutes >= 24 * 60) {
        const days = total_minutes / (24 * 60);
        const hours = total_minutes / 60 % 24;
        return std.fmt.bufPrint(buffer, "~{d}d{d:0>2}h left ", .{ days, hours });
    }
    const hours = total_minutes / 60;
    const minutes = total_minutes % 60;
    return std.fmt.bufPrint(buffer, "~{d}h{d:0>2}m left ", .{ hours, minutes });
}

fn formatUptimeIndicator(buffer: []u8, total_seconds: u64) ![]const u8 {
    const days = total_seconds / 86_400;
    const hours = total_seconds / 3_600 % 24;
    const minutes = total_seconds / 60 % 60;
    return if (days > 0)
        std.fmt.bufPrint(buffer, " up {d}d {d:0>2}:{d:0>2} ", .{ days, hours, minutes })
    else
        std.fmt.bufPrint(buffer, " up {d:0>2}:{d:0>2} ", .{ hours, minutes });
}

fn processSortLabel(sort: config.ProcessSort) []const u8 {
    return switch (sort) {
        .cpu_lazy => "CPU lazy",
        .cpu_direct => "CPU",
        .memory => "RAM",
        .pid => "PID",
        .name => "Name",
    };
}

pub fn cpuHistoryLength(size: terminal.Size, mode: config.CpuGraph) usize {
    _ = mode; // The setting selects only the text fallback's glyph style.
    const width = if (size.cols > 2) size.cols - 2 else 1;
    return width * mini_graph.samples_per_cell;
}

pub fn gpuPreferredHeight(kind: gpu_module.Kind) usize {
    return switch (kind) {
        .nvidia, .apple_silicon => 9,
        .intel_xe => 7,
    };
}

pub fn gpuHistoryLength(size: terminal.Size) usize {
    return @max(@as(usize, 1), size.cols -| 2) * 2;
}

/// GPU utilization history on the left and backend-appropriate information on
/// the right. NVIDIA retains full telemetry; integrated Intel shows Xe
/// utilization, graphics clock, and shared memory. Apple shows driver utilization
/// and measured power/temperature/clock, with unified-memory allocation and
/// physical system RAM labeled separately.
pub fn gpu(writer: anytype, frame: GpuFrame) !void {
    const cols = @max(frame.size.cols, 10);
    const rows = @max(frame.size.rows, 2);
    const inner_width = cols - 2;
    const inner_height = rows - 2;
    const colors = frame.settings.colors;
    var label_buffer: [12]u8 = undefined;
    const label = try std.fmt.bufPrint(&label_buffer, "{d} gpu", .{frame.number});
    var status_buffer: [16]u8 = undefined;
    const status = if (!frame.visible)
        " off "
    else if (frame.stats) |stats|
        try std.fmt.bufPrint(&status_buffer, " {d:.0}% ", .{stats.usage * 100.0})
    else
        " -- ";

    try setRgb(writer, colors.border);
    try writer.writeAll("╭");
    try setRgb(writer, colors.title);
    try writer.writeAll(label);
    try setRgb(writer, colors.text);
    try writer.writeAll(status);
    const left_width = @min(label.len + status.len, inner_width);
    const name_room = inner_width - left_width;
    const shown_name = if (name_room > 2) @min(frame.name.len, name_room - 2) else 0;
    const right_width = if (shown_name > 0) shown_name + 2 else 0;
    try setRgb(writer, colors.border);
    var column = left_width;
    while (column < inner_width - right_width) : (column += 1) try writer.writeAll("─");
    if (shown_name > 0) {
        try setRgb(writer, colors.gpu_mid);
        try writer.writeAll(" ");
        try writer.writeAll(frame.name[0..shown_name]);
        try writer.writeAll(" ");
    }
    try setRgb(writer, colors.border);
    try writer.writeAll("╮\n");

    if (!frame.visible) {
        try drawBottomBorder(writer, inner_width, colors.border);
        return;
    }

    const minimum_info_height: usize = switch (frame.kind) {
        .nvidia => 5,
        .intel_xe, .apple_silicon => 2,
    };
    const split = inner_width >= 64 and inner_height >= minimum_info_height;
    const info_width = if (split) @min(@as(usize, 48), @max(@as(usize, 32), inner_width / 3)) else 0;
    const graph_width = inner_width - info_width - @intFromBool(split);
    var row: usize = 0;
    while (row < inner_height) : (row += 1) {
        try setRgb(writer, colors.border);
        try writer.writeAll("│");
        try drawGpuGraphRow(writer, frame, inner_height, row, graph_width);
        if (split) {
            try setRgb(writer, colors.border);
            try writer.writeAll("│");
            try drawGpuInfoRow(writer, info_width, row, frame.kind, frame.stats, frame.settings.*);
        }
        try setRgb(writer, colors.border);
        try writer.writeAll("│\n");
    }
    try drawBottomBorder(writer, inner_width, colors.border);
}

fn drawGpuGraphRow(writer: anytype, frame: GpuFrame, height: usize, row: usize, width: usize) !void {
    try drawHistoryGraphRow(
        writer,
        width,
        height,
        row,
        frame.history,
        frame.history_head,
        false,
        gpuRamp(frame.settings.colors),
        frame.settings.colors.inlay_idle,
        frame.graphics,
    );
}

fn drawGpuInfoRow(writer: anytype, width: usize, row: usize, kind: gpu_module.Kind, maybe_stats: ?gpu_module.Stats, settings: config.Config) !void {
    return switch (kind) {
        .nvidia => drawNvidiaGpuInfoRow(writer, width, row, maybe_stats, settings),
        .intel_xe => drawIntelGpuInfoRow(writer, width, row, maybe_stats, settings),
        .apple_silicon => drawAppleGpuInfoRow(writer, width, row, maybe_stats, settings),
    };
}

fn drawGpuUsageInfoRow(writer: anytype, width: usize, maybe_stats: ?gpu_module.Stats, settings: config.Config) !void {
    const colors = settings.colors;
    const usage = if (maybe_stats) |stats| stats.usage else 0;
    if (width < 9) return writeSpaces(writer, width);
    try setRgb(writer, colors.text);
    try writer.writeAll("GPU ");
    try drawLineBar(writer, usage, width - 9, gpuRamp(colors), colors.inlay_idle);
    try writer.writeAll(" ");
    try setRgb(writer, colors.text);
    try writePercent(writer, usage);
}

fn drawAppleGpuInfoRow(writer: anytype, width: usize, row: usize, maybe_stats: ?gpu_module.Stats, settings: config.Config) !void {
    const colors = settings.colors;
    switch (row) {
        0 => try drawGpuUsageInfoRow(writer, width, maybe_stats, settings),
        1 => {
            // Apple exposes energy, but no NVIDIA-style enforced power limit.
            // Show measured watts without inventing a power-cap percentage.
            var buffer: [16]u8 = undefined;
            const power = formatGpuPower(&buffer, if (maybe_stats) |stats| stats.power_watts else null);
            try writeEnds(writer, width, "PWR", power, colors.text, colors.gpu_power);
        },
        2 => {
            var temp_buffer: [20]u8 = undefined;
            var clock_buffer: [24]u8 = undefined;
            const temperature = formatGpuTemperature(&temp_buffer, if (maybe_stats) |stats| stats.temperature_celsius else null, settings.temperature_unit);
            const clock = formatGpuClock(&clock_buffer, "Gfx", if (maybe_stats) |stats| stats.graphics_clock_mhz else null);
            try writeEnds(writer, width, temperature, clock, gpuTemperatureColor(maybe_stats, colors), colors.gpu_mid);
        },
        3 => {
            try setRgb(writer, colors.border);
            try writeHorizontalLine(writer, width);
        },
        4 => {
            var buffer: [16]u8 = undefined;
            const allocated = if (maybe_stats) |stats| if (stats.memory_used) |bytes| formatBytesCompact(&buffer, bytes) else "--" else "--";
            try writeEnds(writer, width, "GPU alloc", allocated, colors.gpu_memory, colors.text);
        },
        5 => {
            if (width < 11) return writeSpaces(writer, width);
            const amount = gpuMemoryFraction(maybe_stats);
            try setRgb(writer, colors.text);
            try writer.writeAll("Alloc ");
            try drawMemoryBarCells(writer, width - 11, amount, 0, colors.gpu_memory, colors.gpu_memory, colors.inlay_idle);
            try writer.writeAll(" ");
            try setRgb(writer, colors.text);
            try writePercent(writer, amount);
        },
        6 => {
            var buffer: [16]u8 = undefined;
            const total = if (maybe_stats) |stats| if (stats.memory_total) |bytes| formatBytesCompact(&buffer, bytes) else "--" else "--";
            try writeEnds(writer, width, "System RAM", total, colors.gpu_memory, colors.text);
        },
        else => try writeSpaces(writer, width),
    }
}

fn drawIntelGpuInfoRow(writer: anytype, width: usize, row: usize, maybe_stats: ?gpu_module.Stats, settings: config.Config) !void {
    const colors = settings.colors;
    switch (row) {
        0 => try drawGpuUsageInfoRow(writer, width, maybe_stats, settings),
        1 => {
            var clock_buffer: [24]u8 = undefined;
            const clock = formatGpuClock(&clock_buffer, "Gfx", if (maybe_stats) |stats| stats.graphics_clock_mhz else null);
            try writeCentered(writer, width, clock, colors.gpu_mid);
        },
        2 => {
            try setRgb(writer, colors.border);
            var column: usize = 0;
            while (column < width) : (column += 1) try writer.writeAll("─");
        },
        3 => {
            var used_buffer: [16]u8 = undefined;
            var total_buffer: [16]u8 = undefined;
            var value_buffer: [40]u8 = undefined;
            const used = if (maybe_stats) |stats|
                if (stats.memory_used) |value| formatBytesCompact(&used_buffer, value) else "--"
            else
                "--";
            const total = if (maybe_stats) |stats|
                if (stats.memory_total) |value| formatBytesCompact(&total_buffer, value) else "--"
            else
                "--";
            const value = try std.fmt.bufPrint(&value_buffer, "{s} / {s}", .{ used, total });
            try writeEnds(writer, width, "Shared", value, colors.gpu_memory, colors.text);
        },
        4 => {
            const stats = maybe_stats orelse return writeSpaces(writer, width);
            if (stats.memory_total != null and stats.memory_used == null)
                return writeCentered(writer, width, "needs CAP_PERFMON", colors.gpu_power);
            if (stats.memory_total == null or width < 10) return writeSpaces(writer, width);

            const amount = gpuMemoryFraction(maybe_stats);
            try setRgb(writer, colors.text);
            try writer.writeAll("Used ");
            try drawLineBarGradient(writer, amount, width - 10, gpuRamp(colors), false, colors.inlay_idle);
            try writer.writeAll(" ");
            try setRgb(writer, colors.text);
            try writePercent(writer, amount);
        },
        else => try writeSpaces(writer, width),
    }
}

fn drawNvidiaGpuInfoRow(writer: anytype, width: usize, row: usize, maybe_stats: ?gpu_module.Stats, settings: config.Config) !void {
    const colors = settings.colors;
    switch (row) {
        0 => try drawGpuUsageInfoRow(writer, width, maybe_stats, settings),
        1 => {
            if (width < 12) return writeSpaces(writer, width);
            const power_ratio = gpuPowerRatio(maybe_stats);
            try setRgb(writer, colors.text);
            try writer.writeAll("PWR ");
            try drawLineBar(writer, power_ratio, width - 12, .{
                .start = colors.gpu,
                .middle = colors.gpu_power,
                .end = colors.gpu_high,
            }, colors.inlay_idle);
            try writer.writeAll(" ");
            var power_buffer: [16]u8 = undefined;
            const power = formatGpuPower(&power_buffer, if (maybe_stats) |stats| stats.power_watts else null);
            try setRgb(writer, colors.gpu_power);
            try writeRight(writer, 7, power);
        },
        2 => {
            var temp_buffer: [20]u8 = undefined;
            var clock_buffer: [24]u8 = undefined;
            const temperature = formatGpuTemperature(
                &temp_buffer,
                if (maybe_stats) |stats| stats.temperature_celsius else null,
                settings.temperature_unit,
            );
            const clock = formatGpuClock(&clock_buffer, "Gfx", if (maybe_stats) |stats| stats.graphics_clock_mhz else null);
            try writeEnds(writer, width, temperature, clock, gpuTemperatureColor(maybe_stats, colors), colors.gpu_mid);
        },
        3 => {
            try setRgb(writer, colors.border);
            var column: usize = 0;
            while (column < width) : (column += 1) try writer.writeAll("─");
        },
        4 => {
            var used_buffer: [16]u8 = undefined;
            var total_buffer: [16]u8 = undefined;
            var value_buffer: [40]u8 = undefined;
            const used = if (maybe_stats) |stats|
                if (stats.memory_used) |value| formatBytesCompact(&used_buffer, value) else "--"
            else
                "--";
            const total = if (maybe_stats) |stats|
                if (stats.memory_total) |value| formatBytesCompact(&total_buffer, value) else "--"
            else
                "--";
            const value = try std.fmt.bufPrint(&value_buffer, "{s} / {s}", .{ used, total });
            try writeEnds(writer, width, "VRAM", value, colors.gpu_memory, colors.text);
        },
        5 => {
            if (width < 10) return writeSpaces(writer, width);
            const amount = gpuMemoryFraction(maybe_stats);
            try setRgb(writer, colors.text);
            try writer.writeAll("Used ");
            try drawMemoryBarCells(writer, width - 10, amount, 0, colors.gpu_memory, colors.gpu_memory, colors.inlay_idle);
            try writer.writeAll(" ");
            try setRgb(writer, colors.text);
            try writePercent(writer, amount);
        },
        6 => {
            var utilization_buffer: [16]u8 = undefined;
            var clock_buffer: [24]u8 = undefined;
            const memory_usage = if (maybe_stats) |stats| stats.memory_usage else null;
            const utilization = if (memory_usage) |value|
                try std.fmt.bufPrint(&utilization_buffer, "Mem {d:.0}%", .{value * 100.0})
            else
                "Mem --";
            const clock = formatGpuClock(&clock_buffer, "Clock", if (maybe_stats) |stats| stats.memory_clock_mhz else null);
            try writeEnds(writer, width, utilization, clock, colors.gpu_memory, colors.gpu_mid);
        },
        else => try writeSpaces(writer, width),
    }
}

fn gpuMemoryFraction(maybe_stats: ?gpu_module.Stats) f32 {
    const stats = maybe_stats orelse return 0;
    return fraction(stats.memory_used orelse return 0, stats.memory_total orelse return 0);
}

fn gpuPowerRatio(maybe_stats: ?gpu_module.Stats) f32 {
    const stats = maybe_stats orelse return 0;
    const limit = stats.power_limit_watts orelse return 0;
    if (limit <= 0) return 0;
    return std.math.clamp((stats.power_watts orelse return 0) / limit, 0, 1);
}

fn gpuTemperatureColor(maybe_stats: ?gpu_module.Stats, colors: config.Colors) Rgb {
    const stats = maybe_stats orelse return colors.text;
    const temperature = stats.temperature_celsius orelse return colors.text;
    const hot = @max(stats.temperature_limit_celsius orelse 95, 41);
    return heatColor((temperature - 40) / (hot - 40), .{
        .start = colors.gpu,
        .middle = colors.gpu_power,
        .end = colors.gpu_high,
    });
}

fn formatGpuPower(buffer: []u8, watts: ?f32) []const u8 {
    if (watts == null) return "--W";
    return std.fmt.bufPrint(buffer, "{d:.1}W", .{std.math.clamp(watts.?, 0, 9999.9)}) catch "--W";
}

fn formatGpuTemperature(buffer: []u8, celsius: ?f32, unit: config.TemperatureUnit) []const u8 {
    if (celsius == null) return "Temp --";
    const suffix: u8 = switch (unit) {
        .fahrenheit => 'F',
        .celsius => 'C',
        .kelvin => 'K',
    };
    return std.fmt.bufPrint(buffer, "Temp {d:.0}{c}", .{ temperatureInUnit(celsius.?, unit), suffix }) catch "Temp --";
}

fn formatGpuClock(buffer: []u8, label: []const u8, mhz: ?u32) []const u8 {
    if (mhz == null) return std.fmt.bufPrint(buffer, "{s} --", .{label}) catch "--";
    return std.fmt.bufPrint(buffer, "{s} {d}MHz", .{ label, mhz.? }) catch "--";
}

fn writeRight(writer: anytype, width: usize, value: []const u8) !void {
    const shown = value[value.len - @min(value.len, width) ..];
    try writeSpaces(writer, width - shown.len);
    try writer.writeAll(shown);
}

fn writeEnds(writer: anytype, width: usize, left: []const u8, right: []const u8, left_color: Rgb, right_color: Rgb) !void {
    const shown_left = left[0..@min(left.len, width)];
    const right_room = width - shown_left.len;
    const shown_right = right[right.len - @min(right.len, right_room) ..];
    try setRgb(writer, left_color);
    try writer.writeAll(shown_left);
    try writeSpaces(writer, width - shown_left.len - shown_right.len);
    try setRgb(writer, right_color);
    try writer.writeAll(shown_right);
}

pub fn memoryPreferredHeight(settings: config.Config) usize {
    return if (settings.memory_show_swap)
        if (settings.memory_page_activity) 19 else 17
    else if (settings.memory_page_activity)
        13
    else
        11;
}

pub fn processPreferredHeight() usize {
    return 17;
}

pub fn diskPreferredHeight(entry_count: usize, settings: config.Config) usize {
    return @max(@as(usize, 4), 2 + entry_count * diskRowsPerEntry(settings));
}

fn diskRowsPerEntry(settings: config.Config) usize {
    return if (settings.disk_show_free) 4 else 3;
}

pub fn pressurePreferredHeight() usize {
    return 11;
}

pub fn pressureMinimumHeight() usize {
    return 5;
}

pub fn networkPreferredHeight() usize {
    return 9;
}

pub fn networkMinimumHeight() usize {
    return 6;
}

pub fn memory(writer: anytype, frame: MemoryFrame) !void {
    const cols = @max(frame.size.cols, 10);
    const rows = @max(frame.size.rows, 2);
    const inner_width = cols - 2;
    const inner_height = rows - 2;
    const colors = frame.settings.colors;
    var label_buffer: [12]u8 = undefined;
    const label = try std.fmt.bufPrint(&label_buffer, "{d} mem", .{frame.number});
    var status_buffer: [16]u8 = undefined;
    const status = if (!frame.visible)
        " off "
    else if (frame.stats) |stats|
        try std.fmt.bufPrint(&status_buffer, " {d}% ", .{percentOf(stats.used, stats.total)})
    else
        " -- ";

    try setRgb(writer, colors.border);
    try writer.writeAll("╭");
    try setRgb(writer, colors.title);
    try writer.writeAll(label);
    try setRgb(writer, colors.text);
    try writer.writeAll(status);
    try setRgb(writer, colors.border);
    var column = @min(label.len + status.len, inner_width);
    while (column < inner_width) : (column += 1) try writer.writeAll("─");
    try writer.writeAll("╮\n");

    if (!frame.visible) {
        try drawBottomBorder(writer, inner_width, colors.border);
        return;
    }

    var row: usize = 0;
    while (row < inner_height) : (row += 1) {
        try setRgb(writer, colors.border);
        try writer.writeAll("│");
        if (frame.stats) |stats| {
            const full_height = memoryPreferredHeight(frame.settings.*) - 2;
            switch (frame.settings.memory_graph) {
                .horizontal => if (inner_height >= full_height and inner_width >= 32)
                    try drawMemoryFullRow(writer, inner_width, row, stats, frame.page_activity, frame.settings.*, frame.graphics)
                else if (inner_height >= 6 and inner_width >= 28 and (!frame.stack_page_activity or inner_height >= 10))
                    try drawMemoryCompactRow(writer, inner_width, row, stats, frame.page_activity, frame.stack_page_activity, frame.settings.*, frame.graphics)
                else if (inner_height >= 4 and inner_width >= 28)
                    try drawMemoryTinyRow(writer, inner_width, row, stats, frame.page_activity, frame.settings.*, frame.graphics)
                else
                    try drawMemorySummaryRow(writer, inner_width, row, stats, frame.settings.*),
                .vertical => if (inner_height >= 8 and inner_width >= verticalMemoryMinWidth(frame.settings.*))
                    try drawMemoryVerticalRow(writer, inner_width, inner_height, row, stats, frame.page_activity, frame.settings.*, frame.graphics)
                else if (inner_height >= 6 and inner_width >= 28 and (!frame.stack_page_activity or inner_height >= 10))
                    try drawMemoryCompactRow(writer, inner_width, row, stats, frame.page_activity, frame.stack_page_activity, frame.settings.*, frame.graphics)
                else if (inner_height >= 4 and inner_width >= 28)
                    try drawMemoryTinyRow(writer, inner_width, row, stats, frame.page_activity, frame.settings.*, frame.graphics)
                else
                    try drawMemorySummaryRow(writer, inner_width, row, stats, frame.settings.*),
            }
        } else if (row == 0) {
            try writeCentered(writer, inner_width, "memory unavailable", colors.text);
        } else {
            try writeSpaces(writer, inner_width);
        }
        try setRgb(writer, colors.border);
        try writer.writeAll("│\n");
    }
    try drawBottomBorder(writer, inner_width, colors.border);
}

pub fn disk(writer: anytype, frame: DiskFrame) !void {
    const cols = @max(frame.size.cols, 10);
    const rows = @max(frame.size.rows, 2);
    const inner_width = cols - 2;
    const inner_height = rows - 2;
    const colors = frame.settings.colors;
    var label_buffer: [12]u8 = undefined;
    const label = try std.fmt.bufPrint(&label_buffer, "{d} disk", .{frame.number});
    var status_buffer: [16]u8 = undefined;
    const status = if (frame.visible)
        try std.fmt.bufPrint(&status_buffer, " {d} ", .{frame.entries.len})
    else
        " off ";

    try setRgb(writer, colors.border);
    try writer.writeAll("╭");
    try setRgb(writer, colors.title);
    try writer.writeAll(label);
    try setRgb(writer, colors.text);
    try writer.writeAll(status);
    try setRgb(writer, colors.border);
    var column = @min(label.len + status.len, inner_width);
    while (column < inner_width) : (column += 1) try writer.writeAll("─");
    try writer.writeAll("╮\n");

    if (!frame.visible) {
        try drawBottomBorder(writer, inner_width, colors.border);
        return;
    }

    const rows_per_entry = diskRowsPerEntry(frame.settings.*);
    var row: usize = 0;
    while (row < inner_height) : (row += 1) {
        try setRgb(writer, colors.border);
        try writer.writeAll("│");
        const entry_index = row / rows_per_entry;
        if (entry_index < frame.entries.len) {
            const entry = frame.entries[entry_index];
            if (frame.settings.disk_pressure_cards) {
                switch (row % rows_per_entry) {
                    0 => try drawDiskCardSummary(writer, inner_width, entry, frame.settings.*),
                    1 => try drawDiskCardIoRow(writer, inner_width, entry, frame.settings.*, frame.graphics),
                    2 => if (frame.settings.disk_show_free)
                        try drawDiskCardMetric(writer, inner_width, "Free", entry.free, entry.total, false, colors.disk_free, colors.disk_free_high, frame.settings.*)
                    else
                        try writeSpaces(writer, inner_width),
                    3 => try writeSpaces(writer, inner_width),
                    else => unreachable,
                }
            } else switch (row % rows_per_entry) {
                0 => try drawDiskHeader(writer, inner_width, entry, colors),
                1 => try drawDiskIoRow(
                    writer,
                    inner_width,
                    entry,
                    frame.settings.*,
                    frame.graphics,
                ),
                2 => try drawDiskCapacityRow(writer, inner_width, "Used", entry.used, entry.total, colors.disk_used, colors.disk_used_high, frame.settings.*),
                3 => try drawDiskCapacityRow(writer, inner_width, "Free", entry.free, entry.total, colors.disk_free, colors.disk_free_high, frame.settings.*),
                else => unreachable,
            }
        } else if (frame.entries.len == 0 and row == 0) {
            try writeCentered(writer, inner_width, "no configured disks mounted", colors.text);
        } else {
            try writeSpaces(writer, inner_width);
        }
        try setRgb(writer, colors.border);
        try writer.writeAll("│\n");
    }
    try drawBottomBorder(writer, inner_width, colors.border);
}

fn drawDiskCardSummary(writer: anytype, width: usize, entry: disk_module.Entry, settings: config.Config) !void {
    return drawDiskCardMetric(
        writer,
        width,
        entry.label(),
        entry.used,
        entry.total,
        true,
        settings.colors.disk_used,
        settings.colors.disk_used_high,
        settings,
    );
}

fn drawDiskCardMetric(
    writer: anytype,
    width: usize,
    label: []const u8,
    bytes: u64,
    total: u64,
    show_total: bool,
    start_color: Rgb,
    end_color: Rgb,
    settings: config.Config,
) !void {
    var bytes_buffer: [24]u8 = undefined;
    var total_buffer: [24]u8 = undefined;
    var value_buffer: [56]u8 = undefined;
    const bytes_text = formatDiskBytes(&bytes_buffer, bytes);
    const value = if (show_total)
        try std.fmt.bufPrint(&value_buffer, "{s} / {s}", .{ bytes_text, formatDiskBytes(&total_buffer, total) })
    else
        bytes_text;
    const percent = percentOf(bytes, total);
    var left_buffer: [160]u8 = undefined;
    const left = try std.fmt.bufPrint(&left_buffer, "{s} {d}%", .{ label, percent });
    const prefix_width = disk_card_label_width + 5;
    const bar_width = diskCardBarWidth(width, value.len);
    if (bar_width == 0) {
        return writeEnds(writer, width, left, value, settings.colors.title, settings.colors.text);
    }

    const shown_label = label[0..@min(label.len, disk_card_label_width)];
    try setRgb(writer, settings.colors.title);
    try writer.writeAll(shown_label);
    try writeSpaces(writer, disk_card_label_width - shown_label.len);
    try setRgb(writer, settings.colors.text);
    if (percent < 100) try writer.writeAll(" ");
    if (percent < 10) try writer.writeAll(" ");
    try writer.print("{d}% ", .{percent});

    try drawGradientCells(writer, bar_width, fraction(bytes, total), start_color, end_color, settings.colors.mem_bar_background);
    try writeSpaces(writer, width - prefix_width - bar_width - value.len);
    try setRgb(writer, settings.colors.text);
    try writer.writeAll(value);
}

fn drawDiskCardIoRow(
    writer: anytype,
    width: usize,
    entry: disk_module.Entry,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    if (!entry.io_available) return writeCentered(writer, width, "I/O unavailable", settings.colors.border);
    const prefix_width = disk_card_label_width + 5;
    const graph_width = diskCardUsageBarWidth(width, entry);
    if (width < prefix_width) return writeCentered(writer, width, "I/O", settings.colors.text);
    try setRgb(writer, settings.colors.text);
    const io_label = entry.ioLabel();
    try writer.writeAll(io_label);
    try writeSpaces(writer, prefix_width - io_label.len);
    if (graph_width > 0)
        try drawDiskIoHistory(writer, graph_width, entry.io_history, entry.io_history_head, settings, graphics);
    try drawDiskIoRate(writer, width - prefix_width - graph_width, entry, settings);
}

fn diskCardBarWidth(width: usize, value_width: usize) usize {
    const prefix_width = disk_card_label_width + 5;
    const minimum_bar_width = 8;
    if (width < prefix_width + minimum_bar_width + 2 + value_width) return 0;
    return @min(@as(usize, disk_card_bar_width), width - prefix_width - value_width - 2);
}

fn diskCardUsageBarWidth(width: usize, entry: disk_module.Entry) usize {
    return diskCardBarWidth(width, diskCardUsageValueWidth(entry));
}

fn diskCardUsageValueWidth(entry: disk_module.Entry) usize {
    var used_buffer: [24]u8 = undefined;
    var total_buffer: [24]u8 = undefined;
    return formatDiskBytes(&used_buffer, entry.used).len + " / ".len + formatDiskBytes(&total_buffer, entry.total).len;
}

fn drawDiskIoRate(writer: anytype, width: usize, entry: disk_module.Entry, settings: config.Config) !void {
    var value_buffer: [24]u8 = undefined;
    const value = if (entry.io_bytes_per_second) |rate| formatDiskRate(&value_buffer, rate) else "--";
    const indicator_width: usize = @intFromBool(settings.disk_io_direction);
    const text_room = width -| indicator_width;
    const value_column_width = @min(diskCardUsageValueWidth(entry), text_room);

    if (settings.disk_io_direction) {
        try setRgb(writer, diskIoDirectionColor(entry.io_direction, settings.colors));
        try writer.writeAll(diskIoDirectionIcon(entry.io_direction));
    }
    try writeSpaces(writer, text_room - value_column_width);
    try setRgb(writer, settings.colors.text);
    const shown = value[0..@min(value.len, value_column_width)];
    try writer.writeAll(shown);
    try writeSpaces(writer, value_column_width - shown.len);
}

fn drawDiskHeader(writer: anytype, width: usize, entry: disk_module.Entry, colors: config.Colors) !void {
    var value_buffer: [24]u8 = undefined;
    const value = formatDiskBytes(&value_buffer, entry.total);
    const label = entry.label();
    const shown_label = label[0..@min(label.len, width)];
    const value_room = width - shown_label.len;
    const shown_value = value[value.len - @min(value.len, value_room) ..];
    try setRgb(writer, colors.title);
    try writer.writeAll(shown_label);
    try setRgb(writer, colors.border);
    try writeHorizontalLine(writer, width - shown_label.len - shown_value.len);
    try setRgb(writer, colors.title);
    try writer.writeAll(shown_value);
}

fn drawDiskIoRow(
    writer: anytype,
    width: usize,
    entry: disk_module.Entry,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    if (!entry.io_available) return writeCentered(writer, width, "I/O unavailable", settings.colors.border);
    const indicator_width: usize = @intFromBool(settings.disk_io_direction);
    const fixed_width = 6 + indicator_width;
    const metric_label = if (entry.io_metric == .busy_time) "IO%" else "B/s";
    if (width < fixed_width + 4) return writeCentered(writer, width, metric_label, settings.colors.text);
    const graph_room = width - fixed_width;
    const graph_inset = gaugeTrailingInset(graph_room);
    try setRgb(writer, settings.colors.text);
    try writer.writeAll(metric_label);
    try writer.writeAll(" ");
    if (settings.disk_io_direction) {
        try setRgb(writer, diskIoDirectionColor(entry.io_direction, settings.colors));
        try writer.writeAll(diskIoDirectionIcon(entry.io_direction));
    }
    try setRgb(writer, settings.colors.border);
    try writer.writeAll("[");
    try drawDiskIoHistory(writer, graph_room - graph_inset, entry.io_history, entry.io_history_head, settings, graphics);
    try setRgb(writer, settings.colors.border);
    try writer.writeAll("]");
    try writeSpaces(writer, graph_inset);
}

fn diskIoDirectionColor(direction: disk_module.IoDirection, colors: config.Colors) Rgb {
    return switch (direction) {
        .read => colors.disk_read,
        .write => colors.disk_write,
        .none => colors.border,
    };
}

fn diskIoDirectionIcon(direction: disk_module.IoDirection) []const u8 {
    return switch (direction) {
        .read => "\u{f062}", // nf-fa-arrow_up: data read up from disk
        .write => "\u{f063}", // nf-fa-arrow_down: data written down to disk
        .none => " ",
    };
}

fn drawDiskIoHistory(
    writer: anytype,
    width: usize,
    history: []const f32,
    head: usize,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    try drawMiniGraph(writer, width, history, head, .{
        .idle = settings.colors.inlay_idle,
        .ramp = .{
            .start = settings.colors.disk_io,
            .middle = settings.colors.disk_io,
            .end = settings.colors.disk_used_high,
        },
        .graphics = graphics,
    });
}

fn drawDiskCapacityRow(
    writer: anytype,
    width: usize,
    label: []const u8,
    bytes: u64,
    total: u64,
    start_color: Rgb,
    end_color: Rgb,
    settings: config.Config,
) !void {
    var value_buffer: [24]u8 = undefined;
    const value = formatDiskBytes(&value_buffer, bytes);
    const amount = fraction(bytes, total);
    const fixed_width = label.len + 9 + value.len;
    if (width <= fixed_width) {
        var compact_buffer: [48]u8 = undefined;
        const compact = try std.fmt.bufPrint(&compact_buffer, "{s}: {d}% {s}", .{ label, percentOf(bytes, total), value });
        return writeCentered(writer, width, compact, settings.colors.text);
    }

    try setRgb(writer, settings.colors.text);
    try writer.writeAll(label);
    try writer.writeAll(": ");
    const percent = percentOf(bytes, total);
    if (percent < 100) try writer.writeAll(" ");
    if (percent < 10) try writer.writeAll(" ");
    try writer.print("{d}% ", .{percent});
    try drawGradientCells(writer, width - fixed_width, amount, start_color, end_color, settings.colors.mem_bar_background);
    try writer.writeAll("  ");
    try setRgb(writer, settings.colors.text);
    try writer.writeAll(value);
}

fn drawGradientCells(writer: anytype, width: usize, amount: f32, start: Rgb, end: Rgb, background: Rgb) !void {
    const filled: usize = @intFromFloat(@round(std.math.clamp(amount, 0, 1) * @as(f32, @floatFromInt(width))));
    var column: usize = 0;
    while (column < filled) : (column += 1) {
        const position = if (width <= 1) @as(f32, 1) else @as(f32, @floatFromInt(column)) / @as(f32, @floatFromInt(width - 1));
        try setRgb(writer, lerp(start, end, position));
        try writer.writeAll("■");
    }
    try setRgb(writer, background);
    while (column < width) : (column += 1) try writer.writeAll("■");
}

fn formatDiskBytes(buffer: []u8, bytes: u64) []const u8 {
    const units = [_][]const u8{ "B", "KiB", "MiB", "GiB", "TiB" };
    var value: f64 = @floatFromInt(bytes);
    var unit: usize = 0;
    while (value >= 1024 and unit + 1 < units.len) : (unit += 1) value /= 1024;
    return if (value >= 10)
        std.fmt.bufPrint(buffer, "{d:.0} {s}", .{ value, units[unit] }) catch "?"
    else
        std.fmt.bufPrint(buffer, "{d:.1} {s}", .{ value, units[unit] }) catch "?";
}

fn formatDiskRate(buffer: []u8, bytes_per_second: f64) []const u8 {
    const units = [_][]const u8{ "B/s", "KiB/s", "MiB/s", "GiB/s", "TiB/s" };
    var value = @max(bytes_per_second, 0);
    var unit: usize = 0;
    while (value >= 1024 and unit + 1 < units.len) : (unit += 1) value /= 1024;
    return if (value >= 10 or unit == 0)
        std.fmt.bufPrint(buffer, "{d:.0} {s}", .{ value, units[unit] }) catch "?"
    else
        std.fmt.bufPrint(buffer, "{d:.1} {s}", .{ value, units[unit] }) catch "?";
}

/// Shared CPU/Mem/I/O card geometry: Linux PSI or labeled macOS activity
/// estimates and native memory state. Bars and histories use the same renderer.
pub fn pressure(writer: anytype, frame: PressureFrame) !void {
    const cols = @max(frame.size.cols, 10);
    const rows = @max(frame.size.rows, 2);
    const inner_width = cols - 2;
    const inner_height = rows - 2;
    const colors = frame.settings.colors;
    var label_buffer: [16]u8 = undefined;
    const label = try std.fmt.bufPrint(&label_buffer, "{d} pressure", .{frame.number});
    const status = if (!frame.visible)
        " off "
    else if (frame.sample.kind == .macos)
        " activity "
    else if (frame.sample.available())
        if (frame.settings.disk_pressure_cards) " " else " now "
    else
        " -- ";

    try setRgb(writer, colors.border);
    try writer.writeAll("╭");
    try setRgb(writer, colors.title);
    const shown_label = label[0..@min(label.len, inner_width)];
    const shown_status = status[0..@min(status.len, inner_width - shown_label.len)];
    try writer.writeAll(shown_label);
    try setRgb(writer, colors.text);
    try writer.writeAll(shown_status);
    try setRgb(writer, colors.border);
    var column = shown_label.len + shown_status.len;
    while (column < inner_width) : (column += 1) try writer.writeAll("─");
    try writer.writeAll("╮\n");

    if (!frame.visible) {
        try drawBottomBorder(writer, inner_width, colors.border);
        return;
    }

    var row: usize = 0;
    while (row < inner_height) : (row += 1) {
        try setRgb(writer, colors.border);
        try writer.writeAll("│");
        if (!frame.sample.available()) {
            if (row == 0)
                try writeCentered(writer, inner_width, if (frame.sample.kind == .macos) "macOS activity unavailable" else "Linux PSI unavailable", colors.text)
            else
                try writeSpaces(writer, inner_width);
        } else if (inner_height >= 9) {
            if (row >= 9) {
                try writeSpaces(writer, inner_width);
            } else {
                const resources = [_]struct { label: []const u8, value: pressure_module.Resource }{
                    .{ .label = "CPU", .value = frame.sample.cpu },
                    .{ .label = "Mem", .value = frame.sample.memory },
                    .{ .label = "I/O", .value = frame.sample.io },
                };
                const resource = resources[row / 3];
                if (frame.settings.disk_pressure_cards) {
                    switch (row % 3) {
                        0 => try drawPressureCardSummary(writer, inner_width, resource.label, resource.value, frame.settings.*),
                        1 => try drawPressureCardHistory(writer, inner_width, resource.value, frame.settings.*, frame.graphics),
                        2 => try writeSpaces(writer, inner_width),
                        else => unreachable,
                    }
                } else switch (row % 3) {
                    0 => try drawPressureHeader(writer, inner_width, resource.label, resource.value, frame.settings.*),
                    1 => try drawPressureHistoryRow(writer, inner_width, resource.value, frame.settings.*, frame.graphics),
                    2 => try drawPressureCurrentRow(writer, inner_width, resource.value, frame.settings.*),
                    else => unreachable,
                }
            }
        } else if (inner_height >= 5)
            switch (row) {
                0 => try drawPressureRow(writer, inner_width, "CPU", frame.sample.cpu, frame.settings.*, frame.graphics),
                2 => try drawPressureRow(writer, inner_width, "Mem", frame.sample.memory, frame.settings.*, frame.graphics),
                4 => try drawPressureRow(writer, inner_width, "I/O", frame.sample.io, frame.settings.*, frame.graphics),
                else => try writeSpaces(writer, inner_width),
            }
        else switch (row) {
            0 => try drawPressureRow(writer, inner_width, "CPU", frame.sample.cpu, frame.settings.*, frame.graphics),
            1 => try drawPressureRow(writer, inner_width, "Mem", frame.sample.memory, frame.settings.*, frame.graphics),
            2 => try drawPressureRow(writer, inner_width, "I/O", frame.sample.io, frame.settings.*, frame.graphics),
            else => try writeSpaces(writer, inner_width),
        }
        try setRgb(writer, colors.border);
        try writer.writeAll("│\n");
    }
    try drawBottomBorder(writer, inner_width, colors.border);
}

fn drawPressureCardSummary(
    writer: anytype,
    width: usize,
    label: []const u8,
    resource: pressure_module.Resource,
    settings: config.Config,
) !void {
    if (!resource.available) {
        var unavailable_buffer: [24]u8 = undefined;
        const unavailable = try std.fmt.bufPrint(&unavailable_buffer, "{s} unavailable", .{label});
        return writeCentered(writer, width, unavailable, settings.colors.text);
    }

    var current_buffer: [16]u8 = undefined;
    var average_buffer: [16]u8 = undefined;
    var average_value_buffer: [32]u8 = undefined;
    const current = try pressureCurrentValue(&current_buffer, resource);
    const average = if (resource.metric == .psi) try std.fmt.bufPrint(
        &average_value_buffer,
        "avg10 {s}",
        .{try formatPressurePercent(&average_buffer, resource.averages.ten / 100)},
    ) else pressureActivityLabel(resource.metric);
    var compact_buffer: [64]u8 = undefined;
    const compact = try std.fmt.bufPrint(&compact_buffer, "{s} now {s}", .{ label, current });
    const prefix_width = pressure_card_label_width + 4 + 6 + 1;
    const bar_width = pressureCardBarWidth(width, average.len);
    if (bar_width == 0) {
        return writeEnds(writer, width, compact, average, settings.colors.title, settings.colors.text);
    }

    const shown_label = label[0..@min(label.len, pressure_card_label_width)];
    try setRgb(writer, settings.colors.title);
    try writer.writeAll(shown_label);
    try writeSpaces(writer, pressure_card_label_width - shown_label.len);
    try setRgb(writer, settings.colors.text);
    try writer.writeAll("now ");
    try writeSpaces(writer, 6 - current.len);
    try setRgb(writer, heatColor(resource.current, pressureRamp(settings.colors)));
    try writer.writeAll(current);
    try writer.writeAll(" ");

    try drawPressureCardBar(writer, bar_width, resource.current, settings);
    try writeSpaces(writer, width - prefix_width - bar_width - average.len);
    try setRgb(writer, settings.colors.text);
    try writer.writeAll(average);
}

fn pressureCardBarWidth(width: usize, value_width: usize) usize {
    const prefix_width = pressure_card_label_width + 4 + 6 + 1;
    const minimum_bar_width = 8;
    if (width < prefix_width + minimum_bar_width + 2 + value_width) return 0;
    return @min(@as(usize, pressure_card_bar_width), width - prefix_width - value_width - 2);
}

fn drawPressureCardBar(writer: anytype, width: usize, pressure_value: f32, settings: config.Config) !void {
    const amount = std.math.clamp(pressure_value, 0, 1);
    const rounded: usize = @intFromFloat(@round(amount * @as(f32, @floatFromInt(width))));
    const filled = if (amount > 0) @max(@as(usize, 1), rounded) else 0;
    var column: usize = 0;
    while (column < filled) : (column += 1) {
        const position = if (width <= 1) @as(f32, 1) else @as(f32, @floatFromInt(column)) / @as(f32, @floatFromInt(width - 1));
        try setRgb(writer, lerp(settings.colors.pressure, settings.colors.pressure_high, position));
        try writer.writeAll("■");
    }
    try setRgb(writer, settings.colors.mem_bar_background);
    while (column < width) : (column += 1) try writer.writeAll("■");
}

fn drawPressureCardHistory(
    writer: anytype,
    width: usize,
    resource: pressure_module.Resource,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    if (!resource.available) return writeSpaces(writer, width);
    const prefix_width = pressure_card_label_width + 4 + 6 + 1;
    if (width < prefix_width) return writeSpaces(writer, width);
    var ten_buffer: [16]u8 = undefined;
    const average_width = if (resource.metric == .psi)
        "avg10 ".len + (try formatPressurePercent(&ten_buffer, resource.averages.ten / 100)).len
    else
        pressureActivityLabel(resource.metric).len;
    const graph_width = pressureCardBarWidth(width, average_width);
    try writeSpaces(writer, prefix_width);
    if (graph_width > 0)
        try drawMiniGraph(writer, graph_width, resource.history, resource.history_head, .{
            .idle = settings.colors.inlay_idle,
            .ramp = pressureRamp(settings.colors),
            .graphics = graphics,
        });
    try drawPressureHistoryAverages(writer, width - prefix_width - graph_width, resource, settings.colors.text);
}

fn drawPressureHistoryAverages(writer: anytype, width: usize, resource: pressure_module.Resource, color: Rgb) !void {
    if (resource.metric != .psi) {
        var detail_buffer: [64]u8 = undefined;
        var rate_buffer: [16]u8 = undefined;
        const detail = switch (resource.metric) {
            .cpu_activity => if (resource.native_level) |level|
                try std.fmt.bufPrint(&detail_buffer, "Thermal {s}", .{level.label()})
            else
                "CPU utilization",
            .memory_state => if (resource.native_level) |level| level.label() else "unavailable",
            .disk_activity, .volume_activity => if (resource.scale_bytes_per_second) |scale|
                try std.fmt.bufPrint(&detail_buffer, "Scale {s}", .{formatPressureRate(&rate_buffer, scale)})
            else
                "adaptive scale",
            .psi => unreachable,
        };
        try setRgb(writer, color);
        if (detail.len <= width) return writeRight(writer, width, detail);
        return writeSpaces(writer, width);
    }
    var sixty_buffer: [16]u8 = undefined;
    var five_minute_buffer: [16]u8 = undefined;
    const sixty = try formatPressurePercent(&sixty_buffer, resource.averages.sixty / 100);
    const five_minute = try formatPressurePercent(&five_minute_buffer, resource.averages.three_hundred / 100);
    var full_buffer: [48]u8 = undefined;
    var short_buffer: [24]u8 = undefined;
    const full = try std.fmt.bufPrint(&full_buffer, "1m {s}  5m {s}", .{ sixty, five_minute });
    const short = try std.fmt.bufPrint(&short_buffer, "1m {s}", .{sixty});
    const shown = if (full.len <= width)
        full
    else if (short.len <= width)
        short
    else if (sixty.len <= width)
        sixty
    else
        "";
    try writeSpaces(writer, width - shown.len);
    try setRgb(writer, color);
    try writer.writeAll(shown);
}

fn drawPressureHeader(
    writer: anytype,
    width: usize,
    label: []const u8,
    resource: pressure_module.Resource,
    settings: config.Config,
) !void {
    var percent_buffer: [16]u8 = undefined;
    var value_buffer: [32]u8 = undefined;
    const value = if (resource.available)
        if (resource.metric == .psi) try std.fmt.bufPrint(&value_buffer, "avg10 {s}", .{try formatPressurePercent(&percent_buffer, resource.averages.ten / 100)}) else pressureActivityLabel(resource.metric)
    else
        "unavailable";
    const shown_label = label[0..@min(label.len, width)];
    const value_room = width - shown_label.len;
    const shown_value = value[value.len - @min(value.len, value_room) ..];
    try setRgb(writer, settings.colors.title);
    try writer.writeAll(shown_label);
    try setRgb(writer, settings.colors.border);
    try writeHorizontalLine(writer, width - shown_label.len - shown_value.len);
    try setRgb(writer, if (resource.available) settings.colors.title else settings.colors.text);
    try writer.writeAll(shown_value);
}

fn drawPressureHistoryRow(
    writer: anytype,
    width: usize,
    resource: pressure_module.Resource,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    if (!resource.available) return writeSpaces(writer, width);
    const prefix = if (resource.metric == .psi) "PSI% " else if (resource.metric == .memory_state) "State" else "Act. ";
    if (width < 8) return writeCentered(writer, width, prefix, settings.colors.text);
    const graph_room = width - 7;
    const graph_inset = gaugeTrailingInset(graph_room);
    try setRgb(writer, settings.colors.text);
    try writer.writeAll(prefix);
    try setRgb(writer, settings.colors.border);
    try writer.writeAll("[");
    try drawMiniGraph(writer, graph_room - graph_inset, resource.history, resource.history_head, .{
        .idle = settings.colors.inlay_idle,
        .ramp = pressureRamp(settings.colors),
        .graphics = graphics,
    });
    try setRgb(writer, settings.colors.border);
    try writer.writeAll("]");
    try writeSpaces(writer, graph_inset);
}

fn drawPressureCurrentRow(
    writer: anytype,
    width: usize,
    resource: pressure_module.Resource,
    settings: config.Config,
) !void {
    if (!resource.available) return writeSpaces(writer, width);
    var percent_buffer: [16]u8 = undefined;
    const percent = try pressureCurrentValue(&percent_buffer, resource);
    if (width <= 12) {
        var compact_buffer: [24]u8 = undefined;
        const compact = try std.fmt.bufPrint(&compact_buffer, "Now {s}", .{percent});
        return writeCentered(writer, width, compact, settings.colors.text);
    }
    try setRgb(writer, settings.colors.text);
    try writer.writeAll("Now: ");
    try writeSpaces(writer, 6 - percent.len);
    try writer.writeAll(percent);
    try writer.writeAll(" ");
    const bar_room = width - 12;
    const bar_inset = gaugeTrailingInset(bar_room);
    try drawPressureBar(writer, bar_room - bar_inset, resource.current, settings);
    try writeSpaces(writer, bar_inset);
}

fn drawPressureRow(
    writer: anytype,
    width: usize,
    label: []const u8,
    resource: pressure_module.Resource,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    if (!resource.available) {
        var unavailable_buffer: [24]u8 = undefined;
        const unavailable = try std.fmt.bufPrint(&unavailable_buffer, "{s} unavailable", .{label});
        return writeCentered(writer, width, unavailable, settings.colors.text);
    }

    var percent_buffer: [16]u8 = undefined;
    const percent = try pressureCurrentValue(&percent_buffer, resource);
    if (width < 22) {
        var compact_buffer: [32]u8 = undefined;
        const compact = try std.fmt.bufPrint(&compact_buffer, "{s} {s}", .{ label, percent });
        return writeCentered(writer, width, compact, settings.colors.text);
    }

    try setRgb(writer, settings.colors.text);
    try writer.writeAll(label);
    try writer.writeAll(" ");
    try writeSpaces(writer, 6 - percent.len);
    try writer.writeAll(percent);
    try writer.writeAll(" ");

    const flexible_width = width - 14;
    const bar_width = @min(@as(usize, 10), @max(@as(usize, 5), flexible_width / 2));
    const graph_room = flexible_width - bar_width;
    const graph_inset = gaugeTrailingInset(graph_room);
    const graph_width = graph_room - graph_inset;
    try drawPressureBar(writer, bar_width, resource.current, settings);
    try writer.writeAll(" ");
    try setRgb(writer, settings.colors.border);
    try writer.writeAll("[");
    try drawMiniGraph(writer, graph_width, resource.history, resource.history_head, .{
        .idle = settings.colors.inlay_idle,
        .ramp = pressureRamp(settings.colors),
        .graphics = graphics,
    });
    try setRgb(writer, settings.colors.border);
    try writer.writeAll("]");
    try writeSpaces(writer, graph_inset);
}

fn gaugeTrailingInset(room: usize) usize {
    return @min(@as(usize, lower_gauge_max_inset), room -| 4);
}

fn drawPressureBar(writer: anytype, width: usize, pressure_value: f32, settings: config.Config) !void {
    try drawGradientCells(
        writer,
        width,
        pressure_value,
        settings.colors.pressure,
        settings.colors.pressure_high,
        settings.colors.mem_bar_background,
    );
}

fn formatPressurePercent(buffer: []u8, pressure_value: f32) ![]const u8 {
    const percent = std.math.clamp(pressure_value, 0, 1) * 100;
    return if (percent >= 99.95)
        std.fmt.bufPrint(buffer, "100.0%", .{})
    else if (percent >= 10)
        std.fmt.bufPrint(buffer, "{d:.1}%", .{percent})
    else
        std.fmt.bufPrint(buffer, "{d:.2}%", .{percent});
}

fn pressureActivityLabel(metric: pressure_module.Metric) []const u8 {
    return switch (metric) {
        .psi => "PSI",
        .cpu_activity => "CPU activity",
        .memory_state => "memory state",
        .disk_activity => "disk activity",
        .volume_activity => "vol activity",
    };
}

fn pressureCurrentValue(buffer: []u8, resource: pressure_module.Resource) ![]const u8 {
    return switch (resource.metric) {
        .psi, .cpu_activity => formatPressurePercent(buffer, resource.current),
        .memory_state => if (resource.native_level) |level| level.compactLabel() else "--",
        .disk_activity, .volume_activity => formatPressureRate(buffer, resource.bytes_per_second orelse return "--"),
    };
}

/// Fit the Linux card's six-cell numeric field; the visible I/O rate is the
/// measurement, while its bar/history use a separately disclosed adaptive scale.
fn formatPressureRate(buffer: []u8, bytes_per_second: f64) []const u8 {
    if (!std.math.isFinite(bytes_per_second) or bytes_per_second < 0) return "--";
    const units = [_]u8{ 'B', 'K', 'M', 'G', 'T' };
    var amount = bytes_per_second;
    var unit: usize = 0;
    while (amount >= 999.5 and unit + 1 < units.len) : (unit += 1) amount /= 1024;
    amount = @min(amount, 999);
    return if (unit > 0 and amount < 9.95)
        std.fmt.bufPrint(buffer, "{d:.1}{c}/s", .{ amount, units[unit] }) catch "--"
    else
        std.fmt.bufPrint(buffer, "{d:.0}{c}/s", .{ amount, units[unit] }) catch "--";
}

fn pressureRamp(colors: config.Colors) ColorRamp {
    return .{ .start = colors.pressure, .middle = colors.pressure_mid, .end = colors.pressure_high };
}

/// A btop-style network box with mirrored download/upload graphs and a compact,
/// bordered counter panel on the right.
pub fn network(writer: anytype, frame: NetworkFrame) !void {
    const cols = @max(frame.size.cols, 10);
    const rows = @max(frame.size.rows, 2);
    const inner_width = cols - 2;
    const inner_height = rows - 2;
    const colors = frame.settings.colors;
    var label_buffer: [12]u8 = undefined;
    const label = try std.fmt.bufPrint(&label_buffer, "{d} net", .{frame.number});
    const status = if (!frame.visible) " off " else if (frame.sample.available) " up " else " -- ";

    try setRgb(writer, colors.border);
    try writer.writeAll("╭");
    try setRgb(writer, colors.title);
    try writer.writeAll(label);
    try setRgb(writer, colors.text);
    try writer.writeAll(status);

    const interface = if (frame.sample.interface.len > 0) frame.sample.interface else "network";
    const left_width = @min(label.len + status.len, inner_width);
    const interface_room = inner_width - left_width;
    const shown_interface_len = if (interface_room > 2) @min(interface.len, interface_room - 2) else 0;
    const interface_width = if (shown_interface_len > 0) shown_interface_len + 2 else 0;
    const middle_width = inner_width - left_width - interface_width;
    const address_width = if (frame.sample.address.len + 2 <= middle_width) frame.sample.address.len + 2 else 0;
    const left_rule = (middle_width - address_width) / 2;
    try setRgb(writer, colors.border);
    try writeHorizontalLine(writer, left_rule);
    if (address_width > 0) {
        try setRgb(writer, colors.text);
        try writer.writeAll(" ");
        try writer.writeAll(frame.sample.address);
        try writer.writeAll(" ");
    }
    try setRgb(writer, colors.border);
    try writeHorizontalLine(writer, middle_width - left_rule - address_width);
    if (shown_interface_len > 0) {
        try setRgb(writer, colors.network_upload);
        try writer.writeAll(" ");
        try writer.writeAll(interface[0..shown_interface_len]);
        try writer.writeAll(" ");
    }
    try setRgb(writer, colors.border);
    try writer.writeAll("╮\n");

    if (!frame.visible) {
        try drawBottomBorder(writer, inner_width, colors.border);
        return;
    }

    if (!frame.sample.available) {
        var row: usize = 0;
        while (row < inner_height) : (row += 1) {
            try setRgb(writer, colors.border);
            try writer.writeAll("│");
            if (row == 0) {
                var unavailable_buffer: [48]u8 = undefined;
                const unavailable = try std.fmt.bufPrint(&unavailable_buffer, "{s} unavailable", .{interface});
                try writeCentered(writer, inner_width, unavailable, colors.text);
            } else {
                try writeSpaces(writer, inner_width);
            }
            try setRgb(writer, colors.border);
            try writer.writeAll("│\n");
        }
        try drawBottomBorder(writer, inner_width, colors.border);
        return;
    }

    const split = inner_width >= 33;
    const info_width = if (split) @min(@as(usize, 25), @max(@as(usize, 19), inner_width / 3)) else 0;
    const info_outer_width = info_width + if (split) @as(usize, 2) else 0;
    const graph_width = inner_width - info_outer_width;
    const download_height = divideRoundUp(inner_height, 2);
    const upload_height = inner_height - download_height;
    const upload_start = download_height;
    var row: usize = 0;
    while (row < inner_height) : (row += 1) {
        try setRgb(writer, colors.border);
        try writer.writeAll("│");
        if (row < download_height) {
            try drawNetworkGraphRow(
                writer,
                graph_width,
                download_height,
                row,
                frame.sample.download.history,
                frame.sample.history_head,
                networkDownloadRamp(colors),
                false,
                colors.inlay_idle,
                frame.graphics,
            );
        } else {
            try drawNetworkGraphRow(
                writer,
                graph_width,
                upload_height,
                row - upload_start,
                frame.sample.upload.history,
                frame.sample.history_head,
                networkUploadRamp(colors),
                true,
                colors.inlay_idle,
                frame.graphics,
            );
        }
        if (split) {
            try drawNetworkInfoPanelRow(writer, info_width, inner_height, row, frame.sample, colors);
        }
        try setRgb(writer, colors.border);
        try writer.writeAll("│\n");
    }
    try drawBottomBorder(writer, inner_width, colors.border);
}

fn drawNetworkGraphRow(
    writer: anytype,
    width: usize,
    height: usize,
    row: usize,
    history: []const f32,
    history_head: usize,
    ramp: ColorRamp,
    mirrored: bool,
    idle: Rgb,
    graphics: ?*kitty_graphics.Context,
) !void {
    try drawHistoryGraphRow(writer, width, height, row, history, history_head, mirrored, ramp, idle, graphics);
}

fn drawNetworkInfoRow(
    writer: anytype,
    width: usize,
    height: usize,
    row: usize,
    direction: network_module.Direction,
    upload: bool,
    colors: config.Colors,
) !void {
    const color = if (upload) colors.network_upload else colors.network_download;
    const line_count: usize = if (height >= 3) 3 else @min(height, 2);
    const first_row = (height - line_count) / 2;
    if (row < first_row or row >= first_row + line_count) return writeSpaces(writer, width);
    const info_row = row - first_row;

    if (info_row == 0) return writeNetworkSpeed(writer, width, if (upload) "▲" else "▼", direction.speed, color);
    if (info_row == 1 and height >= 3) {
        var rate_buffer: [24]u8 = undefined;
        var line_buffer: [32]u8 = undefined;
        const line = try std.fmt.bufPrint(&line_buffer, "Top: {s}", .{formatNetworkRate(&rate_buffer, direction.top)});
        return writeCentered(writer, width, line, colors.text);
    }
    if ((info_row == 1 and height == 2) or (info_row == 2 and height >= 3)) {
        var total_buffer: [24]u8 = undefined;
        var line_buffer: [32]u8 = undefined;
        const line = try std.fmt.bufPrint(&line_buffer, "Total: {s}", .{formatBytes(&total_buffer, direction.total)});
        return writeCentered(writer, width, line, colors.text);
    }
    try writeSpaces(writer, width);
}

fn drawNetworkInfoPanelRow(
    writer: anytype,
    width: usize,
    height: usize,
    row: usize,
    sample: network_module.Sample,
    colors: config.Colors,
) !void {
    try setRgb(writer, colors.inlay_border);
    if (row == 0) return drawNetworkInfoPanelTop(writer, width, sample.scale, colors);
    if (row + 1 == height) {
        try writer.writeAll("╰");
        try writeHorizontalLine(writer, width);
        try writer.writeAll("╯");
        return;
    }

    try writer.writeAll("│");
    const content_height = height - 2;
    const download_height = divideRoundUp(content_height, 2);
    const content_row = row - 1;
    if (content_row < download_height)
        try drawNetworkInfoRow(writer, width, download_height, content_row, sample.download, false, colors)
    else
        try drawNetworkInfoRow(writer, width, content_height - download_height, content_row - download_height, sample.upload, true, colors);
    try setRgb(writer, colors.inlay_border);
    try writer.writeAll("│");
}

fn drawNetworkInfoPanelTop(writer: anytype, width: usize, scale: f64, colors: config.Colors) !void {
    var rate_buffer: [24]u8 = undefined;
    var title_buffer: [40]u8 = undefined;
    const title = try std.fmt.bufPrint(&title_buffer, " Scale {s} ", .{formatNetworkRate(&rate_buffer, scale)});
    const shown = title[0..@min(title.len, width)];

    try setRgb(writer, colors.inlay_border);
    try writer.writeAll("╭");
    try setRgb(writer, colors.text);
    try writer.writeAll(shown);
    try setRgb(writer, colors.inlay_border);
    try writeHorizontalLine(writer, width - shown.len);
    try writer.writeAll("╮");
}

fn writeNetworkSpeed(writer: anytype, width: usize, symbol: []const u8, speed: f64, color: Rgb) !void {
    var rate_buffer: [24]u8 = undefined;
    const rate = formatNetworkRate(&rate_buffer, speed);
    const used = @min(width, rate.len + 2);
    const left = (width - used) / 2;
    try writeSpaces(writer, left);
    try setRgb(writer, color);
    if (width > 0) try writer.writeAll(symbol);
    if (width > 1) try writer.writeAll(" ");
    try setRgb(writer, color);
    if (width > 2) try writer.writeAll(rate[0..@min(rate.len, width - 2)]);
    try writeSpaces(writer, width - left - used);
}

fn formatNetworkRate(buffer: []u8, bytes_per_second: f64) []const u8 {
    const units = [_][]const u8{ "B/s", "KiB/s", "MiB/s", "GiB/s", "TiB/s" };
    var value = @max(bytes_per_second, 0);
    var unit: usize = 0;
    while (value >= 1024 and unit + 1 < units.len) : (unit += 1) value /= 1024;
    return if (unit == 0 or value >= 100)
        std.fmt.bufPrint(buffer, "{d:.0} {s}", .{ value, units[unit] }) catch "?"
    else
        std.fmt.bufPrint(buffer, "{d:.1} {s}", .{ value, units[unit] }) catch "?";
}

fn drawProcessTopBorder(writer: anytype, inner_width: usize, frame: ProcessFrame) !void {
    const colors = frame.settings.colors;
    var label_buffer: [12]u8 = undefined;
    const label = try std.fmt.bufPrint(&label_buffer, "{d} proc", .{frame.number});
    const table = frame.table;
    var status_buffer: [48]u8 = undefined;
    const status = if (!frame.visible)
        " off "
    else if (table.searching)
        try std.fmt.bufPrint(&status_buffer, " {d}/{d} ", .{ table.rowCount(), table.entries.len })
    else
        try std.fmt.bufPrint(&status_buffer, " {d} ", .{table.entries.len});

    try setRgb(writer, colors.border);
    try writer.writeAll("╭");
    try setRgb(writer, colors.title);
    try writer.writeAll(label);
    var room = inner_width - label.len;
    if (status.len <= room and (!table.searching or room - status.len >= 4)) {
        try setRgb(writer, colors.text);
        try writer.writeAll(status);
        room -= status.len;
    }
    const sort_label = processSortLabel(frame.settings.process_sort);
    const sort_width = sort_label.len + 6;
    const show_sort = room >= sort_width and (!table.searching or room - sort_width >= 20);
    if (show_sort) room -= sort_width;

    if (table.searching) {
        // Keep the input caret and newest characters visible on narrow panes.
        const hint = " Enter focus  Esc cancel ";
        const show_hint = room >= hint.len + @max(16, table.query_len + 3);
        if (show_hint) room -= hint.len;
        try setRgb(writer, colors.process_control);
        try writer.writeAll("/");
        if (room >= 5 and table.query_len + 3 > room) {
            try writer.writeAll("…");
            room -= 1;
        }
        const shown = @min(table.query_len, room -| 3);
        try setRgb(writer, colors.text);
        try writer.writeAll(table.query[table.query_len - shown .. table.query_len]);
        try setRgb(writer, colors.process_control);
        try writer.writeAll("▏");
        room -= 2 + shown;
        if (room > 0) {
            try writer.writeAll(" ");
            room -= 1;
        }
        try writeBorderDashes(writer, room, colors.border);
        if (show_hint) {
            try setRgb(writer, colors.text);
            try writer.writeAll(hint);
        }
    } else {
        const shortcut = " /";
        const action = " search ";
        const hint_width = shortcut.len + action.len;
        const show_hint = frame.visible and room >= hint_width + 4;
        try writeBorderDashes(writer, if (show_hint) room - hint_width else room, colors.border);
        if (show_hint) {
            try setRgb(writer, colors.process_control);
            try writer.writeAll(shortcut);
            try setRgb(writer, colors.text);
            try writer.writeAll(action);
        }
    }
    try setRgb(writer, colors.border);
    if (show_sort) {
        try writer.writeAll(" ");
        try setRgb(writer, colors.process);
        try writer.writeAll(sort_label);
        try writer.writeAll(" ");
        try setRgb(writer, colors.process_control);
        try writer.writeAll("<");
        try setRgb(writer, colors.border);
        try writer.writeAll("|");
        try setRgb(writer, colors.process_control);
        try writer.writeAll(">");
        try setRgb(writer, colors.border);
        try writer.writeAll(" ");
    }
    try writer.writeAll("╮\n");
}

pub fn processes(writer: anytype, frame: ProcessFrame) !void {
    const cols = @max(frame.size.cols, 10);
    const rows = @max(frame.size.rows, 2);
    const inner_width = cols - 2;
    const inner_height = rows - 2;
    const colors = frame.settings.colors;
    const table = frame.table;
    try drawProcessTopBorder(writer, inner_width, frame);

    if (!frame.visible) {
        try drawBottomBorder(writer, inner_width, colors.border);
        return;
    }

    const layout = makeProcessLayout(inner_width, frame.settings.process_cpu_graphs);
    const detail_rows: usize = if (table.selected_pid != null and inner_height >= process_detail_rows + 3) process_detail_rows else 0;
    const detail_separator_rows: usize = @intFromBool(detail_rows > 0);
    const header_row = detail_rows + detail_separator_rows;
    const list_rows = inner_height -| (header_row + 1);
    const list_start = if (table.cursor_pid != null and list_rows > 0) (table.cursor_row + 1) -| list_rows else 0;
    var row: usize = 0;
    while (row < inner_height) : (row += 1) {
        try setRgb(writer, colors.border);
        try writer.writeAll("│");
        if (layout.tiny) {
            if (row == 0)
                try writeCentered(writer, inner_width, tiny_message, colors.title)
            else
                try writeSpaces(writer, inner_width);
        } else if (detail_rows > 0 and row < detail_rows) {
            try drawProcessDetailBoxRow(
                writer,
                inner_width,
                row,
                table.entries[table.selected_index],
                frame.selected_io,
                frame.selected_history,
                frame.selected_history_head,
                frame.memory_total,
                frame.settings.*,
                frame.graphics,
            );
        } else if (detail_separator_rows > 0 and row == detail_rows) {
            try drawStippledLine(writer, inner_width, colors.border);
        } else if (row == header_row) {
            try drawProcessHeader(writer, layout, frame.settings.*);
        } else {
            const entry_index = list_start + row - header_row - 1;
            if (entry_index == 0 and table.searching and table.rowCount() == 0) {
                try writeCentered(writer, inner_width, "No matches", colors.text);
            } else if (entry_index < table.rowCount()) {
                const entry = table.entryAt(entry_index);
                try drawProcessEntry(
                    writer,
                    layout,
                    entry,
                    table.cursor_pid == entry.pid,
                    frame.settings.*,
                    frame.graphics,
                );
            } else {
                try writeSpaces(writer, inner_width);
            }
        }
        try setRgb(writer, colors.border);
        try writer.writeAll("│\n");
    }
    try drawBottomBorder(writer, inner_width, colors.border);
}

fn makeProcessLayout(width: usize, show_graph: bool) ProcessLayout {
    if (width < 22) return .{ .tiny = true };
    var layout: ProcessLayout = .{
        .pid = if (width >= 42) 7 else 6,
        .program = 8,
        .cpu = 6,
        .columns = 3,
    };
    if (width >= 32) {
        layout.memory = 7;
        layout.columns += 1;
    }
    if (show_graph and width >= 40) {
        layout.graph = 8;
        layout.columns += 1;
    }
    if (width >= 50) {
        layout.user = 7;
        layout.columns += 1;
    }
    if (width >= 58) {
        layout.command = 8;
        layout.columns += 1;
    }

    const used = processLayoutWidth(layout);
    if (used > width) return .{ .tiny = true };
    const extra = width - used;
    if (layout.command > 0) {
        layout.program += extra / 3;
        layout.command += extra - extra / 3;
    } else {
        layout.program += extra;
    }
    return layout;
}

fn processLayoutWidth(layout: ProcessLayout) usize {
    return layout.pid + layout.program + layout.command + layout.user + layout.memory + layout.graph + layout.cpu + layout.columns -| 1;
}

fn drawProcessHeader(writer: anytype, layout: ProcessLayout, settings: config.Config) !void {
    const color = settings.colors.process;
    try writeProcessCell(writer, layout.pid, "Pid", true, color);
    try writeProcessGap(writer);
    try writeProcessCell(writer, layout.program, "Program", false, color);
    if (layout.command > 0) {
        try writeProcessGap(writer);
        try writeProcessCell(writer, layout.command, "Command", false, color);
    }
    if (layout.user > 0) {
        try writeProcessGap(writer);
        try writeProcessCell(writer, layout.user, "User", false, color);
    }
    if (layout.memory > 0) {
        try writeProcessGap(writer);
        try writeProcessCell(writer, layout.memory, "MemB", true, color);
    }
    if (layout.graph > 0) {
        try writeProcessGap(writer);
        try writeProcessCell(writer, layout.graph, "", false, color);
    }
    try writeProcessGap(writer);
    try writeProcessCell(writer, layout.cpu, "Cpu%", true, color);
}

fn drawProcessEntry(
    writer: anytype,
    layout: ProcessLayout,
    entry: process_module.Entry,
    highlighted: bool,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    const text_color = if (highlighted) settings.colors.process_cursor_fg else settings.colors.text;
    const cpu_color = if (highlighted)
        settings.colors.process_cursor_fg
    else
        heatColor(entry.cpu, usageRamp(settings.colors));
    if (highlighted) try setBgRgb(writer, settings.colors.process_cursor_bg);

    var pid_buffer: [16]u8 = undefined;
    try writeProcessCell(writer, layout.pid, try std.fmt.bufPrint(&pid_buffer, "{d}", .{entry.pid}), true, text_color);
    try writeProcessGap(writer);
    try writeProcessCell(writer, layout.program, entry.name, false, cpu_color);
    if (layout.command > 0) {
        try writeProcessGap(writer);
        try writeProcessCell(writer, layout.command, entry.command, false, text_color);
    }
    if (layout.user > 0) {
        try writeProcessGap(writer);
        try writeProcessCell(writer, layout.user, entry.user, false, text_color);
    }
    if (layout.memory > 0) {
        var memory_buffer: [16]u8 = undefined;
        try writeProcessGap(writer);
        try writeProcessCell(
            writer,
            layout.memory,
            formatBytesCompact(&memory_buffer, entry.rss_bytes),
            true,
            if (highlighted) settings.colors.process_cursor_fg else settings.colors.graph,
        );
    }
    if (layout.graph > 0) {
        try writeProcessGap(writer);
        try drawProcessGraph(writer, layout.graph, entry, highlighted, settings, graphics);
    }
    var cpu_buffer: [16]u8 = undefined;
    try writeProcessGap(writer);
    try writeProcessCell(writer, layout.cpu, try formatProcessCpu(&cpu_buffer, entry.cpu), true, cpu_color);
    if (highlighted) try writer.writeAll("\x1b[49m");
}

fn drawProcessDetailBoxRow(
    writer: anytype,
    width: usize,
    row: usize,
    entry: process_module.Entry,
    io: ?process_module.IoStats,
    history: []const f32,
    history_head: usize,
    memory_total: ?u64,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    const content_width = width - 3;
    const left_width = @max(@as(usize, 8), @min(content_width / 3, content_width - 8));
    const right_width = content_width - left_width;

    if (row == 0) return drawProcessDetailTop(writer, left_width, right_width, entry, settings);
    if (row + 1 == process_detail_rows) {
        try setRgb(writer, settings.colors.inlay_border);
        try writer.writeAll("╰");
        try writeHorizontalLine(writer, left_width);
        try writer.writeAll("┴");
        try writeHorizontalLine(writer, right_width);
        return writer.writeAll("╯");
    }

    try setRgb(writer, settings.colors.inlay_border);
    try writer.writeAll("│");
    if (row == 1) {
        var cpu_buffer: [16]u8 = undefined;
        var cpu_value_buffer: [20]u8 = undefined;
        const cpu_value = try std.fmt.bufPrint(&cpu_value_buffer, "{s}%", .{try formatProcessCpu(&cpu_buffer, entry.cpu)});
        try drawProcessDetailFields(writer, left_width, &.{.{ .label = "CPU", .value = cpu_value }}, settings);
    } else {
        try drawSelectedProcessGraphRow(writer, left_width, process_detail_rows - 3, row - 2, history, history_head, settings, graphics);
    }
    try setRgb(writer, settings.colors.inlay_border);
    try writer.writeAll("│");
    try drawProcessDetailContentRow(writer, right_width, row - 1, entry, io, memory_total, settings);
    try setRgb(writer, settings.colors.inlay_border);
    try writer.writeAll("│");
}

fn drawProcessDetailTop(
    writer: anytype,
    left_width: usize,
    right_width: usize,
    entry: process_module.Entry,
    settings: config.Config,
) !void {
    var title_buffer: [96]u8 = undefined;
    const title = try std.fmt.bufPrint(&title_buffer, " {d} {s} ", .{ entry.pid, entry.name });
    const shown = title[0..@min(title.len, left_width)];
    try setRgb(writer, settings.colors.inlay_border);
    try writer.writeAll("╭");
    try setRgb(writer, settings.colors.process);
    try writer.writeAll(shown);
    try setRgb(writer, settings.colors.inlay_border);
    try writeHorizontalLine(writer, left_width - shown.len);
    try writer.writeAll("┬");
    try writeHorizontalLine(writer, right_width);
    try writer.writeAll("╮");
}

fn writeHorizontalLine(writer: anytype, width: usize) !void {
    var column: usize = 0;
    while (column < width) : (column += 1) try writer.writeAll("─");
}

fn drawStippledLine(writer: anytype, width: usize, color: Rgb) !void {
    try setRgb(writer, color);
    var column: usize = 0;
    while (column < width) : (column += 1) try writer.writeAll("┄");
}

fn drawProcessDetailContentRow(
    writer: anytype,
    width: usize,
    row: usize,
    entry: process_module.Entry,
    io: ?process_module.IoStats,
    memory_total: ?u64,
    settings: config.Config,
) !void {
    var first_buffer: [192]u8 = undefined;
    var second_buffer: [192]u8 = undefined;
    const fields: []const ProcessDetailField = switch (row) {
        0 => blk: {
            break :blk &.{
                .{ .label = "Status", .value = processStateName(entry.state) },
                .{ .label = "Elapsed", .value = try formatElapsed(&first_buffer, entry.elapsed_seconds) },
            };
        },
        1 => if (io) |totals| &.{
            .{ .label = "IO/R", .value = formatBytes(&first_buffer, totals.read_bytes) },
            .{ .label = "IO/W", .value = formatBytes(&second_buffer, totals.write_bytes) },
        } else &.{
            .{ .label = "IO/R", .value = "--" },
            .{ .label = "IO/W", .value = "--" },
        },
        2 => blk: {
            const percent = if (memory_total) |total|
                try std.fmt.bufPrint(&first_buffer, "{d}%", .{percentOf(entry.rss_bytes, total)})
            else
                "--";
            break :blk &.{
                .{ .label = "Mem", .value = percent },
                .{ .label = "RSS", .value = formatBytesCompact(&second_buffer, entry.rss_bytes) },
            };
        },
        3 => &.{.{ .label = "User", .value = entry.user }},
        4...6 => blk: {
            const command = if (entry.command.len > 0) entry.command else entry.name;
            const command_width = width -| "Cmd ".len;
            const offset = (row - 4) * command_width;
            const value = if (offset < command.len)
                command[offset..@min(command.len, offset + command_width)]
            else
                "";
            break :blk &.{.{ .label = if (row == 4) "Cmd" else "   ", .value = value }};
        },
        else => &.{},
    };
    try drawProcessDetailFields(writer, width, fields, settings);
}

const ProcessDetailField = struct {
    label: []const u8,
    value: []const u8,
};

fn drawProcessDetailFields(
    writer: anytype,
    width: usize,
    fields: []const ProcessDetailField,
    settings: config.Config,
) !void {
    var used: usize = 0;
    for (fields, 0..) |field, index| {
        if (index > 0) {
            const gap = @min(@as(usize, 3), width -| used);
            try writeSpaces(writer, gap);
            used += gap;
        }
        try setRgb(writer, settings.colors.process);
        const label_width = @min(field.label.len, width -| used);
        try writer.writeAll(field.label[0..label_width]);
        used += label_width;
        if (field.label.len > 0 and used < width) {
            try writer.writeAll(" ");
            used += 1;
        }
        try setRgb(writer, settings.colors.text);
        const value_width = @min(field.value.len, width -| used);
        try writer.writeAll(field.value[0..value_width]);
        used += value_width;
        if (used == width) break;
    }
    try writeSpaces(writer, width - used);
}

fn drawSelectedProcessGraphRow(
    writer: anytype,
    width: usize,
    height: usize,
    row: usize,
    history: []const f32,
    history_head: usize,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    try drawHistoryGraphRow(
        writer,
        width,
        height,
        row,
        history,
        history_head,
        false,
        usageRamp(settings.colors),
        settings.colors.inlay_idle,
        graphics,
    );
}

fn processStateName(state: u8) []const u8 {
    return switch (state) {
        'R' => "Running",
        'S' => "Sleeping",
        'D' => "Disk sleep",
        'Z' => "Zombie",
        'T' => "Stopped",
        't' => "Tracing",
        'I' => "Idle",
        'P' => "Parked",
        'W' => "Paging",
        else => "Unknown",
    };
}

fn formatElapsed(buffer: []u8, elapsed: u64) ![]const u8 {
    const days = elapsed / 86_400;
    const hours = elapsed / 3_600 % 24;
    const minutes = elapsed / 60 % 60;
    const seconds = elapsed % 60;
    return if (days > 0)
        std.fmt.bufPrint(buffer, "{d}d {d:0>2}:{d:0>2}:{d:0>2}", .{ days, hours, minutes, seconds })
    else
        std.fmt.bufPrint(buffer, "{d:0>2}:{d:0>2}:{d:0>2}", .{ hours, minutes, seconds });
}

fn writeProcessGap(writer: anytype) !void {
    try writer.writeAll(" ");
}

fn writeProcessCell(writer: anytype, width: usize, value: []const u8, right: bool, color: Rgb) !void {
    const shown = value[0..@min(value.len, width)];
    const padding = width - shown.len;
    try setRgb(writer, color);
    if (right) try writeSpaces(writer, padding);
    try writer.writeAll(shown);
    if (!right) try writeSpaces(writer, padding);
}

fn formatProcessCpu(buffer: []u8, usage: f32) ![]const u8 {
    const percent = std.math.clamp(usage * 100, 0, 9999);
    return if (percent >= 100)
        std.fmt.bufPrint(buffer, "{d:.0}", .{percent})
    else
        std.fmt.bufPrint(buffer, "{d:.1}", .{percent});
}

fn drawProcessGraph(
    writer: anytype,
    width: usize,
    entry: process_module.Entry,
    highlighted: bool,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    try drawMiniGraph(writer, width, entry.history, entry.history_head, .{
        .idle = settings.colors.inlay_idle,
        .ramp = usageRamp(settings.colors),
        .active_override = if (highlighted) settings.colors.process_cursor_fg else null,
        .graphics = graphics,
    });
}

fn drawMemoryFullRow(
    writer: anytype,
    width: usize,
    row: usize,
    stats: memory_module.Stats,
    activity: ?memory_module.PageActivity,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    const colors = settings.colors;
    var value_buffer: [64]u8 = undefined;
    switch (row) {
        0 => try writeMemoryValueRow(writer, width, "Total:", formatBytes(&value_buffer, stats.total), colors.title),
        1 => {
            const used = formatBytes(&value_buffer, stats.used);
            try writeMemoryUsedRow(writer, width, used, settings.memory_show_compressed, colors.text);
        },
        2 => try drawMemoryBar(writer, width, fraction(stats.used, stats.total), compressedFraction(stats, settings), colors.mem_used, colors.mem_compressed, colors.mem_bar_background, colors.text),
        3 => try writeMemoryValueRow(writer, width, "Available:", formatBytes(&value_buffer, stats.available), colors.text),
        4 => try drawMemoryBar(writer, width, fraction(stats.available, stats.total), 0, colors.mem_available, colors.mem_compressed, colors.mem_bar_background, colors.text),
        5 => try writeMemoryValueRow(writer, width, "Cached:", formatBytes(&value_buffer, stats.cached), colors.text),
        6 => try drawMemoryBar(writer, width, fraction(stats.cached, stats.total), 0, colors.mem_cached, colors.mem_compressed, colors.mem_bar_background, colors.text),
        7 => try writeMemoryValueRow(writer, width, "Free:", formatBytes(&value_buffer, stats.free), colors.text),
        8 => try drawMemoryBar(writer, width, fraction(stats.free, stats.total), 0, colors.mem_free, colors.mem_compressed, colors.mem_bar_background, colors.text),
        9 => try writeSpaces(writer, width),
        else => {
            if (settings.memory_page_activity and row == 10)
                return drawPageActivityRow(writer, width, activity, settings, graphics);
            const swap_start: usize = if (settings.memory_page_activity) 12 else 10;
            if (!settings.memory_show_swap or row < swap_start) return writeSpaces(writer, width);
            switch (row - swap_start) {
                0 => try writeMemoryValueRow(writer, width, "Swap:", formatBytes(&value_buffer, stats.swap_total), colors.title),
                1 => try writeMemoryValueRow(writer, width, "Used:", formatBytes(&value_buffer, stats.swap_used), colors.text),
                2 => try drawMemoryBar(writer, width, fraction(stats.swap_used, stats.swap_total), 0, colors.mem_swap_used, colors.mem_compressed, colors.mem_bar_background, colors.text),
                3 => try writeMemoryValueRow(writer, width, "Free:", formatBytes(&value_buffer, stats.swap_free), colors.text),
                4 => try drawMemoryBar(writer, width, fraction(stats.swap_free, stats.swap_total), 0, colors.mem_swap_free, colors.mem_compressed, colors.mem_bar_background, colors.text),
                else => try writeSpaces(writer, width),
            }
        },
    }
}

fn drawPageActivityRow(
    writer: anytype,
    width: usize,
    activity: ?memory_module.PageActivity,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    const current = activity orelse return writeCentered(writer, width, "page activity unavailable", settings.colors.text);
    if (width < 32) {
        var page_in_buffer: [16]u8 = undefined;
        var page_out_buffer: [16]u8 = undefined;
        var summary_buffer: [48]u8 = undefined;
        const summary = try std.fmt.bufPrint(&summary_buffer, "In {s} Out {s}", .{
            try formatPageRate(&page_in_buffer, current.page_in_bytes_per_second),
            try formatPageRate(&page_out_buffer, current.page_out_bytes_per_second),
        });
        return writeCentered(writer, width, summary, settings.colors.text);
    }

    const edge_padding: usize = 1;
    const middle_width: usize = 3;
    const content_width = width - edge_padding * 2 - middle_width;
    const left_width = content_width / 2;
    const right_width = content_width - left_width;
    try writeSpaces(writer, edge_padding);
    try drawPageActivityHalf(writer, left_width, "PgIn", current.page_in_bytes_per_second, current.page_in_history, current.history_head, false, settings, graphics);
    try writeSpaces(writer, 1);
    try setRgb(writer, settings.colors.border);
    try writer.writeAll("│");
    try writeSpaces(writer, 1);
    try drawPageActivityHalf(writer, right_width, "PgOut", current.page_out_bytes_per_second, current.page_out_history, current.history_head, true, settings, graphics);
    try writeSpaces(writer, edge_padding);
}

fn drawPageActivityHalf(
    writer: anytype,
    width: usize,
    label: []const u8,
    rate: f64,
    history: []const f64,
    history_head: usize,
    outbound: bool,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    var rate_buffer: [16]u8 = undefined;
    const rate_text = try formatPageRate(&rate_buffer, rate);
    const fixed_width = label.len + page_rate_width + 2;
    const label_color = settings.colors.text;
    if (width <= fixed_width) {
        var compact_buffer: [32]u8 = undefined;
        const compact = try std.fmt.bufPrint(&compact_buffer, "{s} {s}", .{ label, rate_text });
        return writeCentered(writer, width, compact, label_color);
    }

    try setRgb(writer, label_color);
    try writer.writeAll(label);
    try writer.writeAll(" ");
    try drawPageHistory(writer, width - fixed_width, history, history_head, outbound, settings, graphics);
    try writer.writeAll(" ");
    try setRgb(writer, label_color);
    try writeSpaces(writer, page_rate_width - rate_text.len);
    try writer.writeAll(rate_text);
}

fn drawPageHistory(
    writer: anytype,
    width: usize,
    history: []const f64,
    history_head: usize,
    outbound: bool,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    if (history.len == 0) return writeSpaces(writer, width);
    try drawMiniGraph(writer, width, history, history_head, .{
        .idle = settings.colors.inlay_idle,
        .ramp = if (outbound)
            .{
                .start = settings.colors.temperature,
                .middle = settings.colors.temperature_mid,
                .end = settings.colors.temperature_high,
            }
        else
            .{
                .start = settings.colors.graph,
                .middle = settings.colors.graph_mid,
                .end = settings.colors.graph_high,
            },
        .graphics = graphics,
    });
}

const MiniGraphStyle = struct {
    idle: Rgb,
    ramp: ColorRamp,
    bands: ?ColorBands = null,
    active_override: ?Rgb = null,
    graphics: ?*kitty_graphics.Context = null,
};

/// Render two chronological samples per terminal cell. Kitty graphics keeps
/// their geometry and colors independent. The Braille fallback combines both
/// dot columns into one glyph and deliberately applies one direct color to the
/// completed glyph, with no activity-based fade.
fn drawMiniGraph(
    writer: anytype,
    width: usize,
    history: anytype,
    history_head: usize,
    style: MiniGraphStyle,
) !void {
    const visible_samples = width * mini_graph.samples_per_cell;
    if (style.graphics) |graphics| {
        try graphics.beginGraph(width, 1);
        var sample_index: usize = 0;
        while (sample_index < visible_samples) : (sample_index += 1) {
            const value = mini_graph.visibleSample(history, history_head, visible_samples, sample_index);
            graphics.drawBar(sample_index, visible_samples, value.activity, style.idle, miniGraphActiveColor(value, style));
        }
        return graphics.finishGraph(writer);
    }

    var previous_color: ?Rgb = null;
    var column: usize = 0;
    while (column < width) : (column += 1) {
        const left = mini_graph.visibleSample(history, history_head, visible_samples, column * 2);
        const right = mini_graph.visibleSample(history, history_head, visible_samples, column * 2 + 1);
        try drawMiniGraphCell(writer, left, right, style, &previous_color);
    }
}

fn drawMiniGraphCell(
    writer: anytype,
    left: mini_graph.Sample,
    right: mini_graph.Sample,
    style: MiniGraphStyle,
    previous_color: *?Rgb,
) !void {
    const color = if (left.activity <= 0 and right.activity <= 0)
        style.idle
    else
        miniGraphHeatColor(@max(left.heat, right.heat), style);
    if (previous_color.* == null or !std.meta.eql(previous_color.*.?, color)) {
        try setRgb(writer, color);
        previous_color.* = color;
    }
    try writeBraille(writer, mini_graph.mask(left, right));
}

fn miniGraphActiveColor(value: mini_graph.Sample, style: MiniGraphStyle) Rgb {
    return miniGraphHeatColor(value.heat, style);
}

fn miniGraphHeatColor(heat: f32, style: MiniGraphStyle) Rgb {
    return style.active_override orelse if (style.bands) |bands|
        bandColor(heat, bands)
    else
        heatColor(heat, style.ramp);
}

fn drawBrailleHistoryRow(
    writer: anytype,
    width: usize,
    height: usize,
    row: usize,
    history: anytype,
    head: usize,
    mirrored: bool,
) !void {
    const visible_samples = width * 2;
    var column: usize = 0;
    while (column < width) : (column += 1) {
        const left = graph.visibleSample(history, head, visible_samples, column * 2);
        const right = graph.visibleSample(history, head, visible_samples, column * 2 + 1);
        const mask = if (mirrored)
            graph.brailleMaskMirrored(left, right, height, row)
        else
            graph.brailleMask(left, right, height, row);
        try writeBraille(writer, mask);
    }
}

/// Place one native image for a complete multi-row history at its first row.
/// Following rows only reserve the image's cells. The fallback keeps the
/// existing row-wise Braille renderer, so layout remains backend-independent.
fn drawHistoryGraphRow(
    writer: anytype,
    width: usize,
    height: usize,
    row: usize,
    history: anytype,
    head: usize,
    mirrored: bool,
    ramp: ColorRamp,
    idle: Rgb,
    graphics: ?*kitty_graphics.Context,
) !void {
    if (height == 0 or history.len == 0) return writeSpaces(writer, width);
    if (graphics) |native| {
        if (row > 0) return writeSpaces(writer, width);

        try native.beginGraph(width, height);
        const visible_samples = width * mini_graph.samples_per_cell;
        var sample_index: usize = 0;
        while (sample_index < visible_samples) : (sample_index += 1) {
            try native.drawGradientBar(
                sample_index,
                visible_samples,
                graph.visibleSample(history, head, visible_samples, sample_index),
                mirrored,
                idle,
                ramp.start,
                ramp.middle,
                ramp.end,
            );
        }
        return native.finishGraph(writer);
    }

    const level = if (mirrored)
        @as(f32, @floatFromInt(row + 1)) / @as(f32, @floatFromInt(height))
    else
        @as(f32, @floatFromInt(height - row)) / @as(f32, @floatFromInt(height));
    try setRgb(writer, heatColor(level, ramp));
    try drawBrailleHistoryRow(writer, width, height, row, history, head, mirrored);
}

fn formatPageRate(buffer: []u8, bytes_per_second: f64) ![]const u8 {
    const units = [_][]const u8{ "B/s", "K/s", "M/s", "G/s", "T/s" };
    var value = @max(bytes_per_second, 0);
    var unit: usize = 0;
    while (value >= 1024 and unit + 1 < units.len) : (unit += 1) value /= 1024;
    value = @min(value, 9999);
    return if (unit == 0 or value >= 100)
        std.fmt.bufPrint(buffer, "{d:.0}{s}", .{ value, units[unit] })
    else
        std.fmt.bufPrint(buffer, "{d:.1}{s}", .{ value, units[unit] });
}

fn verticalMemoryMinWidth(settings: config.Config) usize {
    return (if (settings.memory_show_swap) @as(usize, 6) else 4) * 7;
}

fn drawMemoryVerticalRow(
    writer: anytype,
    width: usize,
    height: usize,
    row: usize,
    stats: memory_module.Stats,
    activity: ?memory_module.PageActivity,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    if (row == 0) return drawMemoryVerticalHeader(writer, width, stats, settings);
    if (settings.memory_page_activity and row + 1 == height)
        return drawPageActivityRow(writer, width, activity, settings, graphics);

    const colors = settings.colors;
    const meters = [_]MemoryMeter{
        .{ .label = "Used", .bytes = stats.used, .amount = fraction(stats.used, stats.total), .compressed = compressedFraction(stats, settings), .color = colors.mem_used },
        .{ .label = "Avail", .bytes = stats.available, .amount = fraction(stats.available, stats.total), .color = colors.mem_available },
        .{ .label = "Cached", .bytes = stats.cached, .amount = fraction(stats.cached, stats.total), .color = colors.mem_cached },
        .{ .label = "Free", .bytes = stats.free, .amount = fraction(stats.free, stats.total), .color = colors.mem_free },
        .{ .label = "SwUsed", .bytes = stats.swap_used, .amount = fraction(stats.swap_used, stats.swap_total), .color = colors.mem_swap_used },
        .{ .label = "SwFree", .bytes = stats.swap_free, .amount = fraction(stats.swap_free, stats.swap_total), .color = colors.mem_swap_free },
    };
    const count: usize = if (settings.memory_show_swap) meters.len else 4;
    const graph_height = height - if (settings.memory_page_activity) @as(usize, 5) else 4;

    for (meters[0..count], 0..) |meter, index| {
        const cell_width = ((index + 1) * width / count) - (index * width / count);
        if (row <= graph_height) {
            try drawMemoryVerticalCell(writer, cell_width, graph_height, row - 1, meter, colors);
        } else switch (row - graph_height - 1) {
            0 => {
                var buffer: [8]u8 = undefined;
                try writeCentered(writer, cell_width, try std.fmt.bufPrint(&buffer, "{d}%", .{percentOf(meter.bytes, if (index < 4) stats.total else stats.swap_total)}), colors.text);
            },
            1 => if (index == 0 and settings.memory_show_compressed)
                try writeCenteredMemoryUsedLabel(writer, cell_width, colors.text)
            else
                try writeCentered(writer, cell_width, meter.label, colors.text),
            2 => {
                var buffer: [16]u8 = undefined;
                try writeCentered(writer, cell_width, formatBytesCompact(&buffer, meter.bytes), colors.text);
            },
            else => try writeSpaces(writer, cell_width),
        }
    }
}

fn writeCenteredMemoryUsedLabel(writer: anytype, width: usize, color: Rgb) !void {
    const label = "Used (comp)";
    if (width < label.len) return writeCentered(writer, width, "Used", color);
    const left = (width - label.len) / 2;
    try writeSpaces(writer, left);
    try setRgb(writer, color);
    try writer.writeAll("Used \x1b[2m(comp)\x1b[22m");
    try writeSpaces(writer, width - left - label.len);
}

fn drawMemoryVerticalHeader(writer: anytype, width: usize, stats: memory_module.Stats, settings: config.Config) !void {
    var total_value_buffer: [24]u8 = undefined;
    var total_buffer: [40]u8 = undefined;
    const total = try std.fmt.bufPrint(&total_buffer, "Total: {s}", .{formatBytes(&total_value_buffer, stats.total)});

    var swap_value_buffer: [24]u8 = undefined;
    var swap_buffer: [40]u8 = undefined;
    const swap = if (settings.memory_show_swap)
        try std.fmt.bufPrint(&swap_buffer, "Swap: {s}", .{formatBytes(&swap_value_buffer, stats.swap_total)})
    else
        "";

    if (total.len + swap.len > width) return writeCentered(writer, width, total, settings.colors.title);
    try setRgb(writer, settings.colors.title);
    try writer.writeAll(total);

    const gap = width - total.len - swap.len;
    try writeSpaces(writer, gap);
    if (swap.len > 0) {
        try setRgb(writer, settings.colors.title);
        try writer.writeAll(swap);
    }
}

fn drawMemoryVerticalCell(writer: anytype, width: usize, height: usize, row: usize, meter: MemoryMeter, colors: config.Colors) !void {
    const bar_width = @max(@as(usize, 1), width * 2 / 3);
    const left = (width - bar_width) / 2;
    try writeSpaces(writer, left);

    const counts = memoryBarCounts(height, meter.amount, meter.compressed);
    const level = height - row - 1;
    try setRgb(writer, if (level < counts.normal)
        meter.color
    else if (level < counts.normal + counts.compressed)
        colors.mem_compressed
    else
        colors.mem_bar_background);
    var column: usize = 0;
    while (column < bar_width) : (column += 1) try writer.writeAll("█");
    try writeSpaces(writer, width - left - bar_width);
}

fn drawMemoryCompactRow(
    writer: anytype,
    width: usize,
    row: usize,
    stats: memory_module.Stats,
    activity: ?memory_module.PageActivity,
    stack_page_activity: bool,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    const colors = settings.colors;
    if (row <= 4) return switch (row) {
        0 => {
            var buffer: [24]u8 = undefined;
            try writeMemoryValueRow(writer, width, "Total:", formatBytes(&buffer, stats.total), colors.title);
        },
        1 => try drawMemoryCompactMeter(writer, width, "Used", settings.memory_show_compressed, stats.used, fraction(stats.used, stats.total), compressedFraction(stats, settings), colors.mem_used, settings),
        2 => try drawMemoryCompactMeter(writer, width, "Available", false, stats.available, fraction(stats.available, stats.total), 0, colors.mem_available, settings),
        3 => try drawMemoryCompactMeter(writer, width, "Cached", false, stats.cached, fraction(stats.cached, stats.total), 0, colors.mem_cached, settings),
        4 => try drawMemoryCompactMeter(writer, width, "Free", false, stats.free, fraction(stats.free, stats.total), 0, colors.mem_free, settings),
        else => unreachable,
    };

    if (settings.memory_page_activity) {
        if (stack_page_activity) {
            if (row == 6) return drawPageActivitySingleRow(writer, width, activity, false, settings, graphics);
            if (row == 7) return drawPageActivitySingleRow(writer, width, activity, true, settings, graphics);
        } else if (row == 6) return drawPageActivityRow(writer, width, activity, settings, graphics);
        const swap_row: usize = if (stack_page_activity) 9 else 8;
        if (settings.memory_show_swap and row == swap_row)
            return drawMemoryCompactMeter(writer, width, "Swap used", false, stats.swap_used, fraction(stats.swap_used, stats.swap_total), 0, colors.mem_swap_used, settings);
    } else if (settings.memory_show_swap and row == 5) {
        return drawMemoryCompactMeter(writer, width, "Swap used", false, stats.swap_used, fraction(stats.swap_used, stats.swap_total), 0, colors.mem_swap_used, settings);
    }
    return writeSpaces(writer, width);
}

fn drawPageActivitySingleRow(
    writer: anytype,
    width: usize,
    activity: ?memory_module.PageActivity,
    outbound: bool,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    const current = activity orelse return writeCentered(writer, width, "page activity unavailable", settings.colors.text);
    const edge_padding: usize = @intFromBool(width > 2);
    try writeSpaces(writer, edge_padding);
    try drawPageActivityHalf(
        writer,
        width - edge_padding * 2,
        if (outbound) "PgOut" else "PgIn",
        if (outbound) current.page_out_bytes_per_second else current.page_in_bytes_per_second,
        if (outbound) current.page_out_history else current.page_in_history,
        current.history_head,
        outbound,
        settings,
        graphics,
    );
    try writeSpaces(writer, edge_padding);
}

fn drawMemorySummaryRow(writer: anytype, width: usize, row: usize, stats: memory_module.Stats, settings: config.Config) !void {
    if (row > 0) return writeSpaces(writer, width);
    var buffer: [80]u8 = undefined;
    const summary = if (settings.memory_show_compressed and settings.memory_show_swap)
        try std.fmt.bufPrint(&buffer, "RAM {d}%  C {d}%  Swap {d}%", .{
            percentOf(stats.used, stats.total),
            percentOf(stats.compressed, stats.total),
            percentOf(stats.swap_used, stats.swap_total),
        })
    else if (settings.memory_show_compressed)
        try std.fmt.bufPrint(&buffer, "RAM {d}%  C {d}%", .{
            percentOf(stats.used, stats.total),
            percentOf(stats.compressed, stats.total),
        })
    else if (settings.memory_show_swap)
        try std.fmt.bufPrint(&buffer, "RAM {d}%  Swap {d}%", .{
            percentOf(stats.used, stats.total),
            percentOf(stats.swap_used, stats.swap_total),
        })
    else
        try std.fmt.bufPrint(&buffer, "RAM {d}%", .{percentOf(stats.used, stats.total)});
    try writeCentered(writer, width, summary, settings.colors.text);
}

fn drawMemoryTinyRow(
    writer: anytype,
    width: usize,
    row: usize,
    stats: memory_module.Stats,
    activity: ?memory_module.PageActivity,
    settings: config.Config,
    graphics: ?*kitty_graphics.Context,
) !void {
    return switch (row) {
        0 => drawMemorySummaryRow(writer, width, 0, stats, settings),
        1 => drawPageActivitySingleRow(writer, width, activity, false, settings, graphics),
        2 => drawPageActivitySingleRow(writer, width, activity, true, settings, graphics),
        3 => blk: {
            var buffer: [24]u8 = undefined;
            break :blk writeMemoryValueRow(writer, width, "Free:", formatBytes(&buffer, stats.free), settings.colors.mem_free);
        },
        else => writeSpaces(writer, width),
    };
}

fn drawMemoryCompactMeter(
    writer: anytype,
    width: usize,
    label: []const u8,
    show_compressed_label: bool,
    bytes: u64,
    amount: f32,
    compressed: f32,
    color: Rgb,
    settings: config.Config,
) !void {
    var value_buffer: [16]u8 = undefined;
    const value = formatBytesCompact(&value_buffer, bytes);
    const fixed_width = memory_compact_label_width + memory_compact_value_width + 6;
    const bar_width = if (width > fixed_width) width - fixed_width else 0;

    try writeMemoryCompactLabel(writer, label, show_compressed_label, settings.colors.text);
    const shown_value = value[value.len - @min(value.len, memory_compact_value_width) ..];
    try setRgb(writer, settings.colors.text);
    try writeSpaces(writer, memory_compact_value_width - shown_value.len);
    try writer.writeAll(shown_value);
    try writer.writeAll(" ");
    try drawMemoryBarCells(writer, bar_width, amount, compressed, color, settings.colors.mem_compressed, settings.colors.mem_bar_background);
    try writer.writeAll(" ");
    try writePercent(writer, amount);
}

fn writeMemoryCompactLabel(writer: anytype, label: []const u8, show_compressed: bool, color: Rgb) !void {
    try setRgb(writer, color);
    if (show_compressed) {
        try writer.writeAll("Used ");
        try writer.writeAll("\x1b[2m(comp)\x1b[22m");
        return;
    }
    const shown = label[0..@min(label.len, memory_compact_label_width)];
    try writer.writeAll(shown);
    try writeSpaces(writer, memory_compact_label_width - shown.len);
}

fn writeMemoryValueRow(writer: anytype, width: usize, label: []const u8, value: []const u8, color: Rgb) !void {
    try setRgb(writer, color);
    const shown_label = label[0..@min(label.len, width)];
    try writer.writeAll(shown_label);
    if (shown_label.len == width) return;
    const available = width - shown_label.len;
    const shown_value = value[0..@min(value.len, available)];
    try writeSpaces(writer, available - shown_value.len);
    try writer.writeAll(shown_value);
}

fn writeMemoryUsedRow(writer: anytype, width: usize, used: []const u8, show_compressed: bool, color: Rgb) !void {
    const label_width: usize = if (show_compressed) "Used (comp):".len else "Used:".len;
    if (width <= label_width or used.len > width - label_width)
        return writeMemoryValueRow(writer, width, "Used:", used, color);
    try setRgb(writer, color);
    try writer.writeAll("Used");
    if (show_compressed) try writer.writeAll(" \x1b[2m(comp)\x1b[22m");
    try writer.writeAll(":");
    try writeSpaces(writer, width - label_width - used.len);
    try writer.writeAll(used);
}

fn drawMemoryBar(writer: anytype, width: usize, amount: f32, compressed: f32, color: Rgb, compressed_color: Rgb, background: Rgb, text: Rgb) !void {
    if (width < 5) return writeSpaces(writer, width);
    const bar_width = width - 5;
    try drawMemoryBarCells(writer, bar_width, amount, compressed, color, compressed_color, background);
    try writer.writeAll(" ");
    try setRgb(writer, text);
    try writePercent(writer, amount);
}

fn drawMemoryBarCells(writer: anytype, width: usize, amount: f32, compressed: f32, color: Rgb, compressed_color: Rgb, background: Rgb) !void {
    const counts = memoryBarCounts(width, amount, compressed);

    try setRgb(writer, color);
    var column: usize = 0;
    while (column < counts.normal) : (column += 1) try writer.writeAll("■");
    try setRgb(writer, compressed_color);
    while (column < counts.normal + counts.compressed) : (column += 1) try writer.writeAll("■");
    try setRgb(writer, background);
    while (column < width) : (column += 1) try writer.writeAll("■");
}

const MemoryBarCounts = struct { normal: usize, compressed: usize };

fn memoryBarCounts(width: usize, amount: f32, compressed: f32) MemoryBarCounts {
    const filled: usize = @intFromFloat(@round(std.math.clamp(amount, 0, 1) * @as(f32, @floatFromInt(width))));
    var compressed_cells: usize = @intFromFloat(@round(std.math.clamp(compressed, 0, amount) * @as(f32, @floatFromInt(width))));
    if (compressed > 0 and compressed_cells == 0 and filled > 0) compressed_cells = 1;
    compressed_cells = @min(compressed_cells, filled);
    return .{ .normal = filled - compressed_cells, .compressed = compressed_cells };
}

fn compressedFraction(stats: memory_module.Stats, settings: config.Config) f32 {
    return if (settings.memory_show_compressed) fraction(@min(stats.compressed, stats.used), stats.total) else 0;
}

fn fraction(value: u64, total: u64) f32 {
    if (total == 0) return 0;
    return std.math.clamp(@as(f32, @floatFromInt(value)) / @as(f32, @floatFromInt(total)), 0, 1);
}

fn percentOf(value: u64, total: u64) u8 {
    return @intFromFloat(@round(fraction(value, total) * 100));
}

fn formatBytes(buffer: []u8, bytes: u64) []const u8 {
    return formatBytesSeparated(buffer, bytes, " ");
}

fn formatBytesSeparated(buffer: []u8, bytes: u64, separator: []const u8) []const u8 {
    const units = [_][]const u8{ "B", "KiB", "MiB", "GiB", "TiB" };
    var value: f64 = @floatFromInt(bytes);
    var unit: usize = 0;
    while (value >= 1024 and unit + 1 < units.len) : (unit += 1) value /= 1024;
    return std.fmt.bufPrint(buffer, "{d:.1}{s}{s}", .{ value, separator, units[unit] }) catch "?";
}

fn formatBytesCompact(buffer: []u8, bytes: u64) []const u8 {
    const units = "BKMGT";
    var value: f64 = @floatFromInt(bytes);
    var unit: usize = 0;
    while (value >= 1024 and unit + 1 < units.len) : (unit += 1) value /= 1024;
    return std.fmt.bufPrint(buffer, "{d:.1}{c}", .{ value, units[unit] }) catch "?";
}

fn writeCentered(writer: anytype, width: usize, value: []const u8, color: Rgb) !void {
    const shown = value[0..@min(value.len, width)];
    const left = (width - shown.len) / 2;
    try writeSpaces(writer, left);
    try setRgb(writer, color);
    try writer.writeAll(shown);
    try writeSpaces(writer, width - left - shown.len);
}

fn drawAggregateRow(
    writer: anytype,
    frame: CpuFrame,
    height: usize,
    row: usize,
    width: usize,
) !void {
    if (frame.graphics != null)
        return drawHistoryGraphRow(
            writer,
            width,
            height,
            row,
            frame.history,
            frame.history_head,
            false,
            usageRamp(frame.settings.colors),
            frame.settings.colors.inlay_idle,
            frame.graphics,
        );

    if (frame.settings.cpu_graph == .braille)
        return drawBrailleHistoryRow(writer, width, height, row, frame.history, frame.history_head, false);

    var column: usize = 0;
    while (column < width) : (column += 1) {
        try writer.writeAll(blockFor(
            graph.visibleSample(frame.history, frame.history_head, width, column),
            height,
            row,
        ));
    }
}

fn makeCoreLayout(frame: CpuFrame, inner_width: usize, graph_height: usize) CoreLayout {
    if (!frame.settings.core_inlay or frame.core_usage.len == 0 or frame.core_history_len == 0) return .{};
    if (graph_height < 5 or inner_width <= min_aggregate_width + min_line_width) {
        return tinyCoreLayout(inner_width, graph_height);
    }

    const max_content_rows = graph_height - 4; // title, total bar, footer, bottom border
    const columns = divideRoundUp(frame.core_usage.len, max_content_rows);
    const rows_per_column = divideRoundUp(frame.core_usage.len, columns);
    const label_width = @max(@as(usize, 3), 1 + decimalDigits(frame.core_usage.len - 1));
    const percent_width: usize = if (frame.settings.inlay_percent == .right) 5 else 0;
    const column_gap: usize = 2;
    const aggregate_limit = inner_width - min_aggregate_width;
    const half_limit = divideRoundUp(inner_width, 2);
    const allowed_width = @min(aggregate_limit, half_limit);

    var line_width = @min(frame.settings.inlay_line_w, frame.core_history_len);
    var cell_width = label_width + 1 + line_width + percent_width;
    var content_width = columns * cell_width + (columns - 1) * column_gap;
    var minimum_outer_width = @max(content_width + 2, min_bar_outer_width);
    while (minimum_outer_width > allowed_width and line_width > min_line_width) {
        line_width -= 1;
        cell_width = label_width + 1 + line_width + percent_width;
        content_width = columns * cell_width + (columns - 1) * column_gap;
        minimum_outer_width = @max(content_width + 2, min_bar_outer_width);
    }

    const outer_height = rows_per_column + 4;
    if (minimum_outer_width > allowed_width or outer_height > graph_height) {
        return tinyCoreLayout(inner_width, graph_height);
    }

    const preferred_width = divideRoundUp(inner_width * frame.settings.inlay_width_percent, 100);
    const outer_width = @max(minimum_outer_width, @min(preferred_width, allowed_width));
    const width_per_cell = (outer_width - 2 - (columns - 1) * column_gap) / columns;
    const fixed_cell_width = label_width + 1 + percent_width;
    line_width = @min(frame.core_history_len, width_per_cell - fixed_cell_width);
    cell_width = fixed_cell_width + line_width;
    content_width = columns * cell_width + (columns - 1) * column_gap;
    const left_padding = (outer_width - content_width - 2) / 2;

    const top = (graph_height - outer_height) / 2;
    return .{
        .visible = true,
        .left = inner_width - outer_width,
        .top = top,
        .outer_width = outer_width,
        .outer_height = outer_height,
        .rows_per_column = rows_per_column,
        .columns = columns,
        .label_width = label_width,
        .line_width = line_width,
        .cell_width = cell_width,
        .left_padding = left_padding,
    };
}

fn tinyCoreLayout(inner_width: usize, graph_height: usize) CoreLayout {
    if (inner_width == 0 or graph_height == 0) return .{};
    const width = @min(inner_width, @max(tiny_message.len, divideRoundUp(inner_width, 3)));
    const top = (graph_height - 1) / 2;
    return .{
        .visible = true,
        .tiny = true,
        .left = inner_width - width,
        .top = top,
        .outer_width = width,
        .outer_height = 1,
    };
}

fn drawCorePanelRow(writer: anytype, frame: CpuFrame, layout: CoreLayout, row: usize) !void {
    if (layout.tiny) {
        const shown = @min(tiny_message.len, layout.outer_width);
        const left_pad = (layout.outer_width - shown) / 2;
        try writeSpaces(writer, left_pad);
        try setRgb(writer, frame.settings.colors.inlay_graph);
        try writer.writeAll(tiny_message[0..shown]);
        try writeSpaces(writer, layout.outer_width - shown - left_pad);
        return;
    }

    try setRgb(writer, frame.settings.colors.inlay_border);
    if (row == 0) {
        try drawPanelTitle(writer, frame, layout.outer_width);
        return;
    }
    if (row == 1) {
        try drawTotalBarRow(writer, frame, layout);
        return;
    }
    if (row + 1 == layout.outer_height) {
        try writer.writeAll("╰");
        var position: usize = 0;
        while (position < layout.outer_width - 2) : (position += 1) try writer.writeAll("─");
        try writer.writeAll("╯");
        return;
    }
    if (row + 2 == layout.outer_height) {
        try drawPanelFooter(writer, frame, layout.outer_width);
        return;
    }

    try writer.writeAll("│");
    try writeSpaces(writer, layout.left_padding);
    const core_row = row - 2;
    var core_column: usize = 0;
    while (core_column < layout.columns) : (core_column += 1) {
        if (core_column > 0) try writeSpaces(writer, 2);
        const core_index = core_column * layout.rows_per_column + core_row;
        if (core_index < frame.core_usage.len) {
            try drawCoreEntry(writer, frame, layout, core_index);
        } else {
            try writeSpaces(writer, layout.cell_width);
        }
    }
    const used_width = layout.left_padding + layout.columns * layout.cell_width + (layout.columns - 1) * 2;
    try writeSpaces(writer, layout.outer_width - 2 - used_width);
    try setRgb(writer, frame.settings.colors.inlay_border);
    try writer.writeAll("│");
}

fn drawPanelFooter(writer: anytype, frame: CpuFrame, width: usize) !void {
    const inner_width = width - 2;
    var power_buffer: [16]u8 = undefined;
    const power_value = try formatPower(&power_buffer, frame.power_watts, frame.power_permission_denied);
    var load_buffer: [32]u8 = undefined;
    var load_value = try formatLoad(&load_buffer, frame.load_average, false);
    var power_label: []const u8 = " Pwr ";
    var load_label: []const u8 = "Load ";

    if (power_label.len + power_value.len + load_label.len + load_value.len > inner_width) {
        power_label = " ";
        load_label = "L ";
        load_value = try formatLoad(&load_buffer, frame.load_average, true);
    }

    const left_width = power_label.len + power_value.len;
    const right_width = load_label.len + load_value.len;
    const gap = inner_width - @min(inner_width, left_width + right_width);
    const colors = frame.settings.colors;

    try writer.writeAll("│");
    try setRgb(writer, colors.inlay_label);
    try writer.writeAll(power_label);
    try setRgb(writer, colors.temperature_mid);
    try writer.writeAll(power_value);
    try writeSpaces(writer, gap);
    try setRgb(writer, colors.inlay_label);
    try writer.writeAll(load_label);
    try setRgb(writer, colors.graph_mid);
    try writer.writeAll(load_value);
    try setRgb(writer, colors.inlay_border);
    try writer.writeAll("│");
}

fn formatPower(buffer: []u8, watts: ?f32, permission_denied: bool) ![]const u8 {
    if (watts == null) return if (permission_denied) "denied" else "--W";
    return std.fmt.bufPrint(buffer, "{d:.1}W", .{std.math.clamp(watts.?, 0, 999.9)});
}

fn formatLoad(buffer: []u8, load: ?cpu_module.LoadAverage, compact: bool) ![]const u8 {
    const value = load orelse return if (compact) "--" else "-- -- --";
    if (compact) return std.fmt.bufPrint(buffer, "{d:.2}", .{std.math.clamp(value.one, 0, 999.99)});
    return std.fmt.bufPrint(buffer, "{d:.2} {d:.2} {d:.2}", .{
        std.math.clamp(value.one, 0, 999.99),
        std.math.clamp(value.five, 0, 999.99),
        std.math.clamp(value.fifteen, 0, 999.99),
    });
}

fn drawPanelTitle(writer: anytype, frame: CpuFrame, width: usize) !void {
    const model = if (frame.cpu_model.len > 0) frame.cpu_model else "CPU";
    const inner_width = width - 2;
    var frequency_buffer: [32]u8 = undefined;
    const frequency = if (frame.frequency_range) |range|
        try formatFrequency(&frequency_buffer, range, frame.settings.frequency_unit)
    else
        "";
    const right_width = if (frequency.len > 0) frequency.len + 2 else 0;
    const model_room = inner_width - @min(inner_width, right_width);
    const shown = if (model_room >= 2) @min(model.len, model_room - 2) else 0;
    const left_width = shown + @min(@as(usize, 2), model_room);

    try writer.writeAll("╭");
    try setRgb(writer, frame.settings.colors.title);
    if (model_room >= 1) try writer.writeAll(" ");
    if (shown > 0) try writer.writeAll(model[0..shown]);
    if (model_room >= 2) try writer.writeAll(" ");
    try setRgb(writer, frame.settings.colors.inlay_border);
    var position: usize = left_width;
    while (position < inner_width - right_width) : (position += 1) try writer.writeAll("─");
    if (right_width > 0) {
        try setRgb(writer, frame.settings.colors.graph_mid);
        try writer.writeAll(" ");
        try writer.writeAll(frequency);
        try writer.writeAll(" ");
    }
    try setRgb(writer, frame.settings.colors.inlay_border);
    try writer.writeAll("╮");
}

fn formatFrequency(buffer: []u8, range: cpu_module.FrequencyRange, unit: config.FrequencyUnit) ![]const u8 {
    return switch (unit) {
        .mhz => std.fmt.bufPrint(buffer, "{d}-{d}MHz", .{
            @as(u32, @intFromFloat(@round(@max(range.min_mhz, 0)))),
            @as(u32, @intFromFloat(@round(@max(range.max_mhz, 0)))),
        }),
        .ghz => std.fmt.bufPrint(buffer, "{d:.2}-{d:.2}GHz", .{
            @max(range.min_mhz, 0) / 1000.0,
            @max(range.max_mhz, 0) / 1000.0,
        }),
    };
}

fn drawTotalBarRow(writer: anytype, frame: CpuFrame, layout: CoreLayout) !void {
    const usage = std.math.clamp(frame.usage, 0, 1);
    const meter_width = layout.outer_width - 17; // borders and fixed labels/gaps
    const temperature_width = meter_width / 2;
    const usage_width = meter_width - temperature_width;
    const temperature_ratio = temperatureRatio(frame.temperature_celsius, frame.settings.*);
    const colors = frame.settings.colors;
    const cpu_ramp = usageRamp(colors);
    const temperature_color = temperatureColor(temperature_ratio, frame.settings.*);

    try setRgb(writer, colors.inlay_border);
    try writer.writeAll("│");
    if (frame.temperature_celsius != null) {
        try setRgb(writer, temperature_color);
    } else {
        try setRgb(writer, colors.inlay_label);
    }
    try writeTemperature(writer, frame.temperature_celsius, frame.settings.temperature_unit);
    try writer.writeAll(" ");
    if (frame.settings.temperature_bar_gradient) {
        switch (frame.settings.inlay_cpu_bar) {
            .line => try drawLineBarGradient(writer, temperature_ratio, temperature_width, usageRamp(colors), false, colors.inlay_idle),
            .blocks => try drawBlockBarGradient(writer, temperature_ratio, temperature_width, usageRamp(colors), false, colors.inlay_idle),
        }
    } else switch (frame.settings.inlay_cpu_bar) {
        .line => try drawLineBarColor(writer, temperature_ratio, temperature_width, temperature_color, colors.inlay_idle),
        .blocks => try drawBlockBarColor(writer, temperature_ratio, temperature_width, temperature_color, colors.inlay_idle),
    }
    try setRgb(writer, colors.inlay_label);
    try writer.writeAll(" CPU ");
    switch (frame.settings.inlay_cpu_bar) {
        .line => try drawLineBar(writer, usage, usage_width, cpu_ramp, colors.inlay_idle),
        .blocks => try drawBlockBar(writer, usage, usage_width, cpu_ramp, colors.inlay_idle),
    }
    try writer.writeAll(" ");
    try setRgb(writer, colors.inlay_percent);
    try writePercent(writer, usage);
    try setRgb(writer, colors.inlay_border);
    try writer.writeAll("│");
}

fn temperatureRatio(celsius: ?f32, settings: config.Config) f32 {
    const value = temperatureInUnit(celsius orelse return 0, settings.temperature_unit);
    return std.math.clamp(
        (value - settings.cpu_temp_cold) / (settings.cpu_temp_critical - settings.cpu_temp_cold),
        0,
        1,
    );
}

fn temperatureInUnit(celsius: f32, unit: config.TemperatureUnit) f32 {
    return switch (unit) {
        .fahrenheit => celsius * 9.0 / 5.0 + 32.0,
        .celsius => celsius,
        .kelvin => celsius + 273.15,
    };
}

fn writeTemperature(writer: anytype, celsius: ?f32, unit: config.TemperatureUnit) !void {
    const suffix: u8 = switch (unit) {
        .fahrenheit => 'F',
        .celsius => 'C',
        .kelvin => 'K',
    };
    if (celsius == null) {
        try writer.writeAll(" --");
        try writer.writeByte(suffix);
        return;
    }

    const converted = temperatureInUnit(celsius.?, unit);
    const rounded: i16 = @intFromFloat(@round(std.math.clamp(converted, -99, 999)));
    var buffer: [8]u8 = undefined;
    const text = try std.fmt.bufPrint(&buffer, "{d}{c}", .{ rounded, suffix });
    try writeSpaces(writer, 4 - text.len);
    try writer.writeAll(text);
}

fn drawLineBar(writer: anytype, usage: f32, width: usize, ramp: ColorRamp, idle: Rgb) !void {
    return drawLineBarColor(writer, usage, width, heatColor(usage, ramp), idle);
}

fn drawLineBarColor(writer: anytype, usage: f32, width: usize, active: Rgb, idle: Rgb) !void {
    const filled: usize = @intFromFloat(@round(usage * @as(f32, @floatFromInt(width))));
    try setRgb(writer, active);
    var column: usize = 0;
    while (column < filled) : (column += 1) try writer.writeAll("▄");
    try setRgb(writer, idle);
    while (column < width) : (column += 1) try writer.writeAll("▄");
}

fn drawBlockBar(writer: anytype, usage: f32, width: usize, ramp: ColorRamp, idle: Rgb) !void {
    return drawBlockBarColor(writer, usage, width, heatColor(usage, ramp), idle);
}

fn drawBlockBarColor(writer: anytype, usage: f32, width: usize, active: Rgb, idle: Rgb) !void {
    const scaled = usage * @as(f32, @floatFromInt(width));
    const full: usize = @intFromFloat(@floor(scaled));
    const partial: usize = if (full < width)
        @min(@as(usize, 7), @as(usize, @intFromFloat(@floor((scaled - @floor(scaled)) * 8.0))))
    else
        0;
    try setRgb(writer, active);
    var column: usize = 0;
    while (column < full) : (column += 1) try writer.writeAll("█");
    if (partial > 0) try writer.writeAll(horizontal_blocks[partial]);
    try setRgb(writer, idle);
    column = full + @intFromBool(partial > 0);
    while (column < width) : (column += 1) try writer.writeAll("█");
}

fn drawLineBarGradient(
    writer: anytype,
    usage: f32,
    width: usize,
    ramp: ColorRamp,
    reversed: bool,
    idle: Rgb,
) !void {
    const filled: usize = @intFromFloat(@round(std.math.clamp(usage, 0, 1) * @as(f32, @floatFromInt(width))));
    var previous_color: ?Rgb = null;
    var column: usize = 0;
    while (column < filled) : (column += 1) {
        try setRgbIfChanged(writer, gradientCellColor(column, width, ramp, reversed), &previous_color);
        try writer.writeAll("▄");
    }
    try setRgb(writer, idle);
    while (column < width) : (column += 1) try writer.writeAll("▄");
}

fn drawBlockBarGradient(
    writer: anytype,
    usage: f32,
    width: usize,
    ramp: ColorRamp,
    reversed: bool,
    idle: Rgb,
) !void {
    const scaled = std.math.clamp(usage, 0, 1) * @as(f32, @floatFromInt(width));
    const full: usize = @intFromFloat(@floor(scaled));
    const partial: usize = if (full < width)
        @min(@as(usize, 7), @as(usize, @intFromFloat(@floor((scaled - @floor(scaled)) * 8.0))))
    else
        0;
    var previous_color: ?Rgb = null;
    var column: usize = 0;
    while (column < full) : (column += 1) {
        try setRgbIfChanged(writer, gradientCellColor(column, width, ramp, reversed), &previous_color);
        try writer.writeAll("█");
    }
    if (partial > 0) {
        try setRgbIfChanged(writer, gradientCellColor(column, width, ramp, reversed), &previous_color);
        try writer.writeAll(horizontal_blocks[partial]);
        column += 1;
    }
    try setRgb(writer, idle);
    while (column < width) : (column += 1) try writer.writeAll("█");
}

fn drawCoreEntry(writer: anytype, frame: CpuFrame, layout: CoreLayout, core_index: usize) !void {
    var label_buffer: [24]u8 = undefined;
    const label = try std.fmt.bufPrint(&label_buffer, "C{d}", .{core_index});
    try setRgb(writer, frame.settings.colors.inlay_label);
    try writer.writeAll(label);
    try writeSpaces(writer, layout.label_width - label.len);
    try writer.writeAll(" ");

    const base = core_index * frame.core_history_len;
    const end = @min(base + frame.core_history_len, frame.core_history.len);
    const history = if (base < end) frame.core_history[base..end] else &.{};
    try drawCoreMiniGraph(
        writer,
        layout.line_width,
        history,
        frame.core_history_head,
        frame,
    );

    if (frame.settings.inlay_percent == .right) {
        try writer.writeAll(" ");
        try setRgb(writer, corePercentColor(frame.core_usage[core_index], frame.settings.*));
        try writePercent(writer, frame.core_usage[core_index]);
    }
}

fn drawCoreMiniGraph(
    writer: anytype,
    width: usize,
    history: []const f32,
    history_head: usize,
    frame: CpuFrame,
) !void {
    const style: MiniGraphStyle = .{
        .idle = frame.settings.colors.inlay_idle,
        .ramp = if (frame.settings.inlay_heat_source == .temperature and frame.settings.temperature_bar_gradient)
            usageRamp(frame.settings.colors)
        else
            coreRamp(frame.settings.*),
        .bands = if (frame.settings.inlay_heat_source == .temperature and !frame.settings.temperature_bar_gradient)
            temperatureColorBands(frame.settings.*)
        else
            null,
        .graphics = frame.graphics,
    };
    const visible_samples = width * mini_graph.samples_per_cell;
    if (frame.graphics) |graphics| {
        try graphics.beginGraph(width, 1);
        var sample_index: usize = 0;
        while (sample_index < visible_samples) : (sample_index += 1) {
            const value = coreMiniSample(frame, history, history_head, visible_samples, sample_index);
            graphics.drawBar(sample_index, visible_samples, value.activity, style.idle, miniGraphActiveColor(value, style));
        }
        return graphics.finishGraph(writer);
    }

    var previous_color: ?Rgb = null;
    var column: usize = 0;
    while (column < width) : (column += 1) {
        const left = coreMiniSample(frame, history, history_head, visible_samples, column * 2);
        const right = coreMiniSample(frame, history, history_head, visible_samples, column * 2 + 1);
        try drawMiniGraphCell(writer, left, right, style, &previous_color);
    }
}

fn coreMiniSample(
    frame: CpuFrame,
    history: []const f32,
    history_head: usize,
    visible_samples: usize,
    sample_index: usize,
) mini_graph.Sample {
    const activity = mini_graph.visibleSample(history, history_head, visible_samples, sample_index).activity;
    const min_activity = @as(f32, @floatFromInt(frame.settings.inlay_graph_min_percent)) / 100.0;
    if (activity < min_activity) return .{};

    const heat = if (frame.settings.inlay_heat_source == .temperature and frame.temperature_history.len > 0)
        temperatureHistoryRatio(
            mini_graph.visibleValue(
                frame.temperature_history,
                frame.temperature_history_head,
                visible_samples,
                sample_index,
            ),
            frame.settings.*,
        )
    else
        activity;
    return mini_graph.sample(activity, heat);
}

fn corePercentColor(usage: f32, settings: config.Config) Rgb {
    if (!settings.inlay_percent_heat) return settings.colors.inlay_percent;
    const heat = (std.math.clamp(usage, 0, 1) - 0.75) / 0.25;
    return lerp(settings.colors.inlay_percent, settings.colors.graph_high, smoothstep(heat));
}

fn writePercent(writer: anytype, value: f32) !void {
    const percent: u8 = @intFromFloat(@round(std.math.clamp(value, 0, 1) * 100.0));
    var buffer = [_]u8{ ' ', ' ', ' ', '%' };
    if (percent == 100) {
        buffer[0] = '1';
        buffer[1] = '0';
        buffer[2] = '0';
    } else if (percent >= 10) {
        buffer[1] = '0' + percent / 10;
        buffer[2] = '0' + percent % 10;
    } else {
        buffer[2] = '0' + percent;
    }
    try writer.writeAll(&buffer);
}

fn temperatureHistoryRatio(temperature: f32, settings: config.Config) f32 {
    return (temperature - settings.inlay_temp_cool) /
        (settings.inlay_temp_hot - settings.inlay_temp_cool);
}

fn usageRamp(colors: config.Colors) ColorRamp {
    return .{ .start = colors.inlay_graph, .middle = colors.graph_mid, .end = colors.graph_high };
}

fn gpuRamp(colors: config.Colors) ColorRamp {
    return .{ .start = colors.gpu, .middle = colors.gpu_mid, .end = colors.gpu_high };
}

fn networkDownloadRamp(colors: config.Colors) ColorRamp {
    return .{ .start = colors.network_download, .middle = colors.network_download_mid, .end = colors.network_download_high };
}

fn networkUploadRamp(colors: config.Colors) ColorRamp {
    return .{ .start = colors.network_upload, .middle = colors.network_upload_mid, .end = colors.network_upload_high };
}

fn temperatureRamp(colors: config.Colors) ColorRamp {
    return .{ .start = colors.temperature, .middle = colors.temperature_mid, .end = colors.temperature_high };
}

fn temperatureColorBands(settings: config.Config) ColorBands {
    const colors = settings.colors;
    return .{
        .colors = .{
            colors.temperature,
            colors.temperature_warm,
            colors.temperature_mid,
            colors.temperature_hot,
            colors.temperature_high,
        },
        .count = settings.temperature_color_steps,
    };
}

fn temperatureColor(heat: f32, settings: config.Config) Rgb {
    return if (settings.temperature_bar_gradient)
        heatColor(heat, usageRamp(settings.colors))
    else
        bandColor(heat, temperatureColorBands(settings));
}

fn batteryColorBands(colors: config.Colors, count: u8) ColorBands {
    return .{
        .colors = .{
            colors.battery_full,
            colors.battery_high,
            colors.battery_mid,
            colors.battery_low,
            colors.battery_empty,
        },
        .count = count,
    };
}

fn coreRamp(settings: config.Config) ColorRamp {
    return switch (settings.inlay_heat_source) {
        .usage => usageRamp(settings.colors),
        .temperature => temperatureRamp(settings.colors),
    };
}

fn heatColor(raw_heat: f32, ramp: ColorRamp) Rgb {
    const heat = smoothstep(std.math.clamp(raw_heat, 0, 1));
    if (heat < 0.5) return lerp(ramp.start, ramp.middle, smoothstep(heat * 2));
    return lerp(ramp.middle, ramp.end, smoothstep((heat - 0.5) * 2));
}

fn bandColor(raw_heat: f32, bands: ColorBands) Rgb {
    const count: usize = std.math.clamp(@as(usize, bands.count), 2, bands.colors.len);
    const heat = std.math.clamp(raw_heat, 0, 1);
    const active_index = @min(
        count - 1,
        @as(usize, @intFromFloat(@floor(heat * @as(f32, @floatFromInt(count))))),
    );
    const palette_index = (active_index * (bands.colors.len - 1) + (count - 1) / 2) / (count - 1);
    return bands.colors[palette_index];
}

fn gradientCellColor(column: usize, width: usize, ramp: ColorRamp, reversed: bool) Rgb {
    const position = if (width <= 1)
        @as(f32, 0)
    else
        @as(f32, @floatFromInt(@min(column, width - 1))) / @as(f32, @floatFromInt(width - 1));
    return heatColor(if (reversed) 1 - position else position, ramp);
}

fn colorDistance(color: Rgb, from: Rgb) u16 {
    return channelDistance(color.r, from.r) +
        channelDistance(color.g, from.g) +
        channelDistance(color.b, from.b);
}

fn channelDistance(left: u8, right: u8) u16 {
    return if (left >= right) left - right else right - left;
}

fn drawBottomBorder(writer: anytype, width: usize, color: Rgb) !void {
    try setRgb(writer, color);
    try writer.writeAll("╰");
    var column: usize = 0;
    while (column < width) : (column += 1) try writer.writeAll("─");
    try writer.writeAll("╯\x1b[0m");
}

fn blockFor(value: f32, height: usize, row: usize) []const u8 {
    const clamped = std.math.clamp(value, 0, 1);
    const scaled = clamped * @as(f32, @floatFromInt(height));
    const level = height - row;
    if (scaled >= @as(f32, @floatFromInt(level))) return blocks[8];

    const lower = @as(f32, @floatFromInt(level - 1));
    if (scaled <= lower) return blocks[0];
    const eighths: usize = @intFromFloat(@ceil((scaled - lower) * 8.0));
    return blocks[@min(eighths, 8)];
}

fn writeBraille(writer: anytype, mask: u8) !void {
    if (mask == 0) return writer.writeAll(" ");
    var encoded: [3]u8 = undefined;
    const length = std.unicode.utf8Encode(0x2800 + @as(u21, mask), &encoded) catch unreachable;
    try writer.writeAll(encoded[0..length]);
}

fn setRgb(writer: anytype, color: Rgb) !void {
    var buffer: [24]u8 = undefined;
    const sequence = try std.fmt.bufPrint(&buffer, "\x1b[38;2;{d};{d};{d}m", .{ color.r, color.g, color.b });
    try writer.writeAll(sequence);
}

fn setRgbIfChanged(writer: anytype, color: Rgb, previous: *?Rgb) !void {
    if (previous.* == null or !std.meta.eql(previous.*.?, color)) {
        try setRgb(writer, color);
        previous.* = color;
    }
}

fn setBgRgb(writer: anytype, color: Rgb) !void {
    var buffer: [24]u8 = undefined;
    const sequence = try std.fmt.bufPrint(&buffer, "\x1b[48;2;{d};{d};{d}m", .{ color.r, color.g, color.b });
    try writer.writeAll(sequence);
}

fn lerp(from: Rgb, to: Rgb, amount: f32) Rgb {
    const t = std.math.clamp(amount, 0, 1);
    return .{
        .r = @intFromFloat(@round(@as(f32, @floatFromInt(from.r)) + (@as(f32, @floatFromInt(to.r)) - @as(f32, @floatFromInt(from.r))) * t)),
        .g = @intFromFloat(@round(@as(f32, @floatFromInt(from.g)) + (@as(f32, @floatFromInt(to.g)) - @as(f32, @floatFromInt(from.g))) * t)),
        .b = @intFromFloat(@round(@as(f32, @floatFromInt(from.b)) + (@as(f32, @floatFromInt(to.b)) - @as(f32, @floatFromInt(from.b))) * t)),
    };
}

fn smoothstep(value: f32) f32 {
    const t = std.math.clamp(value, 0, 1);
    return t * t * (3.0 - 2.0 * t);
}

fn divideRoundUp(numerator: usize, denominator: usize) usize {
    return (numerator + denominator - 1) / denominator;
}

fn decimalDigits(value: usize) usize {
    var number = value;
    var digits: usize = 1;
    while (number >= 10) : (number /= 10) digits += 1;
    return digits;
}

fn writeSpaces(writer: anytype, count: usize) !void {
    var index: usize = 0;
    while (index < count) : (index += 1) try writer.writeAll(" ");
}

test "block selection" {
    try std.testing.expectEqualStrings(" ", blockFor(0, 1, 0));
    try std.testing.expectEqualStrings("▄", blockFor(0.5, 1, 0));
    try std.testing.expectEqualStrings("█", blockFor(1, 1, 0));
}

test "braille dot mapping" {
    try std.testing.expectEqual(@as(u8, 0x00), graph.brailleMask(0, 0, 1, 0));
    try std.testing.expectEqual(@as(u8, 0x47), graph.brailleMask(1, 0, 1, 0));
    try std.testing.expectEqual(@as(u8, 0xb8), graph.brailleMask(0, 1, 1, 0));
    try std.testing.expectEqual(@as(u8, 0xff), graph.brailleMask(1, 1, 1, 0));
    try std.testing.expectEqual(@as(u8, 0xe4), graph.brailleMask(0.5, 0.5, 1, 0));
}

test "heat scale ends in hot pink" {
    const colors: config.Colors = .{};
    try std.testing.expectEqual(colors.graph_high, heatColor(1, usageRamp(colors)));
    try std.testing.expectEqual(colors.temperature_high, heatColor(1, temperatureRamp(colors)));
    const cool = heatColor(0, usageRamp(colors));
    try std.testing.expect(cool.b > cool.r);
}

test "temperature follows the smooth CPU gradient with uniform rollback" {
    const settings: config.Config = .{};
    const colors = settings.colors;
    const cpu_ramp = usageRamp(colors);
    try std.testing.expectEqual(heatColor(0.19, cpu_ramp), temperatureColor(0.19, settings));
    try std.testing.expectEqual(heatColor(0.21, cpu_ramp), temperatureColor(0.21, settings));
    try std.testing.expectEqual(heatColor(0.41, cpu_ramp), temperatureColor(0.41, settings));
    try std.testing.expectEqual(heatColor(0.61, cpu_ramp), temperatureColor(0.61, settings));
    try std.testing.expectEqual(heatColor(0.81, cpu_ramp), temperatureColor(0.81, settings));

    var compact = settings;
    compact.temperature_color_steps = 3;
    try std.testing.expectEqual(heatColor(0.2, cpu_ramp), temperatureColor(0.2, compact));
    try std.testing.expectEqual(heatColor(0.5, cpu_ramp), temperatureColor(0.5, compact));
    try std.testing.expectEqual(heatColor(0.9, cpu_ramp), temperatureColor(0.9, compact));

    var rollback = settings;
    rollback.temperature_bar_gradient = false;
    try std.testing.expectEqual(colors.temperature, temperatureColor(0.19, rollback));
    try std.testing.expectEqual(colors.temperature_warm, temperatureColor(0.21, rollback));
    try std.testing.expectEqual(colors.temperature_mid, temperatureColor(0.41, rollback));
    try std.testing.expectEqual(colors.temperature_hot, temperatureColor(0.61, rollback));
    try std.testing.expectEqual(colors.temperature_high, temperatureColor(0.81, rollback));
}

test "temperature and battery bars keep their positional CPU gradients active" {
    const colors: config.Colors = .{};
    var temperature_output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer temperature_output.deinit();
    try drawLineBarGradient(&temperature_output.writer, 1, 11, usageRamp(colors), false, colors.inlay_idle);
    const temperature_blue = std.mem.indexOf(u8, temperature_output.written(), "\x1b[38;2;35;143;255m").?;
    const temperature_green = std.mem.indexOf(u8, temperature_output.written(), "\x1b[38;2;16;238;156m").?;
    const temperature_pink = std.mem.indexOf(u8, temperature_output.written(), "\x1b[38;2;255;0;128m").?;
    try std.testing.expect(temperature_blue < temperature_green and temperature_green < temperature_pink);
    try std.testing.expect(std.mem.count(u8, temperature_output.written(), "\x1b[38;2;") >= 11);

    var battery_output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer battery_output.deinit();
    try drawBatteryBar(&battery_output.writer, 100, battery_segment_count, colors, 3, true);
    const battery_pink = std.mem.indexOf(u8, battery_output.written(), "\x1b[38;2;255;0;128m").?;
    const battery_blue = std.mem.indexOf(u8, battery_output.written(), "\x1b[38;2;35;143;255m").?;
    try std.testing.expect(battery_pink < battery_blue);
    try std.testing.expect(std.mem.count(u8, battery_output.written(), "\x1b[38;2;") >= battery_segment_count);

    battery_output.clearRetainingCapacity();
    try drawBatteryBar(&battery_output.writer, 10, 1, colors, 3, true);
    try std.testing.expect(std.mem.indexOf(u8, battery_output.written(), "\x1b[38;2;255;0;128m") != null);
    try std.testing.expect(std.mem.indexOf(u8, battery_output.written(), "\x1b[38;2;35;143;255m") == null);
}

test "GPU pane draws btop-style utilization and telemetry" {
    const settings: config.Config = .{};
    const history = [_]f32{ 0.05, 0.12, 0.30, 0.55, 0.82, 0.48, 0.22, 0.67 };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try gpu(&output.writer, .{
        .size = .{ .rows = gpuPreferredHeight(.nvidia), .cols = 100 },
        .name = "GeForce RTX 3070",
        .history = &history,
        .history_head = 0,
        .stats = .{
            .usage = 0.67,
            .memory_usage = 0.31,
            .memory_used = 3 * 1024 * 1024 * 1024,
            .memory_total = 8 * 1024 * 1024 * 1024,
            .temperature_celsius = 60,
            .temperature_limit_celsius = 95,
            .graphics_clock_mhz = 1725,
            .memory_clock_mhz = 7000,
            .power_watts = 140,
            .power_limit_watts = 220,
        },
        .settings = &settings,
    });

    try std.testing.expect(std.mem.indexOf(u8, output.written(), "GeForce RTX 3070") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "GPU ") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "PWR ") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Temp 140F") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Gfx 1725MHz") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "VRAM") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Shared") == null);
    var active_glyph: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer active_glyph.deinit();
    try writeBraille(&active_glyph.writer, graph.brailleMask(1, 0, 1, 0));
    try std.testing.expect(std.mem.indexOf(u8, output.written(), active_glyph.written()) != null);
}

test "integrated Intel GPU pane shows shared memory and omits dedicated telemetry" {
    const settings: config.Config = .{};
    const history = [_]f32{ 0.05, 0.12, 0.30, 0.55 };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try gpu(&output.writer, .{
        .size = .{ .rows = gpuPreferredHeight(.intel_xe), .cols = 100 },
        .kind = .intel_xe,
        .name = "Arc Graphics 130V/140V",
        .history = &history,
        .history_head = 0,
        .stats = .{
            .usage = 0.30,
            .graphics_clock_mhz = 400,
            .memory_used = 768 * 1024 * 1024,
            .memory_total = 32 * 1024 * 1024 * 1024,
        },
        .settings = &settings,
    });

    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Arc Graphics 130V/140V") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "GPU ") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Gfx 400MHz") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Shared") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "768.0M / 32.0G") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Used ") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "needs CAP_PERFMON") == null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "VRAM") == null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "PWR ") == null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Temp ") == null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Mem ") == null);
}

test "Apple GPU pane shares NVIDIA telemetry layout while labeling unified memory" {
    const settings: config.Config = .{};
    const history = [_]f32{ 0, 0.25, 0.5, 0.75 };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try gpu(&output.writer, .{
        .size = .{ .rows = gpuPreferredHeight(.apple_silicon), .cols = 100 },
        .kind = .apple_silicon,
        .name = "Apple M1 GPU",
        .history = &history,
        .history_head = 0,
        .stats = .{
            .usage = 0.75,
            .memory_total = 16 * 1024 * 1024 * 1024,
            .memory_used = 512 * 1024 * 1024,
            .graphics_clock_mhz = 1296,
            .power_watts = 4.2,
            .temperature_celsius = 50,
        },
        .settings = &settings,
    });
    for ([_][]const u8{ "Apple M1 GPU", "75%", "System RAM", "GPU alloc", "Alloc ", "16.0G", "512.0M", "PWR", "4.2W", "Temp ", "Gfx 1296MHz" }) |expected|
        try std.testing.expect(std.mem.indexOf(u8, output.written(), expected) != null);
    for ([_][]const u8{ "VRAM", "CAP_PERFMON", "Clock ", "Mem " }) |absent|
        try std.testing.expect(std.mem.indexOf(u8, output.written(), absent) == null);
    try std.testing.expectEqual(gpuPreferredHeight(.nvidia), gpuPreferredHeight(.apple_silicon));
    // A nonempty Braille history is present alongside the telemetry.
    var glyph: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer glyph.deinit();
    try writeBraille(&glyph.writer, graph.brailleMask(0.5, 0.75, 7, 6));
    try std.testing.expect(std.mem.indexOf(u8, output.written(), glyph.written()) != null);
}

test "integrated Intel GPU pane explains unavailable shared-memory accounting" {
    const settings: config.Config = .{};
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try gpu(&output.writer, .{
        .size = .{ .rows = gpuPreferredHeight(.intel_xe), .cols = 100 },
        .kind = .intel_xe,
        .name = "Arc Graphics 130V/140V",
        .history = &.{0.1},
        .history_head = 0,
        .stats = .{
            .usage = 0.1,
            .graphics_clock_mhz = 400,
            .memory_total = 32 * 1024 * 1024 * 1024,
        },
        .settings = &settings,
    });

    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Shared") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "-- / 32.0G") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "needs CAP_PERFMON") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "VRAM") == null);
}

test "GPU graph preserves independent Braille sample columns" {
    const settings: config.Config = .{};
    const history = [_]f32{0.5};
    const frame: GpuFrame = .{
        .size = .{ .rows = 3, .cols = 3 },
        .name = "GPU",
        .history = &history,
        .history_head = 0,
        .stats = null,
        .settings = &settings,
    };
    var actual: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer actual.deinit();
    var expected: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected.deinit();

    try drawGpuGraphRow(&actual.writer, frame, 1, 0, 1);
    try setRgb(&expected.writer, heatColor(1, gpuRamp(settings.colors)));
    try writeBraille(&expected.writer, graph.brailleMask(0, 0.5, 1, 0));
    try std.testing.expectEqualStrings(expected.written(), actual.written());
    try std.testing.expectEqual(@as(usize, 16), gpuHistoryLength(.{ .rows = 3, .cols = 10 }));
}

test "native tall history is emitted once and reserves following rows" {
    const settings: config.Config = .{};
    const history = [_]f32{ 0.25, 0.5, 0.75, 1.0 };
    var graphics = kitty_graphics.Context.init(std.testing.allocator);
    defer graphics.deinit();
    graphics.setCellSize(.{ .width = 4, .height = 5 });
    var first: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer first.deinit();
    var second: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer second.deinit();

    try drawHistoryGraphRow(
        &first.writer,
        2,
        3,
        0,
        &history,
        0,
        false,
        usageRamp(settings.colors),
        settings.colors.inlay_idle,
        &graphics,
    );
    try drawHistoryGraphRow(
        &second.writer,
        2,
        3,
        1,
        &history,
        0,
        false,
        usageRamp(settings.colors),
        settings.colors.inlay_idle,
        &graphics,
    );

    try std.testing.expect(std.mem.indexOf(u8, first.written(), "s=8,v=15,c=2,r=3,C=1") != null);
    try std.testing.expectEqualStrings("  ", second.written());
}

test "idle mini graph is an unbroken row of opaque Braille cells" {
    const settings: config.Config = .{};
    const history: [4]f32 = @splat(0);
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    var expected: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected.deinit();

    try drawMiniGraph(&output.writer, 4, &history, 0, .{
        .idle = settings.colors.inlay_idle,
        .ramp = usageRamp(settings.colors),
    });
    try setRgb(&expected.writer, settings.colors.inlay_idle);
    for (0..4) |_| try writeBraille(&expected.writer, 0xc0);
    try std.testing.expectEqualStrings(expected.written(), output.written());
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "\x1b[4") == null);
}

test "mini graph moves activity by one Braille dot column without fading" {
    const settings: config.Config = .{};
    const history = [_]f32{ 0, 0, 0, 0.5 };
    var first: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer first.deinit();
    var second: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer second.deinit();
    var expected_first: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected_first.deinit();
    var expected_second: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected_second.deinit();

    try drawMiniGraph(&first.writer, 4, &history, 0, .{
        .idle = settings.colors.inlay_idle,
        .ramp = usageRamp(settings.colors),
    });
    try drawMiniGraph(&second.writer, 4, &history, 1, .{
        .idle = settings.colors.inlay_idle,
        .ramp = usageRamp(settings.colors),
    });
    const active = heatColor(0.5, usageRamp(settings.colors));
    try setRgb(&expected_first.writer, settings.colors.inlay_idle);
    for (0..3) |_| try writeBraille(&expected_first.writer, 0xc0);
    try setRgb(&expected_first.writer, active);
    try writeBraille(&expected_first.writer, mini_graph.mask(mini_graph.sample(0, 0), mini_graph.sample(0.5, 0.5)));
    try setRgb(&expected_second.writer, settings.colors.inlay_idle);
    for (0..3) |_| try writeBraille(&expected_second.writer, 0xc0);
    try setRgb(&expected_second.writer, active);
    try writeBraille(&expected_second.writer, mini_graph.mask(mini_graph.sample(0.5, 0.5), mini_graph.sample(0, 0)));
    try std.testing.expectEqualStrings(expected_first.written(), first.written());
    try std.testing.expectEqualStrings(expected_second.written(), second.written());
}

test "mini graph applies active color directly without an idle blend" {
    const settings: config.Config = .{};
    const style: MiniGraphStyle = .{ .idle = settings.colors.inlay_idle, .ramp = usageRamp(settings.colors) };
    const tiny = mini_graph.sample(0.001, 0.001);
    try std.testing.expectEqual(heatColor(tiny.heat, style.ramp), miniGraphActiveColor(tiny, style));
    try std.testing.expect(!std.meta.eql(style.idle, miniGraphActiveColor(tiny, style)));
}

test "disk pane hides redundant free row by default and can restore it" {
    const settings: config.Config = .{};
    const io_history: [disk_module.history_len]f32 = @splat(0.5);
    var entry: disk_module.Entry = .{
        .total = 1024 * 1024 * 1024 * 1024,
        .used = 256 * 1024 * 1024 * 1024,
        .free = 768 * 1024 * 1024 * 1024,
        .io_usage = 0.5,
        .io_bytes_per_second = 40 * 1024 * 1024 * 1024,
        .io_direction = .read,
        .io_history = &io_history,
    };
    entry.mount_bytes[0] = '/';
    entry.mount_len = 1;
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try disk(&output.writer, .{
        .size = .{ .rows = diskPreferredHeight(1, settings), .cols = 60 },
        .number = 4,
        .entries = &.{entry},
        .visible = true,
        .settings = &settings,
    });
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "4 disk") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "root") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "I/O") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "40 GiB/s") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Now 40 GiB/s") == null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "IO%") == null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), diskIoDirectionIcon(.read)) != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), diskIoDirectionIcon(.read)).? < std.mem.indexOf(u8, output.written(), "40 GiB/s").?);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Used:") == null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Free:") == null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "25%") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "256 GiB") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "1.0 TiB") != null);
    try std.testing.expectEqual(@as(usize, 5), diskPreferredHeight(1, settings));
    try std.testing.expectEqual(@as(usize, disk_card_bar_width), diskCardUsageBarWidth(58, entry));
    try std.testing.expectEqual(@as(usize, disk_card_bar_width), std.mem.count(u8, output.written(), "■"));
    var bracket: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer bracket.deinit();
    try setRgb(&bracket.writer, settings.colors.border);
    try bracket.writer.writeAll("[");
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, output.written(), bracket.written()));
    bracket.clearRetainingCapacity();
    try setRgb(&bracket.writer, settings.colors.border);
    try bracket.writer.writeAll("]");
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, output.written(), bracket.written()));

    var with_free = settings;
    with_free.disk_show_free = true;
    output.clearRetainingCapacity();
    try disk(&output.writer, .{
        .size = .{ .rows = diskPreferredHeight(1, with_free), .cols = 60 },
        .number = 4,
        .entries = &.{entry},
        .visible = true,
        .settings = &with_free,
    });
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Free") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Free:") == null);
    try std.testing.expectEqual(@as(usize, 6), diskPreferredHeight(1, with_free));

    var legacy = settings;
    legacy.disk_pressure_cards = false;
    output.clearRetainingCapacity();
    try disk(&output.writer, .{
        .size = .{ .rows = diskPreferredHeight(1, legacy), .cols = 60 },
        .number = 4,
        .entries = &.{entry},
        .visible = true,
        .settings = &legacy,
    });
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "IO%") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Used:") != null);
    bracket.clearRetainingCapacity();
    try setRgb(&bracket.writer, legacy.colors.border);
    try bracket.writer.writeAll("[");
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, output.written(), bracket.written()));
}

test "disk IO direction uses subtle Nerd Font arrows with rollback" {
    const history: [disk_module.history_len]f32 = @splat(0);
    var entry: disk_module.Entry = .{ .io_bytes_per_second = 12 * 1024 * 1024, .io_direction = .write, .io_history = &history };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    var settings: config.Config = .{};
    try std.testing.expectEqualStrings("\u{f062}", diskIoDirectionIcon(.read));
    try std.testing.expectEqualStrings("\u{f063}", diskIoDirectionIcon(.write));
    try drawDiskIoRow(&output.writer, 30, entry, settings, null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), diskIoDirectionIcon(.write)) != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), diskIoDirectionIcon(.read)) == null);
    try std.testing.expectEqual(settings.colors.disk_write, diskIoDirectionColor(.write, settings.colors));

    output.clearRetainingCapacity();
    try drawDiskCardIoRow(&output.writer, 58, entry, settings, null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "12 MiB/s") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Now 12 MiB/s") == null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), diskIoDirectionIcon(.write)).? < std.mem.indexOf(u8, output.written(), "12 MiB/s").?);
    try std.testing.expectEqual(@as(usize, disk_card_bar_width), std.mem.count(u8, output.written(), "\u{28c0}"));
    const graph_end = std.mem.lastIndexOf(u8, output.written(), "\u{28c0}").? + "\u{28c0}".len;
    const arrow_start = std.mem.indexOf(u8, output.written(), diskIoDirectionIcon(.write)).?;
    try std.testing.expect(std.mem.indexOfScalar(u8, output.written()[graph_end..arrow_start], ' ') == null);
    const trimmed = std.mem.trimEnd(u8, output.written(), " ");
    try std.testing.expectEqual(diskCardUsageValueWidth(entry) - "12 MiB/s".len, output.written().len - trimmed.len);

    entry.io_direction = .read;
    output.clearRetainingCapacity();
    try drawDiskIoRow(&output.writer, 30, entry, settings, null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), diskIoDirectionIcon(.read)) != null);
    try std.testing.expectEqual(settings.colors.disk_read, diskIoDirectionColor(.read, settings.colors));
    try std.testing.expectEqual(settings.colors.border, diskIoDirectionColor(.none, settings.colors));

    settings.disk_io_direction = false;
    output.clearRetainingCapacity();
    try drawDiskIoRow(&output.writer, 30, entry, settings, null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), diskIoDirectionIcon(.read)) == null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), diskIoDirectionIcon(.write)) == null);

    output.clearRetainingCapacity();
    try drawDiskCardIoRow(&output.writer, 58, entry, settings, null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "12 MiB/s") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), diskIoDirectionIcon(.read)) == null);
}

test "pressure pane renders current interval bars and histories" {
    const settings: config.Config = .{};
    const history = [_]f32{ 0, 0.01, 0.125, 0.5 };
    const resource: pressure_module.Resource = .{
        .available = true,
        .current = 0.125,
        .averages = .{ .ten = 10, .sixty = 5, .three_hundred = 2 },
        .history = &history,
        .history_head = 0,
    };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try pressure(&output.writer, .{
        .size = .{ .rows = pressurePreferredHeight(), .cols = 60 },
        .number = 4,
        .sample = .{ .cpu = resource, .memory = resource, .io = resource },
        .visible = true,
        .settings = &settings,
    });
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "4 pressure") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "CPU") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Mem") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "I/O") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "12.5%") != null);
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, output.written(), "avg10"));
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, output.written(), "1m 5.00%"));
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, output.written(), "5m 2.00%"));
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, output.written(), "now "));
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, output.written(), "PSI%"));
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, output.written(), "Now:"));
    try std.testing.expectEqual(@as(usize, 3 * pressure_card_bar_width), std.mem.count(u8, output.written(), "■"));
    var bracket: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer bracket.deinit();
    try setRgb(&bracket.writer, settings.colors.border);
    try bracket.writer.writeAll("[");
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, output.written(), bracket.written()));
    bracket.clearRetainingCapacity();
    try setRgb(&bracket.writer, settings.colors.border);
    try bracket.writer.writeAll("]");
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, output.written(), bracket.written()));

    var legacy = settings;
    legacy.disk_pressure_cards = false;
    output.clearRetainingCapacity();
    try pressure(&output.writer, .{
        .size = .{ .rows = pressurePreferredHeight(), .cols = 60 },
        .number = 4,
        .sample = .{ .cpu = resource, .memory = resource, .io = resource },
        .visible = true,
        .settings = &legacy,
    });
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, output.written(), "PSI%"));
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, output.written(), "Now:"));

    output.clearRetainingCapacity();
    try pressure(&output.writer, .{
        .size = .{ .rows = pressureMinimumHeight(), .cols = 60 },
        .number = 4,
        .sample = .{ .cpu = resource, .memory = resource, .io = resource },
        .visible = true,
        .settings = &settings,
    });
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "CPU") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Mem") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "I/O") != null);
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, output.written(), "]  "));

    output.clearRetainingCapacity();
    try drawPressureBar(&output.writer, 10, 0.001, settings);
    try std.testing.expectEqual(@as(usize, 10), std.mem.count(u8, output.written(), "■"));
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "█") == null);

    output.clearRetainingCapacity();
    try drawPressureCurrentRow(&output.writer, 30, resource, settings);
    try std.testing.expect(std.mem.endsWith(u8, output.written(), "  "));

    const idle_history: [40]f32 = @splat(0);
    var idle_resource = resource;
    idle_resource.history = &idle_history;
    output.clearRetainingCapacity();
    try drawPressureCardHistory(&output.writer, 58, idle_resource, settings, null);
    try std.testing.expectEqual(@as(usize, pressure_card_bar_width), std.mem.count(u8, output.written(), "\u{28c0}"));
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "1m 5.00%  5m 2.00%") != null);

    output.clearRetainingCapacity();
    try drawPressureCardHistory(&output.writer, 36, idle_resource, settings, null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "1m 5.00%") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "5m 2.00%") == null);
}

test "lower gauge inset preserves four columns at compact widths" {
    try std.testing.expectEqual(@as(usize, 0), gaugeTrailingInset(4));
    try std.testing.expectEqual(@as(usize, 1), gaugeTrailingInset(5));
    try std.testing.expectEqual(@as(usize, 2), gaugeTrailingInset(6));
    try std.testing.expectEqual(@as(usize, 2), gaugeTrailingInset(50));
}

test "pressure pane reports unavailable kernel PSI" {
    const settings: config.Config = .{};
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try pressure(&output.writer, .{
        .size = .{ .rows = pressurePreferredHeight(), .cols = 50 },
        .sample = .{},
        .visible = true,
        .settings = &settings,
    });
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Linux PSI unavailable") != null);
}

fn macosPressureFixture(history: []const f32) pressure_module.Sample {
    return .{
        .kind = .macos,
        .cpu = .{ .available = true, .metric = .cpu_activity, .current = 0.5, .history = history, .native_level = .nominal },
        .memory = .{ .available = true, .metric = .memory_state, .current = 0.5, .history = history, .native_level = .warning },
        .io = .{ .available = true, .metric = .disk_activity, .current = 0.5, .history = history, .bytes_per_second = 3 * 1024 * 1024, .scale_bytes_per_second = 6 * 1024 * 1024 },
    };
}

test "macOS CPU Mem IO use the Linux card geometry with labeled activity estimates" {
    comptime {
        @setEvalBranchQuota(1_000_000);
        const settings: config.Config = .{};
        const history = [_]f32{ 0, 0.5, 1, 0.5 };
        const sample = macosPressureFixture(&history);
        var buffer: [32 * 1024]u8 = undefined;
        var output = std.Io.Writer.fixed(&buffer);
        try pressure(&output, .{
            .size = .{ .rows = 11, .cols = 60 },
            .sample = sample,
            .visible = true,
            .settings = &settings,
        });
        const data = output.buffered();
        for ([_][]const u8{ "CPU", "Mem", "I/O", "CPU activity", "memory state", "disk activity", "Thermal Nominal", "Warning", "50.0%", "3.0M/s", "Scale 6.0M/s" }) |expected|
            try std.testing.expect(std.mem.indexOf(u8, data, expected) != null);
        for ([_][]const u8{ "PSI", "avg10", "1m ", "5m ", "state history", "Normal / Warning" }) |absent|
            try std.testing.expect(std.mem.indexOf(u8, data, absent) == null);
        try std.testing.expectEqual(@as(usize, 3 * pressure_card_bar_width), std.mem.count(u8, data, "■"));
        try expectLineWidths(data, 60, 11);

        const linux_resource: pressure_module.Resource = .{ .available = true, .current = 0.5, .history = &history };
        var linux_buffer: [32 * 1024]u8 = undefined;
        var linux_output = std.Io.Writer.fixed(&linux_buffer);
        try pressure(&linux_output, .{
            .size = .{ .rows = 11, .cols = 60 },
            .sample = .{ .cpu = linux_resource, .memory = linux_resource, .io = linux_resource },
            .visible = true,
            .settings = &settings,
        });
        var native_lines = std.mem.splitScalar(u8, data, '\n');
        var linux_lines = std.mem.splitScalar(u8, linux_output.buffered(), '\n');
        for (0..11) |row| {
            const native_line = native_lines.next().?;
            const linux_line = linux_lines.next().?;
            if (row == 1 or row == 4 or row == 7) {
                try std.testing.expectEqual(@as(usize, 16), pressureTrackColumn(native_line, false).?);
                try std.testing.expectEqual(pressureTrackColumn(linux_line, false), pressureTrackColumn(native_line, false));
            }
            if (row == 2 or row == 5 or row == 8) {
                try std.testing.expectEqual(@as(usize, 16), pressureTrackColumn(native_line, true).?);
                try std.testing.expectEqual(pressureTrackColumn(linux_line, true), pressureTrackColumn(native_line, true));
            }
        }
    }
}

test "macOS activity cards preserve compact bounds missing data and rate field width" {
    comptime {
        @setEvalBranchQuota(2_000_000);
        const history: [8]f32 = @splat(0);
        const sample = macosPressureFixture(&history);
        var buffer: [32 * 1024]u8 = undefined;
        for ([_]bool{ true, false }) |cards| {
            const settings: config.Config = .{ .disk_pressure_cards = cards };
            for ([_]usize{ 5, 7, 11 }) |height| {
                for ([_]usize{ 10, 26, 34, 60 }) |width| {
                    var output = std.Io.Writer.fixed(&buffer);
                    try pressure(&output, .{
                        .size = .{ .rows = height, .cols = width },
                        .sample = sample,
                        .visible = true,
                        .settings = &settings,
                    });
                    try expectLineWidths(output.buffered(), width, height);
                    try std.testing.expect(std.mem.indexOf(u8, output.buffered(), "avg10") == null);
                    try std.testing.expect(std.mem.indexOf(u8, output.buffered(), "PSI%") == null);
                }
            }
        }
        const settings: config.Config = .{};
        var missing = sample;
        missing.io = .{ .metric = .disk_activity };
        var output = std.Io.Writer.fixed(&buffer);
        try pressure(&output, .{
            .size = .{ .rows = 11, .cols = 60 },
            .sample = missing,
            .visible = true,
            .settings = &settings,
        });
        try std.testing.expect(std.mem.indexOf(u8, output.buffered(), "I/O unavailable") != null);
        try std.testing.expectEqual(@as(usize, 2 * pressure_card_bar_width), std.mem.count(u8, output.buffered(), "■"));
        try expectLineWidths(output.buffered(), 60, 11);
        var rate_buffer: [16]u8 = undefined;
        for ([_]f64{ 0, 10, 999, 1000, 1024, 10 * 1024, 999 * 1024, 1024 * 1024, 1024 * 1024 * 1024 }) |rate|
            try std.testing.expect(formatPressureRate(&rate_buffer, rate).len <= 6);
        try std.testing.expectEqualStrings("0B/s", formatPressureRate(&rate_buffer, 0));
        try std.testing.expectEqualStrings("--", formatPressureRate(&rate_buffer, -1));
        try std.testing.expectEqualStrings("--", formatPressureRate(&rate_buffer, std.math.nan(f64)));
    }
}

fn pressureTrackColumn(line: []const u8, history: bool) ?usize {
    var column: usize = 0;
    var index: usize = 0;
    while (index < line.len) {
        if (line[index] == 0x1b) {
            index += 2;
            while (index < line.len and (line[index] < 0x40 or line[index] > 0x7e)) : (index += 1) {}
            index += 1;
        } else {
            const length = std.unicode.utf8ByteSequenceLength(line[index]) catch return null;
            const codepoint = std.unicode.utf8Decode(line[index..][0..length]) catch return null;
            if ((history and codepoint >= 0x2800 and codepoint <= 0x28ff) or (!history and codepoint == 0x25a0)) return column;
            index += length;
            column += 1;
        }
    }
    return null;
}

fn expectLineWidths(data: []const u8, columns: usize, rows: usize) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    var count: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        count += 1;
        var width: usize = 0;
        var index: usize = 0;
        while (index < line.len) {
            if (line[index] == 0x1b) {
                try std.testing.expect(line[index + 1] == '[');
                index += 2;
                while (index < line.len and (line[index] < 0x40 or line[index] > 0x7e)) : (index += 1) {}
                index += 1;
            } else {
                index += try std.unicode.utf8ByteSequenceLength(line[index]);
                width += 1;
            }
        }
        try std.testing.expectEqual(columns, width);
    }
    try std.testing.expectEqual(rows, count);
}

test "disk IO advances one Braille sample column per update" {
    const settings: config.Config = .{};
    const history = [_]f32{ 0, 0, 0, 0.5 };
    var first: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer first.deinit();
    var second: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer second.deinit();
    var expected: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected.deinit();

    try drawDiskIoHistory(&first.writer, 4, &history, 0, settings, null);
    try drawDiskIoHistory(&second.writer, 4, &history, 1, settings, null);
    const active = heatColor(0.5, .{
        .start = settings.colors.disk_io,
        .middle = settings.colors.disk_io,
        .end = settings.colors.disk_used_high,
    });
    try setRgb(&expected.writer, settings.colors.inlay_idle);
    for (0..3) |_| try writeBraille(&expected.writer, 0xc0);
    try setRgb(&expected.writer, active);
    try writeBraille(&expected.writer, mini_graph.mask(mini_graph.sample(0, 0), mini_graph.sample(0.5, 0.5)));
    try std.testing.expectEqualStrings(expected.written(), first.written());
    expected.clearRetainingCapacity();
    try setRgb(&expected.writer, settings.colors.inlay_idle);
    for (0..3) |_| try writeBraille(&expected.writer, 0xc0);
    try setRgb(&expected.writer, active);
    try writeBraille(&expected.writer, mini_graph.mask(mini_graph.sample(0.5, 0.5), mini_graph.sample(0, 0)));
    try std.testing.expectEqualStrings(expected.written(), second.written());
}

test "unsupported disk activity is labeled instead of graphed as idle" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    const entry: disk_module.Entry = .{ .io_available = false };
    try drawDiskCardIoRow(&output.writer, 60, entry, .{}, null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "I/O unavailable") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "⣀") == null);
    output.clearRetainingCapacity();
    try drawDiskIoRow(&output.writer, 60, entry, .{}, null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "I/O unavailable") != null);
}

test "macOS disk throughput labels its scope and never claims a busy percentage" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    const history = [_]f32{ 0, 0.5, 0.75, 0 };
    var entry: disk_module.Entry = .{
        .io_metric = .throughput,
        .io_scope = .device,
        .io_bytes_per_second = 2 * 1024 * 1024,
        .io_history = &history,
        .total = 512 * 1024 * 1024 * 1024,
        .used = 256 * 1024 * 1024 * 1024,
    };
    try drawDiskCardIoRow(&output.writer, 70, entry, .{}, null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Disk I/O") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "2.0 MiB/s") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "unavailable") == null);
    output.clearRetainingCapacity();
    entry.io_scope = .volume;
    try drawDiskCardIoRow(&output.writer, 70, entry, .{}, null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Vol I/O") != null);
    output.clearRetainingCapacity();
    try drawDiskIoRow(&output.writer, 70, entry, .{}, null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "B/s") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "IO%") == null);
}

test "network pane renders btop-style traffic graphs and counters" {
    const settings: config.Config = .{};
    const history: [network_module.history_len]f32 = @splat(0.5);
    const sample: network_module.Sample = .{
        .interface = "enp6s0",
        .address = "02:00:00:00:00:01",
        .available = true,
        .scale = 10 * 1024 * 1024,
        .download = .{
            .speed = 2 * 1024 * 1024,
            .top = 4 * 1024 * 1024,
            .total = 20 * 1024 * 1024,
            .history = &history,
        },
        .upload = .{
            .speed = 1024 * 1024,
            .top = 3 * 1024 * 1024,
            .total = 10 * 1024 * 1024,
            .history = &history,
        },
    };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try network(&output.writer, .{
        .size = .{ .rows = 12, .cols = 60 },
        .number = 5,
        .sample = sample,
        .visible = true,
        .settings = &settings,
    });
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "5 net") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "enp6s0") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "02:00:00:00:00:01") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Top:") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Total:") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Scale 10.0 MiB/s") != null);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, output.written(), "╭"));
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "┄") == null);
}

test "network stats inlay fits the minimum split dimensions" {
    const settings: config.Config = .{};
    const history: [4]f32 = @splat(0);
    const sample: network_module.Sample = .{
        .available = true,
        .scale = 10 * 1024,
        .download = .{ .speed = 1024, .history = &history },
        .upload = .{ .speed = 512, .history = &history },
    };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try network(&output.writer, .{
        .size = .{ .rows = networkMinimumHeight(), .cols = 35 },
        .number = 5,
        .sample = sample,
        .visible = true,
        .settings = &settings,
    });
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Scale 10.0 KiB/s") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "▼") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "▲") != null);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, output.written(), "╰"));
}

test "network counters are vertically centered within each direction" {
    const settings: config.Config = .{};
    const direction: network_module.Direction = .{
        .speed = 2 * 1024 * 1024,
        .top = 4 * 1024 * 1024,
        .total = 20 * 1024 * 1024,
    };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try drawNetworkInfoRow(&output.writer, 24, 8, 0, direction, false, settings.colors);
    try std.testing.expectEqualStrings("                        ", output.written());
    output.clearRetainingCapacity();
    try drawNetworkInfoRow(&output.writer, 24, 8, 1, direction, false, settings.colors);
    try std.testing.expectEqualStrings("                        ", output.written());

    output.clearRetainingCapacity();
    try drawNetworkInfoRow(&output.writer, 24, 8, 2, direction, false, settings.colors);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "▼") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "2.0 MiB/s") != null);
    output.clearRetainingCapacity();
    try drawNetworkInfoRow(&output.writer, 24, 8, 3, direction, false, settings.colors);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Top: 4.0 MiB/s") != null);
    output.clearRetainingCapacity();
    try drawNetworkInfoRow(&output.writer, 24, 8, 4, direction, false, settings.colors);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Total: 20.0 MiB") != null);
    output.clearRetainingCapacity();
    try drawNetworkInfoRow(&output.writer, 24, 8, 5, direction, false, settings.colors);
    try std.testing.expectEqualStrings("                        ", output.written());
}

test "network upload graph mirrors downward" {
    try std.testing.expectEqual(@as(u8, 0x03), graph.brailleMaskMirrored(0.5, 0, 1, 0));
    try std.testing.expectEqual(@as(u8, 0x18), graph.brailleMaskMirrored(0, 0.5, 1, 0));
    try std.testing.expectEqual(@as(u8, 0x44), graph.brailleMask(0.5, 0, 1, 0));
}

test "core percentage ramps to hot pink above 75 percent" {
    const settings: config.Config = .{};
    try std.testing.expectEqual(settings.colors.inlay_percent, corePercentColor(0.75, settings));
    const warming = corePercentColor(0.875, settings);
    try std.testing.expect(!std.meta.eql(settings.colors.inlay_percent, warming));
    try std.testing.expect(!std.meta.eql(settings.colors.graph_high, warming));
    try std.testing.expectEqual(settings.colors.graph_high, corePercentColor(1, settings));

    var disabled = settings;
    disabled.inlay_percent_heat = false;
    try std.testing.expectEqual(disabled.colors.inlay_percent, corePercentColor(1, disabled));
}

test "process CPU graph advances one Braille dot column per sample" {
    const settings: config.Config = .{};
    const history = [_]f32{ 0.37, 0, 0, 0 };
    var entry: process_module.Entry = .{
        .pid = 1,
        .name = "test",
        .command = "test",
        .user = "test",
        .state = 'S',
        .elapsed_seconds = 1,
        .rss_bytes = 0,
        .cpu = 0.37,
        .cpu_average = 0.37,
        .history = &history,
        .history_head = 1,
        .previous_rank = 0,
    };
    var first: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer first.deinit();
    var second: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer second.deinit();
    var expected: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected.deinit();
    try drawProcessGraph(&first.writer, 4, entry, false, settings, null);
    entry.history_head = 2;
    try drawProcessGraph(&second.writer, 4, entry, false, settings, null);
    const active = heatColor(0.37, usageRamp(settings.colors));
    try setRgb(&expected.writer, settings.colors.inlay_idle);
    for (0..3) |_| try writeBraille(&expected.writer, 0xc0);
    try setRgb(&expected.writer, active);
    try writeBraille(&expected.writer, mini_graph.mask(mini_graph.sample(0, 0), mini_graph.sample(0.37, 0.37)));
    try std.testing.expectEqualStrings(expected.written(), first.written());
    expected.clearRetainingCapacity();
    try setRgb(&expected.writer, settings.colors.inlay_idle);
    for (0..3) |_| try writeBraille(&expected.writer, 0xc0);
    try setRgb(&expected.writer, active);
    try writeBraille(&expected.writer, mini_graph.mask(mini_graph.sample(0.37, 0.37), mini_graph.sample(0, 0)));
    try std.testing.expectEqualStrings(expected.written(), second.written());
}

test "process mini graph keeps tiny activity visible without fading" {
    const settings: config.Config = .{};
    const history = [_]f32{ 0, 0.01 };
    const entry: process_module.Entry = .{
        .pid = 1,
        .name = "test",
        .command = "test",
        .user = "test",
        .state = 'S',
        .elapsed_seconds = 1,
        .rss_bytes = 0,
        .cpu = 0.01,
        .cpu_average = 0.01,
        .history = &history,
        .history_head = 0,
        .previous_rank = 0,
    };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    var visible_glyph: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer visible_glyph.deinit();
    var active_color: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer active_color.deinit();

    try drawProcessGraph(&output.writer, 1, entry, false, settings, null);
    try writeBraille(&visible_glyph.writer, mini_graph.mask(mini_graph.sample(0, 0), mini_graph.sample(0.01, 0.01)));
    const active = heatColor(0.01, usageRamp(settings.colors));
    try setRgb(&active_color.writer, active);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), visible_glyph.written()) != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), active_color.written()) != null);
}

test "process layout fills its pane and drops optional columns when narrow" {
    const wide = makeProcessLayout(78, true);
    try std.testing.expect(!wide.tiny);
    try std.testing.expect(wide.command > 0);
    try std.testing.expect(wide.user > 0);
    try std.testing.expect(wide.graph > 0);
    try std.testing.expectEqual(@as(usize, 78), processLayoutWidth(wide));

    const narrow = makeProcessLayout(38, true);
    try std.testing.expect(!narrow.tiny);
    try std.testing.expectEqual(@as(usize, 0), narrow.command);
    try std.testing.expectEqual(@as(usize, 0), narrow.user);
    try std.testing.expectEqual(@as(usize, 0), narrow.graph);
    try std.testing.expectEqual(@as(usize, 38), processLayoutWidth(narrow));
}

test "selected process detail formats state and elapsed time" {
    var buffer: [32]u8 = undefined;
    try std.testing.expectEqualStrings("Sleeping", processStateName('S'));
    try std.testing.expectEqualStrings("4d 02:05:09", try formatElapsed(&buffer, 4 * 86_400 + 2 * 3_600 + 5 * 60 + 9));
}

test "selected process uses a split bordered meter and no row highlight" {
    const settings: config.Config = .{};
    const short_history: [process_module.history_len]f32 = @splat(0.5);
    const detail_history: [64]f32 = @splat(0.5);
    const entry: process_module.Entry = .{
        .pid = 9844,
        .name = "kitty",
        .command = "kitty --single-instance",
        .user = "dev",
        .state = 'S',
        .elapsed_seconds = 12_345,
        .rss_bytes = 391 * 1024 * 1024,
        .cpu = 0.5,
        .cpu_average = 0.5,
        .history = &short_history,
        .history_head = 0,
        .previous_rank = 0,
    };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try processes(&output.writer, .{
        .size = .{ .rows = 18, .cols = 90 },
        .table = &.{ .entries = &.{entry}, .selected_pid = entry.pid, .cursor_pid = null },
        .selected_io = .{ .read_bytes = 132 * 1024 * 1024, .write_bytes = 2 * 1024 * 1024 },
        .selected_history = &detail_history,
        .selected_history_head = 0,
        .memory_total = 64 * 1024 * 1024 * 1024,
        .visible = true,
        .settings = &settings,
    });

    try std.testing.expect(std.mem.indexOf(u8, output.written(), "┬") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "┴") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Status") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Elapsed") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "IO/R") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "⣿") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "┄") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "\x1b[48;2;") == null);

    var sort_control: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer sort_control.deinit();
    try setRgb(&sort_control.writer, settings.colors.process_control);
    try sort_control.writer.writeAll("<");
    try setRgb(&sort_control.writer, settings.colors.border);
    try sort_control.writer.writeAll("|");
    try setRgb(&sort_control.writer, settings.colors.process_control);
    try sort_control.writer.writeAll(">");
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "CPU lazy") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), sort_control.written()) != null);

    output.clearRetainingCapacity();
    try processes(&output.writer, .{
        .size = .{ .rows = 18, .cols = 90 },
        .table = &.{ .entries = &.{entry}, .selected_pid = entry.pid, .cursor_pid = entry.pid },
        .selected_io = null,
        .selected_history = &detail_history,
        .selected_history_head = 0,
        .memory_total = null,
        .visible = true,
        .settings = &settings,
    });
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "\x1b[48;2;") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "\x1b[49m") != null);
}

test "process table returns to top when the cursor clears and keeps selected details" {
    const settings: config.Config = .{};
    const entry: process_module.Entry = .{
        .pid = 100,
        .name = "worker",
        .command = "worker",
        .user = "test",
        .state = 'S',
        .elapsed_seconds = 0,
        .rss_bytes = 0,
        .cpu = 0.5,
        .cpu_average = 0.5,
        .history = &.{},
        .history_head = 0,
        .previous_rank = 0,
    };
    var entries: [8]process_module.Entry = @splat(entry);
    for (&entries, 0..) |*process, index| process.pid += @intCast(index);
    entries[0].name = "top_hog";
    entries[7].name = "watched";
    const detail_history: [64]f32 = @splat(0.5);
    var table: ProcessTable = .{
        .entries = &entries,
        .selected_pid = entries[7].pid,
        .selected_index = 7,
        .cursor_pid = entries[7].pid,
        .cursor_row = 7,
    };
    const frame: ProcessFrame = .{
        .size = .{ .rows = 18, .cols = 90 },
        .table = &table,
        .selected_io = null,
        .selected_history = &detail_history,
        .selected_history_head = 0,
        .memory_total = null,
        .visible = true,
        .settings = &settings,
    };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try processes(&output.writer, frame);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "top_hog") == null);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, output.written(), "watched"));
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "\x1b[48;2;") != null);

    output.clearRetainingCapacity();
    table.cancel();
    try processes(&output.writer, frame);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "top_hog") != null);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, output.written(), "watched"));
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "Status") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "⣿") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "\x1b[48;2;") == null);
}

test "search keeps focused detail above filtered rows and shows zero matches" {
    const a = std.testing.allocator;
    const settings: config.Config = .{};
    var table: ProcessTable = .{};
    defer table.deinit(a);
    const focused: process_module.Entry = .{
        .pid = 12,
        .name = "focused",
        .command = "focused",
        .user = "dev",
        .state = 'S',
        .elapsed_seconds = 0,
        .rss_bytes = 0,
        .cpu = 0,
        .cpu_average = 0,
        .history = &.{},
        .history_head = 0,
        .previous_rank = 0,
    };
    var match = focused;
    match.pid = 43;
    match.name = "worker";
    match.command = "worker";
    try table.update(a, &.{ focused, match });
    table.startSearch();
    try table.edit(a, 'W');
    var frame: ProcessFrame = .{
        .size = .{ .rows = 18, .cols = 80 },
        .table = &table,
        .selected_io = null,
        .selected_history = &.{},
        .selected_history_head = 0,
        .memory_total = null,
        .visible = true,
        .settings = &settings,
    };
    var output: std.Io.Writer.Allocating = .init(a);
    defer output.deinit();
    try processes(&output.writer, frame);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), " 1/2 ") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), " 12 focused ") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "worker") != null);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, output.written(), "\x1b[48;2;"));
    try expectLineWidths(output.written(), 80, 18);

    for (0..table.query.len + 1) |_| try table.edit(a, 'x');
    try std.testing.expectEqual(table.query.len, table.query_len);
    try table.edit(a, null);
    try table.edit(a, 'Z');
    for ([_]usize{ 24, 40, 60, 80, 140 }) |width| {
        output.clearRetainingCapacity();
        frame.size.cols = width;
        try processes(&output.writer, frame);
        try std.testing.expect(std.mem.indexOf(u8, output.written(), " 0/2 ") != null);
        try std.testing.expect(std.mem.indexOf(u8, output.written(), "xZ") != null);
        try std.testing.expect(std.mem.indexOf(u8, output.written(), "No matches") != null);
        try std.testing.expect(std.mem.indexOf(u8, output.written(), "\x1b[48;2;") == null);
        try expectLineWidths(output.written(), width, 18);
    }
}

test "core panel targets configured width and caps at one half" {
    const settings: config.Config = .{};
    const core_usage: [32]f32 = @splat(0);
    const frame: CpuFrame = .{
        .size = .{ .rows = 24, .cols = 136 },
        .history = &.{},
        .history_head = 0,
        .usage = 0.5,
        .visible = true,
        .core_usage = &core_usage,
        .core_history = &.{},
        .core_history_len = 1024,
        .core_history_head = 0,
        .temperature_history = &.{},
        .temperature_history_head = 0,
        .temperature_celsius = null,
        .cpu_model = "Test CPU",
        .frequency_range = null,
        .power_watts = null,
        .load_average = null,
        .settings = &settings,
    };

    const regular = makeCoreLayout(frame, 134, 22);
    try std.testing.expect(regular.visible and !regular.tiny);
    try std.testing.expectEqual((22 - regular.outer_height) / 2, regular.top);
    try std.testing.expect(regular.outer_width >= divideRoundUp(134 * @as(usize, settings.inlay_width_percent), 100));
    try std.testing.expect(regular.outer_width <= divideRoundUp(134, 2));
    try std.testing.expectEqual(@as(usize, 16), regular.line_width);

    const wide = makeCoreLayout(frame, 178, 22);
    try std.testing.expect(wide.line_width > regular.line_width);
    try std.testing.expect(wide.left_padding <= 1);

    const compact = makeCoreLayout(frame, 78, 22);
    try std.testing.expect(compact.visible and !compact.tiny);
    try std.testing.expect(compact.outer_width <= divideRoundUp(78, 2));
    try std.testing.expect(compact.line_width < regular.line_width);

    var rollback_settings = settings;
    rollback_settings.inlay_line_w = 12;
    rollback_settings.inlay_width_percent = 33;
    var rollback_frame = frame;
    rollback_frame.settings = &rollback_settings;
    const rollback = makeCoreLayout(rollback_frame, 134, 22);
    try std.testing.expect(rollback.outer_width < regular.outer_width);
    try std.testing.expectEqual(@as(usize, 12), rollback.line_width);

    const tiny = makeCoreLayout(frame, 78, 5);
    try std.testing.expect(tiny.visible and tiny.tiny);

    const laptop_usage: [8]f32 = @splat(0);
    var laptop_frame = frame;
    laptop_frame.core_usage = &laptop_usage;
    const laptop = makeCoreLayout(laptop_frame, 158, 8);
    try std.testing.expect(laptop.visible and !laptop.tiny);
    try std.testing.expectEqual(@as(usize, 2), laptop.columns);
    try std.testing.expectEqual(@as(usize, 4), laptop.rows_per_column);
    try std.testing.expectEqual(@as(usize, 8), laptop.outer_height);

    const roomy_laptop = makeCoreLayout(laptop_frame, 158, 14);
    try std.testing.expect(roomy_laptop.visible and !roomy_laptop.tiny);
    try std.testing.expectEqual(@as(usize, 1), roomy_laptop.columns);
    try std.testing.expectEqual(@as(usize, 8), roomy_laptop.rows_per_column);
    try std.testing.expectEqual(@as(usize, 12), roomy_laptop.outer_height);
    try std.testing.expectEqual(@as(usize, 1), roomy_laptop.top);

    var legacy_top_settings = settings;
    legacy_top_settings.inlay_vpos = .top;
    laptop_frame.settings = &legacy_top_settings;
    const legacy_top_laptop = makeCoreLayout(laptop_frame, 158, 14);
    try std.testing.expectEqual(
        (14 - legacy_top_laptop.outer_height) / 2,
        legacy_top_laptop.top,
    );

    var legacy_bottom_settings = settings;
    legacy_bottom_settings.inlay_vpos = .bottom;
    laptop_frame.settings = &legacy_bottom_settings;
    const legacy_bottom_laptop = makeCoreLayout(laptop_frame, 158, 14);
    try std.testing.expectEqual(
        (14 - legacy_bottom_laptop.outer_height) / 2,
        legacy_bottom_laptop.top,
    );
}

test "CPU border centers battery and right aligns uptime" {
    const width: usize = 78;
    const label = "1 cpu";
    const status = " 42.0% ";
    const battery: battery_module.Reading = .{
        .percent = 73,
        .status = .discharging,
        .seconds_to_empty = 13_320,
    };
    var uptime_buffer: [48]u8 = undefined;
    const uptime_text = try formatUptimeIndicator(&uptime_buffer, 90_060);
    var time_buffer: [48]u8 = undefined;
    const battery_time = try formatBatteryTime(&time_buffer, battery.seconds_to_empty.?);
    const battery_width = batteryIndicatorWidth(battery, true, battery_time.len);
    const layout = cpuHeaderLayout(width, label.len, status.len, battery_width, uptime_text.len);

    try std.testing.expect(layout.show_status);
    try std.testing.expectEqual((width - battery_width) / 2, layout.battery_start.?);
    try std.testing.expectEqual(width - uptime_text.len, layout.uptime_start.?);
    try std.testing.expectEqualStrings(" up 1d 01:01 ", uptime_text);

    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    const colors: config.Colors = .{};
    try drawCpuTopBorder(
        &output.writer,
        width,
        label,
        status,
        battery,
        true,
        15,
        5,
        true,
        uptime_text,
        colors,
    );
    try std.testing.expect(std.mem.indexOf(u8, output.written(), " BAT ") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "  73% ") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "~3h42m left ") != null);
    try std.testing.expectEqual(@as(usize, 10), std.mem.count(u8, output.written(), "■"));
    try std.testing.expect(std.mem.indexOf(u8, output.written(), uptime_text) != null);
}

test "CPU border drops optional fields cleanly when narrow" {
    const battery: battery_module.Reading = .{ .percent = 73, .status = .discharging };
    const layout = cpuHeaderLayout(20, "1 cpu".len, " 42.0% ".len, batteryIndicatorWidth(battery, true, 0), " up 01:01 ".len);
    try std.testing.expect(!layout.show_status);
    try std.testing.expectEqual(@as(?usize, null), layout.battery_start);
    try std.testing.expectEqual(@as(?usize, 10), layout.uptime_start);
}

test "battery bar has ten stable segments and configurable charge colors" {
    const colors: config.Colors = .{
        .battery_full = .{ .r = 1, .g = 2, .b = 3 },
        .battery_high = .{ .r = 4, .g = 5, .b = 6 },
        .battery_mid = .{ .r = 7, .g = 8, .b = 9 },
        .battery_low = .{ .r = 10, .g = 11, .b = 12 },
        .battery_empty = .{ .r = 13, .g = 14, .b = 15 },
    };
    try std.testing.expectEqual(@as(usize, 0), batteryFilledSegments(0));
    try std.testing.expectEqual(@as(usize, 1), batteryFilledSegments(1));
    try std.testing.expectEqual(@as(usize, 2), batteryFilledSegments(20));
    try std.testing.expectEqual(@as(usize, 3), batteryFilledSegments(21));
    try std.testing.expectEqual(@as(usize, 10), batteryFilledSegments(100));
    try std.testing.expectEqual(colors.battery_full, batteryLevelColor(100, colors, 5));
    try std.testing.expectEqual(colors.battery_high, batteryLevelColor(79, colors, 5));
    try std.testing.expectEqual(colors.battery_mid, batteryLevelColor(59, colors, 5));
    try std.testing.expectEqual(colors.battery_low, batteryLevelColor(39, colors, 5));
    try std.testing.expectEqual(colors.battery_empty, batteryLevelColor(19, colors, 5));
    try std.testing.expectEqual(colors.battery_mid, batteryLevelColor(50, colors, 3));
}

test "disabling battery bar retains its percentage" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    const reading: battery_module.Reading = .{ .percent = 7, .status = .discharging };
    try drawBatteryIndicator(&output.writer, reading, false, 15, 5, true, "", .{});
    try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, output.written(), "■"));
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "DIS") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "   7% ") != null);
    try std.testing.expectEqual(@as(usize, 16), batteryIndicatorWidth(reading, false, 0));
}

test "battery time formats compactly and yields to the base indicator" {
    var buffer: [48]u8 = undefined;
    try std.testing.expectEqualStrings("~3h42m left ", try formatBatteryTime(&buffer, 13_320));
    try std.testing.expectEqualStrings("~1d02h left ", try formatBatteryTime(&buffer, 93_600));

    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    const battery: battery_module.Reading = .{
        .percent = 73,
        .status = .discharging,
        .seconds_to_empty = 13_320,
    };
    try drawCpuTopBorder(
        &output.writer,
        58,
        "1 cpu",
        " 42.0% ",
        battery,
        true,
        15,
        5,
        true,
        " up 01:01 ",
        .{},
    );
    try std.testing.expect(std.mem.indexOf(u8, output.written(), " BAT ") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "left") == null);
}

test "battery status distinguishes states and threshold colors" {
    try std.testing.expectEqualStrings("DIS", batteryStatusIndicator(.discharging).label);
    try std.testing.expectEqualStrings("AC", batteryStatusIndicator(.full).label);
    try std.testing.expectEqualStrings("AC", batteryStatusIndicator(.not_charging).label);
    try std.testing.expectEqualStrings("CHG", batteryStatusIndicator(.charging).label);
    try std.testing.expectEqualStrings("UNK", batteryStatusIndicator(.unknown).label);

    const colors: config.Colors = .{
        .text = .{ .r = 1, .g = 1, .b = 1 },
        .battery_charging = .{ .r = 2, .g = 2, .b = 2 },
        .battery_critical = .{ .r = 3, .g = 3, .b = 3 },
        .battery_danger = .{ .r = 4, .g = 4, .b = 4 },
    };
    try std.testing.expectEqual(colors.battery_charging, batteryStatusColor(.{ .percent = 50, .status = .charging }, 15, colors));
    try std.testing.expectEqual(colors.text, batteryStatusColor(.{ .percent = 16, .status = .discharging }, 15, colors));
    try std.testing.expectEqual(colors.battery_critical, batteryStatusColor(.{ .percent = 15, .status = .discharging }, 15, colors));
    try std.testing.expectEqual(colors.battery_critical, batteryStatusColor(.{ .percent = 6, .status = .discharging }, 15, colors));
    try std.testing.expectEqual(colors.battery_danger, batteryStatusColor(.{ .percent = 5, .status = .discharging }, 15, colors));
    try std.testing.expectEqual(colors.text, batteryStatusColor(.{ .percent = 100, .status = .full }, 15, colors));
    try std.testing.expectEqual(colors.text, batteryStatusColor(.{ .percent = 80, .status = .not_charging }, 15, colors));
    try std.testing.expectEqual(colors.battery_critical, batteryStatusColor(.{ .percent = 80, .status = .unknown }, 15, colors));
}

test "uptime border format omits days below twenty four hours" {
    var buffer: [48]u8 = undefined;
    try std.testing.expectEqualStrings(" up 02:03 ", try formatUptimeIndicator(&buffer, 7_380));
}

test "core mini graph applies the inclusive usage cutoff before coloring each sample" {
    var settings: config.Config = .{ .inlay_heat_source = .temperature };
    const history = [_]f32{ 0.0499, 0.05, 0.75 };
    const frame: CpuFrame = .{
        .size = .{ .rows = 8, .cols = 30 },
        .history = &.{},
        .history_head = 0,
        .usage = 0,
        .visible = true,
        .core_usage = &.{0.75},
        .core_history = &history,
        .core_history_len = history.len,
        .core_history_head = 0,
        .temperature_history = &.{ 90, 40, 65 },
        .temperature_history_head = 0,
        .temperature_celsius = 65,
        .cpu_model = "CPU",
        .frequency_range = null,
        .power_watts = null,
        .load_average = null,
        .settings = &settings,
    };

    try std.testing.expectEqual(mini_graph.Sample{}, coreMiniSample(frame, &history, 0, history.len, 0));
    try std.testing.expectEqual(mini_graph.sample(0.05, 0), coreMiniSample(frame, &history, 0, history.len, 1));
    try std.testing.expectEqual(mini_graph.sample(0.75, 0.5), coreMiniSample(frame, &history, 0, history.len, 2));

    settings.inlay_graph_min_percent = 0;
    settings.inlay_heat_source = .usage;
    try std.testing.expectEqual(mini_graph.sample(0.0499, 0.0499), coreMiniSample(frame, &history, 0, history.len, 0));
}

test "core mini graph advances one Braille dot column per sample" {
    const settings: config.Config = .{};
    const core_usage = [_]f32{0};
    const history = [_]f32{ 0.37, 0, 0, 0 };
    var frame: CpuFrame = .{
        .size = .{ .rows = 8, .cols = 30 },
        .history = &.{},
        .history_head = 0,
        .usage = 0,
        .visible = true,
        .core_usage = &core_usage,
        .core_history = &history,
        .core_history_len = history.len,
        .core_history_head = 1,
        .temperature_history = &.{},
        .temperature_history_head = 0,
        .temperature_celsius = null,
        .cpu_model = "CPU",
        .frequency_range = null,
        .power_watts = null,
        .load_average = null,
        .settings = &settings,
    };
    const layout: CoreLayout = .{ .label_width = 2, .line_width = 4 };
    var first: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer first.deinit();
    var second: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer second.deinit();
    var expected_first: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected_first.deinit();
    var expected_second: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected_second.deinit();

    try drawCoreEntry(&first.writer, frame, layout, 0);
    frame.core_history_head = 2;
    try drawCoreEntry(&second.writer, frame, layout, 0);
    const active = heatColor(0.37, coreRamp(settings));
    try setRgb(&expected_first.writer, settings.colors.inlay_idle);
    for (0..3) |_| try writeBraille(&expected_first.writer, 0xc0);
    try setRgb(&expected_first.writer, active);
    try writeBraille(&expected_first.writer, mini_graph.mask(mini_graph.sample(0, 0), mini_graph.sample(0.37, 0.37)));
    try setRgb(&expected_second.writer, settings.colors.inlay_idle);
    for (0..3) |_| try writeBraille(&expected_second.writer, 0xc0);
    try setRgb(&expected_second.writer, active);
    try writeBraille(&expected_second.writer, mini_graph.mask(mini_graph.sample(0.37, 0.37), mini_graph.sample(0, 0)));
    try std.testing.expect(std.mem.indexOf(u8, first.written(), expected_first.written()) != null);
    try std.testing.expect(std.mem.indexOf(u8, second.written(), expected_second.written()) != null);
}

test "CPU bar supports line and block styles" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    const colors: config.Colors = .{};

    try drawLineBar(&output.writer, 0.5, 8, usageRamp(colors), colors.inlay_idle);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "▄") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "█") == null);

    output.clearRetainingCapacity();
    try drawBlockBar(&output.writer, 0.5, 8, usageRamp(colors), colors.inlay_idle);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "█") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "▄") == null);
}

test "temperature units and Fahrenheit heat ramp" {
    try std.testing.expectApproxEqAbs(@as(f32, 32), temperatureInUnit(0, .fahrenheit), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), temperatureInUnit(0, .celsius), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 273.15), temperatureInUnit(0, .kelvin), 0.001);

    const settings: config.Config = .{};
    try std.testing.expectApproxEqAbs(@as(f32, 0), temperatureRatio(32.2222, settings), 0.001); // 90 F
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), temperatureRatio(48.8889, settings), 0.001); // 120 F
    try std.testing.expectApproxEqAbs(@as(f32, 1), temperatureRatio(65.5556, settings), 0.001); // 150 F
}

test "temperature readout follows configured unit" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try writeTemperature(&output.writer, 0, .fahrenheit);
    try std.testing.expectEqualStrings(" 32F", output.written());
    output.clearRetainingCapacity();
    try writeTemperature(&output.writer, 0, .celsius);
    try std.testing.expectEqualStrings("  0C", output.written());
    output.clearRetainingCapacity();
    try writeTemperature(&output.writer, null, .fahrenheit);
    try std.testing.expectEqualStrings(" --F", output.written());
}

test "frequency title supports GHz and MHz" {
    var buffer: [32]u8 = undefined;
    const range: cpu_module.FrequencyRange = .{ .min_mhz = 2106.4, .max_mhz = 4121.4 };
    try std.testing.expectEqualStrings("2.11-4.12GHz", try formatFrequency(&buffer, range, .ghz));
    try std.testing.expectEqualStrings("2106-4121MHz", try formatFrequency(&buffer, range, .mhz));
}

test "M1 measured cluster clocks occupy the existing CPU inlay frequency title" {
    comptime {
        @setEvalBranchQuota(100_000);
        var settings: config.Config = .{};
        var frame: CpuFrame = .{
            .size = .{ .rows = 24, .cols = 160 },
            .history = &.{},
            .history_head = 0,
            .usage = 0,
            .visible = true,
            .core_usage = &.{},
            .core_history = &.{},
            .core_history_len = 0,
            .core_history_head = 0,
            .temperature_history = &.{},
            .temperature_history_head = 0,
            .temperature_celsius = null,
            .cpu_model = "Apple M1 Pro",
            .frequency_range = .{ .min_mhz = 972, .max_mhz = 3100 },
            .power_watts = null,
            .load_average = null,
            .settings = &settings,
        };
        var buffer: [4096]u8 = undefined;
        var writer = std.Io.Writer.fixed(&buffer);
        try drawPanelTitle(&writer, frame, 64);
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), "Apple M1 Pro") != null);
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), "0.97-3.10GHz") != null);
        settings.frequency_unit = .mhz;
        writer = std.Io.Writer.fixed(&buffer);
        try drawPanelTitle(&writer, frame, 64);
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), "972-3100MHz") != null);
        frame.frequency_range = null;
        writer = std.Io.Writer.fixed(&buffer);
        try drawPanelTitle(&writer, frame, 64);
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), "MHz") == null);
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), "GHz") == null);
    }
}

test "CPU footer formats watts and load averages" {
    var buffer: [32]u8 = undefined;
    try std.testing.expectEqualStrings("23.8W", try formatPower(&buffer, 23.814, false));
    try std.testing.expectEqualStrings("--W", try formatPower(&buffer, null, false));
    try std.testing.expectEqualStrings("denied", try formatPower(&buffer, null, true));
    try std.testing.expectEqualStrings("23.8W", try formatPower(&buffer, 23.814, true));
    const load: cpu_module.LoadAverage = .{ .one = 1.25, .five = 0.75, .fifteen = 0.5 };
    try std.testing.expectEqualStrings("1.25 0.75 0.50", try formatLoad(&buffer, load, false));
    try std.testing.expectEqualStrings("1.25", try formatLoad(&buffer, load, true));
}

test "memory used bar reserves a distinct compressed segment" {
    const counts = memoryBarCounts(10, 0.6, 0.2);
    try std.testing.expectEqual(@as(usize, 4), counts.normal);
    try std.testing.expectEqual(@as(usize, 2), counts.compressed);

    const tiny = memoryBarCounts(10, 0.1, 0.01);
    try std.testing.expectEqual(@as(usize, 1), tiny.compressed);
}

test "compact RAM bars have equal widths and dim the compressed label" {
    const settings: config.Config = .{};
    var used: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer used.deinit();
    var free: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer free.deinit();

    try drawMemoryCompactMeter(
        &used.writer,
        50,
        "Used",
        true,
        47 * 1024 * 1024 * 1024,
        0.47,
        0.08,
        settings.colors.mem_used,
        settings,
    );
    try drawMemoryCompactMeter(
        &free.writer,
        50,
        "Free",
        false,
        1536 * 1024 * 1024,
        0.015,
        0,
        settings.colors.mem_free,
        settings,
    );

    try std.testing.expect(std.mem.indexOf(u8, used.written(), "Used \x1b[2m(comp)\x1b[22m") != null);
    try std.testing.expectEqual(
        std.mem.count(u8, used.written(), "■"),
        std.mem.count(u8, free.written(), "■"),
    );
    try std.testing.expectEqual(@as(usize, 50 - memory_compact_label_width - memory_compact_value_width - 6), std.mem.count(u8, used.written(), "■"));
}

test "compressed RAM presentation can be disabled" {
    var settings: config.Config = .{};
    settings.memory_show_compressed = false;
    const stats: memory_module.Stats = .{
        .total = 64 * 1024 * 1024 * 1024,
        .used = 32 * 1024 * 1024 * 1024,
        .available = 32 * 1024 * 1024 * 1024,
        .cached = 16 * 1024 * 1024 * 1024,
        .free = 8 * 1024 * 1024 * 1024,
        .compressed = 4 * 1024 * 1024 * 1024,
        .swap_total = 8 * 1024 * 1024 * 1024,
        .swap_used = 0,
        .swap_free = 8 * 1024 * 1024 * 1024,
    };
    try std.testing.expectEqual(@as(f32, 0), compressedFraction(stats, settings));

    var label: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer label.deinit();
    try writeMemoryCompactLabel(&label.writer, "Used", settings.memory_show_compressed, settings.colors.text);
    try std.testing.expect(std.mem.indexOf(u8, label.written(), "(comp)") == null);

    var summary: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer summary.deinit();
    try drawMemorySummaryRow(&summary.writer, 40, 0, stats, settings);
    try std.testing.expect(std.mem.indexOf(u8, summary.written(), " C ") == null);
}

test "full and vertical RAM layouts dim the comp suffix" {
    const colors: config.Colors = .{};
    var full: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer full.deinit();
    var vertical: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer vertical.deinit();

    try writeMemoryUsedRow(&full.writer, 32, "32.0 GiB", true, colors.text);
    try writeCenteredMemoryUsedLabel(&vertical.writer, 15, colors.text);
    try std.testing.expect(std.mem.indexOf(u8, full.written(), "Used \x1b[2m(comp)\x1b[22m:") != null);
    try std.testing.expect(std.mem.indexOf(u8, vertical.written(), "Used \x1b[2m(comp)\x1b[22m") != null);
}

test "page activity uses compact rates and mini braille histories" {
    var buffer: [16]u8 = undefined;
    try std.testing.expectEqualStrings("0B/s", try formatPageRate(&buffer, 0));
    try std.testing.expectEqualStrings("1.5M/s", try formatPageRate(&buffer, 1.5 * 1024 * 1024));

    const page_in = [_]f64{ 0, 0.5, 1, 1 };
    const page_out = [_]f64{ 0, 0.25, 1, 1 };
    const activity: memory_module.PageActivity = .{
        .page_in_bytes_per_second = 64 * 1024,
        .page_out_bytes_per_second = 64 * 1024,
        .page_in_history = &page_in,
        .page_out_history = &page_out,
        .history_head = 0,
    };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try drawPageActivityRow(&output.writer, 60, activity, .{}, null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "PgIn") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "PgOut") != null);
    var page_glyph: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer page_glyph.deinit();
    try writeBraille(&page_glyph.writer, mini_graph.mask(mini_graph.sample(1, 1), mini_graph.sample(1, 1)));
    try std.testing.expect(std.mem.indexOf(u8, output.written(), page_glyph.written()) != null);

    var idle_rate: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer idle_rate.deinit();
    var busy_rate: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer busy_rate.deinit();
    try drawPageActivityHalf(&idle_rate.writer, 34, "PgIn", 0, &page_in, 0, false, .{}, null);
    try drawPageActivityHalf(&busy_rate.writer, 34, "PgIn", 200 * 1024, &page_in, 0, false, .{}, null);
    try std.testing.expectEqual(idle_rate.written().len, busy_rate.written().len);

    var default_label: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer default_label.deinit();
    const default_colors: config.Colors = .{};
    try setRgb(&default_label.writer, default_colors.text);
    try default_label.writer.writeAll("PgIn");
    try std.testing.expect(std.mem.indexOf(u8, idle_rate.written(), default_label.written()) != null);

    var default_rate: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer default_rate.deinit();
    try setRgb(&default_rate.writer, default_colors.text);
    try default_rate.writer.writeAll("    0B/s");
    try std.testing.expect(std.mem.indexOf(u8, idle_rate.written(), default_rate.written()) != null);
}

test "page activity advances one Braille dot column per sample" {
    const settings: config.Config = .{};
    const history = [_]f64{ 0, 0, 0, 0.5 };
    var first: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer first.deinit();
    var second: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer second.deinit();
    var expected: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer expected.deinit();

    try drawPageHistory(&first.writer, 4, &history, 0, false, settings, null);
    try drawPageHistory(&second.writer, 4, &history, 1, false, settings, null);
    const active = heatColor(0.5, .{
        .start = settings.colors.graph,
        .middle = settings.colors.graph_mid,
        .end = settings.colors.graph_high,
    });
    try setRgb(&expected.writer, settings.colors.inlay_idle);
    for (0..3) |_| try writeBraille(&expected.writer, 0xc0);
    try setRgb(&expected.writer, active);
    try writeBraille(&expected.writer, mini_graph.mask(mini_graph.sample(0, 0), mini_graph.sample(0.5, 0.5)));
    try std.testing.expectEqualStrings(expected.written(), first.written());
    expected.clearRetainingCapacity();
    try setRgb(&expected.writer, settings.colors.inlay_idle);
    for (0..3) |_| try writeBraille(&expected.writer, 0xc0);
    try setRgb(&expected.writer, active);
    try writeBraille(&expected.writer, mini_graph.mask(mini_graph.sample(0.5, 0.5), mini_graph.sample(0, 0)));
    try std.testing.expectEqualStrings(expected.written(), second.written());
}

test "short shared memory pane keeps stacked page activity" {
    const settings: config.Config = .{};
    const history: [4]f64 = @splat(0);
    const stats: memory_module.Stats = .{
        .total = 16 * 1024 * 1024 * 1024,
        .used = 8 * 1024 * 1024 * 1024,
        .available = 8 * 1024 * 1024 * 1024,
        .cached = 4 * 1024 * 1024 * 1024,
        .free = 2 * 1024 * 1024 * 1024,
        .compressed = 0,
        .swap_total = 4 * 1024 * 1024 * 1024,
        .swap_used = 0,
        .swap_free = 4 * 1024 * 1024 * 1024,
    };
    const activity: memory_module.PageActivity = .{
        .page_in_bytes_per_second = 0,
        .page_out_bytes_per_second = 0,
        .page_in_history = &history,
        .page_out_history = &history,
        .history_head = 0,
    };
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try memory(&output.writer, .{
        .size = .{ .rows = 8, .cols = 50 },
        .stats = stats,
        .page_activity = activity,
        .stack_page_activity = true,
        .visible = true,
        .settings = &settings,
    });
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "PgIn") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "PgOut") != null);
}

test "selected process graph advances one Braille column per update" {
    const history = [_]f32{ 0.5, 0, 0, 0 };
    var first: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer first.deinit();
    var second: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer second.deinit();
    var right_glyph: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer right_glyph.deinit();
    var left_glyph: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer left_glyph.deinit();

    try drawSelectedProcessGraphRow(&first.writer, 1, 1, 0, &history, 1, .{}, null);
    try drawSelectedProcessGraphRow(&second.writer, 1, 1, 0, &history, 2, .{}, null);
    try writeBraille(&right_glyph.writer, graph.brailleMask(0, 0.5, 1, 0));
    try writeBraille(&left_glyph.writer, graph.brailleMask(0.5, 0, 1, 0));
    try std.testing.expect(std.mem.indexOf(u8, first.written(), right_glyph.written()) != null);
    try std.testing.expect(std.mem.indexOf(u8, second.written(), left_glyph.written()) != null);
}
