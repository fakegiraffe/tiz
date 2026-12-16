const std = @import("std");

pub const CpuGraph = enum {
    block,
    braille,
};

pub const GraphRenderer = enum {
    auto,
    kitty,
    braille,
};

pub const MiniGraphCap = enum {
    rounded,
    block,
};

pub const InlayVPos = enum { top, middle, bottom };
pub const InlayPercent = enum { off, right };
pub const InlayHeatSource = enum { usage, temperature };
pub const InlayCpuBar = enum { line, blocks };
pub const TemperatureUnit = enum { fahrenheit, celsius, kelvin };
pub const FrequencyUnit = enum { mhz, ghz };
pub const MemoryGraph = enum { horizontal, vertical };
pub const ProcessSort = enum { cpu_lazy, cpu_direct, memory, pid, name };
pub const LayoutPrimary = enum { process, cpu, memory, disk, pressure, network, balanced };
pub const max_disk_mounts = 16;
pub const max_disk_path = 128;
pub const max_network_interface = 15;

pub const DiskMount = struct {
    bytes: [max_disk_path]u8 = @splat(0),
    len: u8 = 0,

    pub fn path(self: *const DiskMount) []const u8 {
        return self.bytes[0..self.len];
    }
};

pub const NetworkInterface = struct {
    bytes: [max_network_interface]u8 = @splat(0),
    len: u8 = 0,

    pub fn name(self: *const NetworkInterface) []const u8 {
        return self.bytes[0..self.len];
    }
};

pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
};

pub const Colors = struct {
    border: Color = .{ .r = 0x44, .g = 0x44, .b = 0x44 },
    title: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    graph: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    graph_mid: Color = .{ .r = 0x10, .g = 0xee, .b = 0x9c },
    graph_high: Color = .{ .r = 0xff, .g = 0x00, .b = 0x80 },
    process: Color = .{ .r = 0x10, .g = 0xee, .b = 0x9c },
    process_control: Color = .{ .r = 0xff, .g = 0x92, .b = 0x15 },
    process_cursor_bg: Color = .{ .r = 0xff, .g = 0x00, .b = 0x80 },
    process_cursor_fg: Color = .{ .r = 0xc8, .g = 0xc8, .b = 0xc8 },
    temperature: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    temperature_warm: Color = .{ .r = 0xff, .g = 0xd7, .b = 0x00 },
    temperature_mid: Color = .{ .r = 0xff, .g = 0x92, .b = 0x15 },
    temperature_hot: Color = .{ .r = 0xff, .g = 0x00, .b = 0x00 },
    temperature_high: Color = .{ .r = 0xff, .g = 0x00, .b = 0x80 },
    battery_full: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    battery_high: Color = .{ .r = 0xff, .g = 0xd7, .b = 0x00 },
    battery_mid: Color = .{ .r = 0xff, .g = 0x92, .b = 0x15 },
    battery_low: Color = .{ .r = 0xff, .g = 0x00, .b = 0x00 },
    battery_empty: Color = .{ .r = 0xff, .g = 0x00, .b = 0x80 },
    battery_charging: Color = .{ .r = 0x10, .g = 0xee, .b = 0x9c },
    battery_critical: Color = .{ .r = 0xff, .g = 0x92, .b = 0x15 },
    battery_danger: Color = .{ .r = 0xff, .g = 0x00, .b = 0x00 },
    text: Color = .{ .r = 0xc8, .g = 0xc8, .b = 0xc8 },
    inlay_border: Color = .{ .r = 0x44, .g = 0x44, .b = 0x44 },
    inlay_label: Color = .{ .r = 0xc8, .g = 0xc8, .b = 0xc8 },
    inlay_graph: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    inlay_percent: Color = .{ .r = 0xc8, .g = 0xc8, .b = 0xc8 },
    inlay_idle: Color = .{ .r = 0x33, .g = 0x33, .b = 0x33 },
    mem_used: Color = .{ .r = 0xff, .g = 0x92, .b = 0x15 },
    mem_available: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    mem_cached: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    mem_free: Color = .{ .r = 0x10, .g = 0xee, .b = 0x9c },
    mem_swap_used: Color = .{ .r = 0xff, .g = 0x92, .b = 0x15 },
    mem_swap_free: Color = .{ .r = 0x10, .g = 0xee, .b = 0x9c },
    mem_bar_background: Color = .{ .r = 0x33, .g = 0x33, .b = 0x33 },
    mem_compressed: Color = .{ .r = 0xb0, .g = 0x6f, .b = 0xff },
    disk_used: Color = .{ .r = 0xff, .g = 0x92, .b = 0x15 },
    disk_used_high: Color = .{ .r = 0xff, .g = 0x00, .b = 0x80 },
    disk_free: Color = .{ .r = 0x10, .g = 0xee, .b = 0x9c },
    disk_free_high: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    disk_io: Color = .{ .r = 0x10, .g = 0xee, .b = 0x9c },
    disk_read: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    disk_write: Color = .{ .r = 0xff, .g = 0x00, .b = 0x80 },
    pressure: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    pressure_mid: Color = .{ .r = 0xff, .g = 0x92, .b = 0x15 },
    pressure_high: Color = .{ .r = 0xff, .g = 0x00, .b = 0x80 },
    network_download: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    network_download_mid: Color = .{ .r = 0x10, .g = 0xee, .b = 0x9c },
    network_download_high: Color = .{ .r = 0xff, .g = 0x92, .b = 0x15 },
    network_upload: Color = .{ .r = 0x10, .g = 0xee, .b = 0x9c },
    network_upload_mid: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    network_upload_high: Color = .{ .r = 0xff, .g = 0x00, .b = 0x80 },
    gpu: Color = .{ .r = 0x23, .g = 0x8f, .b = 0xff },
    gpu_mid: Color = .{ .r = 0x10, .g = 0xee, .b = 0x9c },
    gpu_high: Color = .{ .r = 0xff, .g = 0x00, .b = 0x80 },
    gpu_memory: Color = .{ .r = 0xb0, .g = 0x6f, .b = 0xff },
    gpu_power: Color = .{ .r = 0xff, .g = 0x92, .b = 0x15 },
};

pub const Config = struct {
    refresh_ms: u64 = 1000,
    layout_primary: LayoutPrimary = .process,
    cpu_graph: CpuGraph = .braille,
    graph_renderer: GraphRenderer = .auto,
    mini_graph_cap: MiniGraphCap = .rounded,
    core_inlay: bool = true,
    cpu_compact: bool = true,
    inlay_line_w: usize = 16,
    inlay_graph_min_percent: u8 = 5,
    inlay_width_percent: u8 = 40,
    // Retained so existing configuration files continue to parse. The core
    // inlay is now always vertically centered.
    inlay_vpos: InlayVPos = .middle,
    inlay_percent: InlayPercent = .right,
    inlay_percent_heat: bool = true,
    inlay_heat_source: InlayHeatSource = .usage,
    inlay_temp_cool: f32 = 40,
    inlay_temp_hot: f32 = 90,
    inlay_cpu_bar: InlayCpuBar = .line,
    temperature_unit: TemperatureUnit = .fahrenheit,
    cpu_temp_cold: f32 = 90,
    cpu_temp_critical: f32 = 150,
    temperature_color_steps: u8 = 5,
    temperature_bar_gradient: bool = true,
    frequency_unit: FrequencyUnit = .ghz,
    battery_bar: bool = true,
    battery_critical_percent: u8 = 15,
    battery_color_steps: u8 = 5,
    battery_bar_gradient: bool = true,
    gpu_panel: bool = true,
    memory_panel: bool = true,
    memory_graph: MemoryGraph = .horizontal,
    memory_show_swap: bool = true,
    memory_show_compressed: bool = true,
    memory_page_activity: bool = true,
    disk_panel: bool = true,
    disk_show_free: bool = false,
    disk_io_direction: bool = true,
    disk_pressure_cards: bool = true,
    disk_mounts: [max_disk_mounts]DiskMount = defaultDiskMounts(),
    disk_mount_count: u8 = if (@import("darwin.zig").enabled) 1 else 4,
    pressure_panel: bool = true,
    network_panel: bool = true,
    network_interface: NetworkInterface = defaultNetworkInterface(),
    process_panel: bool = true,
    process_sort: ProcessSort = .cpu_lazy,
    process_per_core: bool = true,
    process_cpu_graphs: bool = true,
    colors: Colors = .{},

    pub fn configuredDiskMounts(self: *const Config) []const DiskMount {
        return self.disk_mounts[0..self.disk_mount_count];
    }

    pub fn configuredNetworkInterface(self: *const Config) []const u8 {
        return self.network_interface.name();
    }
};

pub fn errorWasReported(err: anyerror) bool {
    return switch (err) {
        error.InvalidConfig, error.UnknownConfigKey, error.UnknownThemeKey => true,
        else => false,
    };
}

const ParseDiagnostic = struct {
    line_number: usize = 0,
    line: []const u8 = "",
    key: []const u8 = "",
    value: []const u8 = "",
    detail: ?[]const u8 = null,
};

fn defaultDiskMounts() [max_disk_mounts]DiskMount {
    var mounts: [max_disk_mounts]DiskMount = @splat(.{});
    setDiskMount(&mounts[0], "/boot");
    if (@import("darwin.zig").enabled) {
        setDiskMount(&mounts[0], "/");
        return mounts;
    }
    setDiskMount(&mounts[1], "/");
    setDiskMount(&mounts[2], "/mnt/backup");
    setDiskMount(&mounts[3], "/mnt/clone");
    return mounts;
}

fn setDiskMount(mount: *DiskMount, path: []const u8) void {
    @memset(&mount.bytes, 0);
    @memcpy(mount.bytes[0..path.len], path);
    mount.len = @intCast(path.len);
}

fn defaultNetworkInterface() NetworkInterface {
    var interface: NetworkInterface = .{};
    setNetworkInterface(&interface, if (@import("darwin.zig").enabled) "en0" else "enp6s0");
    return interface;
}

fn setNetworkInterface(interface: *NetworkInterface, name: []const u8) void {
    @memset(&interface.bytes, 0);
    @memcpy(interface.bytes[0..name.len], name);
    interface.len = @intCast(name.len);
}

pub fn load(init: std.process.Init) !Config {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var path_override: ?[]const u8 = null;

    var index: usize = 1;
    while (index < args.len) : (index += 1) {
        if (!std.mem.eql(u8, args[index], "-c") or index + 1 >= args.len) {
            return error.InvalidArguments;
        }
        index += 1;
        path_override = args[index];
    }

    var path_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = path_override orelse path: {
        const home = init.environ_map.get("HOME") orelse return Config{};
        break :path try std.fmt.bufPrint(&path_buffer, "{s}/.config/tiz/tiz.conf", .{home});
    };

    const file = std.Io.Dir.cwd().openFile(init.io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => if (path_override == null) return Config{} else return err,
        else => return err,
    };
    defer file.close(init.io);

    var data_buffer: [64 * 1024]u8 = undefined;
    const length = try file.readPositionalAll(init.io, &data_buffer, 0);
    if (length == data_buffer.len) return error.ConfigTooLarge;

    var result = Config{};
    var diagnostic: ParseDiagnostic = .{};
    const theme_name = findThemeDetailed(data_buffer[0..length], &diagnostic) catch |err| {
        reportParseError(path, err, diagnostic);
        return err;
    };
    if (theme_name) |name| {
        var theme_path_buffer: [std.fs.max_path_bytes]u8 = undefined;
        const theme_path = if (std.fs.path.isAbsolute(name))
            name
        else
            try std.fmt.bufPrint(&theme_path_buffer, "{s}/{s}", .{
                std.fs.path.dirname(path) orelse ".",
                name,
            });

        const theme_file = try std.Io.Dir.openFileAbsolute(init.io, theme_path, .{});
        defer theme_file.close(init.io);
        var theme_buffer: [64 * 1024]u8 = undefined;
        const theme_length = try theme_file.readPositionalAll(init.io, &theme_buffer, 0);
        if (theme_length == theme_buffer.len) return error.ConfigTooLarge;
        diagnostic = .{};
        parseThemeDetailed(theme_buffer[0..theme_length], &result.colors, &diagnostic) catch |err| {
            reportParseError(theme_path, err, diagnostic);
            return err;
        };
    }
    diagnostic = .{};
    parseDetailed(data_buffer[0..length], &result, &diagnostic) catch |err| {
        reportParseError(path, err, diagnostic);
        return err;
    };
    return result;
}

fn findThemeDetailed(data: []const u8, diagnostic: ?*ParseDiagnostic) !?[]const u8 {
    var result: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, data, '\n');
    var line_number: usize = 0;
    while (lines.next()) |raw_line| {
        line_number += 1;
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        setDiagnosticLine(diagnostic, line_number, line);
        const separator = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidConfig;
        const key = std.mem.trim(u8, line[0..separator], " \t");
        const value = std.mem.trim(u8, line[separator + 1 ..], " \t");
        setDiagnosticEntry(diagnostic, key, value);
        if (!std.mem.eql(u8, key, "theme")) continue;
        if (result != null) {
            setDiagnosticDetail(diagnostic, "theme may only be specified once");
            return error.InvalidConfig;
        }
        if (value.len == 0) return error.InvalidConfig;
        result = value;
    }
    return result;
}

fn parseTheme(data: []const u8, colors: *Colors) !void {
    return parseThemeDetailed(data, colors, null);
}

fn parseThemeDetailed(data: []const u8, colors: *Colors, diagnostic: ?*ParseDiagnostic) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    var line_number: usize = 0;
    while (lines.next()) |raw_line| {
        line_number += 1;
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        setDiagnosticLine(diagnostic, line_number, line);
        const separator = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidConfig;
        const key = std.mem.trim(u8, line[0..separator], " \t");
        const value = std.mem.trim(u8, line[separator + 1 ..], " \t");
        setDiagnosticEntry(diagnostic, key, value);
        if (!try applyColor(key, value, colors)) return error.UnknownThemeKey;
    }
}

fn parse(data: []const u8, config: *Config) !void {
    return parseDetailed(data, config, null);
}

fn parseDetailed(data: []const u8, config: *Config, diagnostic: ?*ParseDiagnostic) !void {
    var lines = std.mem.splitScalar(u8, data, '\n');
    var line_number: usize = 0;
    while (lines.next()) |raw_line| {
        line_number += 1;
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;

        setDiagnosticLine(diagnostic, line_number, line);
        const separator = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidConfig;
        const key = std.mem.trim(u8, line[0..separator], " \t");
        const value = std.mem.trim(u8, line[separator + 1 ..], " \t");
        setDiagnosticEntry(diagnostic, key, value);

        if (std.mem.eql(u8, key, "theme")) {
            // Loaded before this pass so local color entries always win.
        } else if (std.mem.eql(u8, key, "refresh_ms")) {
            config.refresh_ms = std.fmt.parseInt(u64, value, 10) catch return error.InvalidConfig;
            if (config.refresh_ms < 100 or config.refresh_ms > 60_000) return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "layout_primary") or std.mem.eql(u8, key, "primary_panel")) {
            config.layout_primary = parseLayoutPrimary(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "cpu_graph")) {
            config.cpu_graph = std.meta.stringToEnum(CpuGraph, value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "graph_renderer") or std.mem.eql(u8, key, "mini_graph_renderer")) {
            config.graph_renderer = std.meta.stringToEnum(GraphRenderer, value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "mini_graph_cap")) {
            config.mini_graph_cap = std.meta.stringToEnum(MiniGraphCap, value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "core_inlay") or std.mem.eql(u8, key, "inlay")) {
            config.core_inlay = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "cpu_compact")) {
            config.cpu_compact = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "inlay_line_w")) {
            config.inlay_line_w = std.fmt.parseInt(usize, value, 10) catch return error.InvalidConfig;
            if (config.inlay_line_w < 4 or config.inlay_line_w > 40) return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "inlay_graph_min_percent")) {
            config.inlay_graph_min_percent = std.fmt.parseInt(u8, value, 10) catch return error.InvalidConfig;
            if (config.inlay_graph_min_percent > 100) return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "inlay_width_percent")) {
            config.inlay_width_percent = std.fmt.parseInt(u8, value, 10) catch return error.InvalidConfig;
            if (config.inlay_width_percent < 33 or config.inlay_width_percent > 50) return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "inlay_vpos")) {
            config.inlay_vpos = std.meta.stringToEnum(InlayVPos, value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "inlay_percent")) {
            config.inlay_percent = std.meta.stringToEnum(InlayPercent, value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "inlay_percent_heat")) {
            config.inlay_percent_heat = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "inlay_heat_source") or std.mem.eql(u8, key, "inlay_color_source")) {
            config.inlay_heat_source = std.meta.stringToEnum(InlayHeatSource, value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "inlay_temp_cool")) {
            config.inlay_temp_cool = std.fmt.parseFloat(f32, value) catch return error.InvalidConfig;
            if (config.inlay_temp_cool < -50 or config.inlay_temp_cool > 200) return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "inlay_temp_hot")) {
            config.inlay_temp_hot = std.fmt.parseFloat(f32, value) catch return error.InvalidConfig;
            if (config.inlay_temp_hot < -50 or config.inlay_temp_hot > 200) return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "inlay_cpu_bar") or std.mem.eql(u8, key, "inlay_bar_style")) {
            config.inlay_cpu_bar = std.meta.stringToEnum(InlayCpuBar, value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "temperature_unit") or std.mem.eql(u8, key, "cpu_temp_unit")) {
            config.temperature_unit = parseTemperatureUnit(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "cpu_temp_cold")) {
            config.cpu_temp_cold = std.fmt.parseFloat(f32, value) catch return error.InvalidConfig;
            if (config.cpu_temp_cold < -459 or config.cpu_temp_cold > 1000) return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "cpu_temp_critical")) {
            config.cpu_temp_critical = std.fmt.parseFloat(f32, value) catch return error.InvalidConfig;
            if (config.cpu_temp_critical < -459 or config.cpu_temp_critical > 1000) return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "temperature_color_steps")) {
            config.temperature_color_steps = try parseColorSteps(value);
        } else if (std.mem.eql(u8, key, "temperature_bar_gradient")) {
            config.temperature_bar_gradient = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "frequency_unit") or std.mem.eql(u8, key, "cpu_frequency_unit")) {
            config.frequency_unit = std.meta.stringToEnum(FrequencyUnit, value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "battery_bar")) {
            config.battery_bar = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "battery_critical_percent")) {
            config.battery_critical_percent = std.fmt.parseInt(u8, value, 10) catch return error.InvalidConfig;
            if (config.battery_critical_percent < 6 or config.battery_critical_percent > 100) return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "battery_color_steps")) {
            config.battery_color_steps = try parseColorSteps(value);
        } else if (std.mem.eql(u8, key, "battery_bar_gradient")) {
            config.battery_bar_gradient = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "gpu_panel")) {
            config.gpu_panel = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "memory_panel") or std.mem.eql(u8, key, "ram_panel")) {
            config.memory_panel = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "memory_graph") or std.mem.eql(u8, key, "ram_graph")) {
            config.memory_graph = std.meta.stringToEnum(MemoryGraph, value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "memory_show_swap")) {
            config.memory_show_swap = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "memory_show_compressed")) {
            config.memory_show_compressed = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "memory_page_activity") or std.mem.eql(u8, key, "ram_page_activity")) {
            config.memory_page_activity = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "disk_panel")) {
            config.disk_panel = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "disk_show_free")) {
            config.disk_show_free = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "disk_io_direction")) {
            config.disk_io_direction = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "disk_pressure_cards")) {
            config.disk_pressure_cards = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "disk_mounts") or std.mem.eql(u8, key, "disk_mountpoints")) {
            try parseDiskMounts(value, config);
        } else if (std.mem.eql(u8, key, "pressure_panel") or std.mem.eql(u8, key, "psi_panel")) {
            config.pressure_panel = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "network_panel") or std.mem.eql(u8, key, "net_panel")) {
            config.network_panel = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "network_interface") or std.mem.eql(u8, key, "net_iface") or std.mem.eql(u8, key, "net_device")) {
            try parseNetworkInterface(value, config);
        } else if (std.mem.eql(u8, key, "process_panel") or std.mem.eql(u8, key, "proc_panel")) {
            config.process_panel = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "process_sort") or std.mem.eql(u8, key, "proc_sort") or std.mem.eql(u8, key, "proc_sorting")) {
            config.process_sort = if (std.mem.eql(u8, value, "mem"))
                .memory
            else
                std.meta.stringToEnum(ProcessSort, value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "process_per_core") or std.mem.eql(u8, key, "proc_per_core")) {
            config.process_per_core = parseBool(value) orelse return error.InvalidConfig;
        } else if (std.mem.eql(u8, key, "process_cpu_graphs") or std.mem.eql(u8, key, "proc_cpu_graphs")) {
            config.process_cpu_graphs = parseBool(value) orelse return error.InvalidConfig;
        } else if (try applyColor(key, value, &config.colors)) {} else if (isDeferredKey(key)) {
            // Kept compatible with the established tiz configuration as
            // collectors and views are added incrementally.
        } else {
            return error.UnknownConfigKey;
        }
    }
    if (config.inlay_temp_hot <= config.inlay_temp_cool) {
        setDiagnosticGlobalDetail(diagnostic, "inlay_temp_hot must be greater than inlay_temp_cool");
        return error.InvalidConfig;
    }
    if (config.cpu_temp_critical <= config.cpu_temp_cold) {
        setDiagnosticGlobalDetail(diagnostic, "cpu_temp_critical must be greater than cpu_temp_cold");
        return error.InvalidConfig;
    }
}

fn setDiagnosticLine(diagnostic: ?*ParseDiagnostic, line_number: usize, line: []const u8) void {
    const target = diagnostic orelse return;
    target.* = .{ .line_number = line_number, .line = line };
}

fn setDiagnosticEntry(diagnostic: ?*ParseDiagnostic, key: []const u8, value: []const u8) void {
    const target = diagnostic orelse return;
    target.key = key;
    target.value = value;
}

fn setDiagnosticDetail(diagnostic: ?*ParseDiagnostic, detail: []const u8) void {
    const target = diagnostic orelse return;
    target.detail = detail;
}

fn setDiagnosticGlobalDetail(diagnostic: ?*ParseDiagnostic, detail: []const u8) void {
    const target = diagnostic orelse return;
    target.* = .{ .detail = detail };
}

fn reportParseError(path: []const u8, err: anyerror, diagnostic: ParseDiagnostic) void {
    var buffer: [std.fs.max_path_bytes + 512]u8 = undefined;
    std.debug.print("{s}", .{formatParseError(&buffer, path, err, diagnostic)});
}

fn formatParseError(buffer: []u8, path: []const u8, err: anyerror, diagnostic: ParseDiagnostic) []const u8 {
    const key = diagnostic.key[0..@min(diagnostic.key.len, 96)];
    const value = diagnostic.value[0..@min(diagnostic.value.len, 160)];
    const line = diagnostic.line[0..@min(diagnostic.line.len, 200)];

    if (diagnostic.detail) |detail| {
        return if (diagnostic.line_number > 0)
            std.fmt.bufPrint(buffer, "tiz: {s}:{d}: {s}\n", .{ path, diagnostic.line_number, detail }) catch "tiz: configuration error\n"
        else
            std.fmt.bufPrint(buffer, "tiz: {s}: {s}\n", .{ path, detail }) catch "tiz: configuration error\n";
    }

    return switch (err) {
        error.UnknownConfigKey => std.fmt.bufPrint(
            buffer,
            "tiz: {s}:{d}: unknown configuration key '{s}'\n",
            .{ path, diagnostic.line_number, key },
        ) catch "tiz: configuration error\n",
        error.UnknownThemeKey => std.fmt.bufPrint(
            buffer,
            "tiz: {s}:{d}: unknown theme color key '{s}'\n",
            .{ path, diagnostic.line_number, key },
        ) catch "tiz: theme error\n",
        error.InvalidConfig => if (key.len > 0)
            std.fmt.bufPrint(
                buffer,
                "tiz: {s}:{d}: invalid value '{s}' for key '{s}'\n",
                .{ path, diagnostic.line_number, value, key },
            ) catch "tiz: configuration error\n"
        else
            std.fmt.bufPrint(
                buffer,
                "tiz: {s}:{d}: invalid configuration syntax near '{s}'\n",
                .{ path, diagnostic.line_number, line },
            ) catch "tiz: configuration error\n",
        else => std.fmt.bufPrint(buffer, "tiz: {s}: {s}\n", .{ path, @errorName(err) }) catch "tiz: configuration error\n",
    };
}

fn applyColor(key: []const u8, value: []const u8, colors: *Colors) !bool {
    const destination: *Color = if (std.mem.eql(u8, key, "color_border"))
        &colors.border
    else if (std.mem.eql(u8, key, "color_title"))
        &colors.title
    else if (std.mem.eql(u8, key, "color_graph"))
        &colors.graph
    else if (std.mem.eql(u8, key, "color_graph_mid"))
        &colors.graph_mid
    else if (std.mem.eql(u8, key, "color_graph_high"))
        &colors.graph_high
    else if (std.mem.eql(u8, key, "color_process") or std.mem.eql(u8, key, "color_proc") or std.mem.eql(u8, key, "color_process_label"))
        &colors.process
    else if (std.mem.eql(u8, key, "color_process_control"))
        &colors.process_control
    else if (std.mem.eql(u8, key, "color_process_cursor_bg") or std.mem.eql(u8, key, "color_selected_bg"))
        &colors.process_cursor_bg
    else if (std.mem.eql(u8, key, "color_process_cursor_fg") or std.mem.eql(u8, key, "color_selected_fg"))
        &colors.process_cursor_fg
    else if (std.mem.eql(u8, key, "color_temperature"))
        &colors.temperature
    else if (std.mem.eql(u8, key, "color_temperature_warm"))
        &colors.temperature_warm
    else if (std.mem.eql(u8, key, "color_temperature_mid"))
        &colors.temperature_mid
    else if (std.mem.eql(u8, key, "color_temperature_hot"))
        &colors.temperature_hot
    else if (std.mem.eql(u8, key, "color_temperature_high"))
        &colors.temperature_high
    else if (std.mem.eql(u8, key, "color_battery_full"))
        &colors.battery_full
    else if (std.mem.eql(u8, key, "color_battery_high"))
        &colors.battery_high
    else if (std.mem.eql(u8, key, "color_battery_mid"))
        &colors.battery_mid
    else if (std.mem.eql(u8, key, "color_battery_low"))
        &colors.battery_low
    else if (std.mem.eql(u8, key, "color_battery_empty"))
        &colors.battery_empty
    else if (std.mem.eql(u8, key, "color_battery_charging"))
        &colors.battery_charging
    else if (std.mem.eql(u8, key, "color_battery_critical"))
        &colors.battery_critical
    else if (std.mem.eql(u8, key, "color_battery_danger"))
        &colors.battery_danger
    else if (std.mem.eql(u8, key, "color_text"))
        &colors.text
    else if (std.mem.eql(u8, key, "color_inlay_border"))
        &colors.inlay_border
    else if (std.mem.eql(u8, key, "color_inlay_label"))
        &colors.inlay_label
    else if (std.mem.eql(u8, key, "color_inlay_graph"))
        &colors.inlay_graph
    else if (std.mem.eql(u8, key, "color_inlay_percent"))
        &colors.inlay_percent
    else if (std.mem.eql(u8, key, "color_inlay_idle"))
        &colors.inlay_idle
    else if (std.mem.eql(u8, key, "color_mem_used"))
        &colors.mem_used
    else if (std.mem.eql(u8, key, "color_mem_avail") or std.mem.eql(u8, key, "color_mem_available"))
        &colors.mem_available
    else if (std.mem.eql(u8, key, "color_mem_cached"))
        &colors.mem_cached
    else if (std.mem.eql(u8, key, "color_mem_free"))
        &colors.mem_free
    else if (std.mem.eql(u8, key, "color_mem_swap_used"))
        &colors.mem_swap_used
    else if (std.mem.eql(u8, key, "color_mem_swap_free"))
        &colors.mem_swap_free
    else if (std.mem.eql(u8, key, "color_mem_bar_bg"))
        &colors.mem_bar_background
    else if (std.mem.eql(u8, key, "color_mem_used_compressed"))
        &colors.mem_compressed
    else if (std.mem.eql(u8, key, "color_disk_used"))
        &colors.disk_used
    else if (std.mem.eql(u8, key, "color_disk_used_high"))
        &colors.disk_used_high
    else if (std.mem.eql(u8, key, "color_disk_free"))
        &colors.disk_free
    else if (std.mem.eql(u8, key, "color_disk_free_high"))
        &colors.disk_free_high
    else if (std.mem.eql(u8, key, "color_disk_io"))
        &colors.disk_io
    else if (std.mem.eql(u8, key, "color_disk_read"))
        &colors.disk_read
    else if (std.mem.eql(u8, key, "color_disk_write"))
        &colors.disk_write
    else if (std.mem.eql(u8, key, "color_pressure") or std.mem.eql(u8, key, "color_psi"))
        &colors.pressure
    else if (std.mem.eql(u8, key, "color_pressure_mid") or std.mem.eql(u8, key, "color_psi_mid"))
        &colors.pressure_mid
    else if (std.mem.eql(u8, key, "color_pressure_high") or std.mem.eql(u8, key, "color_psi_high"))
        &colors.pressure_high
    else if (std.mem.eql(u8, key, "color_network_download") or std.mem.eql(u8, key, "color_net_download"))
        &colors.network_download
    else if (std.mem.eql(u8, key, "color_network_download_mid") or std.mem.eql(u8, key, "color_net_download_mid"))
        &colors.network_download_mid
    else if (std.mem.eql(u8, key, "color_network_download_high") or std.mem.eql(u8, key, "color_net_download_high"))
        &colors.network_download_high
    else if (std.mem.eql(u8, key, "color_network_upload") or std.mem.eql(u8, key, "color_net_upload"))
        &colors.network_upload
    else if (std.mem.eql(u8, key, "color_network_upload_mid") or std.mem.eql(u8, key, "color_net_upload_mid"))
        &colors.network_upload_mid
    else if (std.mem.eql(u8, key, "color_network_upload_high") or std.mem.eql(u8, key, "color_net_upload_high"))
        &colors.network_upload_high
    else if (std.mem.eql(u8, key, "color_gpu"))
        &colors.gpu
    else if (std.mem.eql(u8, key, "color_gpu_mid"))
        &colors.gpu_mid
    else if (std.mem.eql(u8, key, "color_gpu_high"))
        &colors.gpu_high
    else if (std.mem.eql(u8, key, "color_gpu_memory"))
        &colors.gpu_memory
    else if (std.mem.eql(u8, key, "color_gpu_power"))
        &colors.gpu_power
    else
        return false;

    destination.* = try parseColor(value);
    return true;
}

fn parseColor(value: []const u8) !Color {
    if (value.len != 7 or value[0] != '#') return error.InvalidConfig;
    return .{
        .r = std.fmt.parseInt(u8, value[1..3], 16) catch return error.InvalidConfig,
        .g = std.fmt.parseInt(u8, value[3..5], 16) catch return error.InvalidConfig,
        .b = std.fmt.parseInt(u8, value[5..7], 16) catch return error.InvalidConfig,
    };
}

fn parseBool(value: []const u8) ?bool {
    if (std.mem.eql(u8, value, "true") or std.mem.eql(u8, value, "yes") or std.mem.eql(u8, value, "1")) return true;
    if (std.mem.eql(u8, value, "false") or std.mem.eql(u8, value, "no") or std.mem.eql(u8, value, "0")) return false;
    return null;
}

fn parseColorSteps(value: []const u8) !u8 {
    const steps = std.fmt.parseInt(u8, value, 10) catch return error.InvalidConfig;
    if (steps < 2 or steps > 5) return error.InvalidConfig;
    return steps;
}

fn parseTemperatureUnit(value: []const u8) ?TemperatureUnit {
    if (std.mem.eql(u8, value, "fahrenheit") or std.mem.eql(u8, value, "f")) return .fahrenheit;
    if (std.mem.eql(u8, value, "celsius") or std.mem.eql(u8, value, "c")) return .celsius;
    if (std.mem.eql(u8, value, "kelvin") or std.mem.eql(u8, value, "k")) return .kelvin;
    return null;
}

fn parseLayoutPrimary(value: []const u8) ?LayoutPrimary {
    if (std.mem.eql(u8, value, "proc")) return .process;
    if (std.mem.eql(u8, value, "ram")) return .memory;
    if (std.mem.eql(u8, value, "psi")) return .pressure;
    if (std.mem.eql(u8, value, "net")) return .network;
    return std.meta.stringToEnum(LayoutPrimary, value);
}

fn parseDiskMounts(value: []const u8, config: *Config) !void {
    config.disk_mount_count = 0;
    var paths = std.mem.splitScalar(u8, value, ',');
    while (paths.next()) |raw_path| {
        var path = std.mem.trim(u8, raw_path, " \t");
        while (path.len > 1 and path[path.len - 1] == '/') path = path[0 .. path.len - 1];
        if (path.len == 0 or path[0] != '/' or path.len >= max_disk_path) return error.InvalidConfig;
        if (config.disk_mount_count == max_disk_mounts) return error.InvalidConfig;
        setDiskMount(&config.disk_mounts[config.disk_mount_count], path);
        config.disk_mount_count += 1;
    }
    if (config.disk_mount_count == 0) return error.InvalidConfig;
}

fn parseNetworkInterface(value: []const u8, config: *Config) !void {
    if (value.len == 0 or value.len > max_network_interface) return error.InvalidConfig;
    for (value) |byte| {
        if (byte == '/' or std.ascii.isWhitespace(byte)) return error.InvalidConfig;
    }
    setNetworkInterface(&config.network_interface, value);
}

fn isDeferredKey(key: []const u8) bool {
    const prefixes = [_][]const u8{ "inlay_", "proc_", "color_", "battery_" };
    for (prefixes) |prefix| {
        if (std.mem.startsWith(u8, key, prefix)) return true;
    }

    const keys = [_][]const u8{
        "core_inlay",
        "cpu_compact",
        "cpu_aggregate_rows",
        "info_box",
        "show_info_box",
        "info_cpu_model",
        "info_cpu_name",
        "process_mem_use_cpu_color",
    };
    for (keys) |known| {
        if (std.mem.eql(u8, key, known)) return true;
    }
    return false;
}

test "parse refresh interval" {
    var config = Config{};
    try parse("# tiz\nrefresh_ms = 1500\n", &config);
    try std.testing.expectEqual(@as(u64, 1500), config.refresh_ms);
}

test "parse primary layout" {
    var config = Config{};
    try std.testing.expectEqual(LayoutPrimary.process, config.layout_primary);
    try parse("layout_primary = cpu", &config);
    try std.testing.expectEqual(LayoutPrimary.cpu, config.layout_primary);
    try parse("layout_primary = ram", &config);
    try std.testing.expectEqual(LayoutPrimary.memory, config.layout_primary);
    try parse("layout_primary = balanced", &config);
    try std.testing.expectEqual(LayoutPrimary.balanced, config.layout_primary);
    try parse("layout_primary = disk", &config);
    try std.testing.expectEqual(LayoutPrimary.disk, config.layout_primary);
    try parse("layout_primary = net", &config);
    try std.testing.expectEqual(LayoutPrimary.network, config.layout_primary);
    try parse("layout_primary = psi", &config);
    try std.testing.expectEqual(LayoutPrimary.pressure, config.layout_primary);
}

test "parse CPU graph mode" {
    var config = Config{};
    try parse("cpu_graph = block", &config);
    try std.testing.expectEqual(CpuGraph.block, config.cpu_graph);
}

test "parse graph renderer and legacy mini alias" {
    var config = Config{};
    try std.testing.expectEqual(GraphRenderer.auto, config.graph_renderer);
    try std.testing.expectEqual(MiniGraphCap.rounded, config.mini_graph_cap);
    try parse("graph_renderer = kitty", &config);
    try std.testing.expectEqual(GraphRenderer.kitty, config.graph_renderer);
    try parse("mini_graph_renderer = braille", &config);
    try std.testing.expectEqual(GraphRenderer.braille, config.graph_renderer);
    try parse("mini_graph_cap = block", &config);
    try std.testing.expectEqual(MiniGraphCap.block, config.mini_graph_cap);
}

test "parse per-core inlay settings" {
    var config = Config{};
    try std.testing.expectEqual(@as(u8, 5), config.inlay_graph_min_percent);
    try parse(
        \\core_inlay = false
        \\cpu_compact = false
        \\inlay_line_w = 18
        \\inlay_graph_min_percent = 0
        \\inlay_width_percent = 45
        \\inlay_vpos = bottom
        \\inlay_percent = off
        \\inlay_percent_heat = false
        \\inlay_heat_source = temperature
        \\inlay_temp_cool = 45
        \\inlay_temp_hot = 95
        \\inlay_cpu_bar = blocks
        \\temperature_unit = celsius
        \\cpu_temp_cold = 32
        \\cpu_temp_critical = 66
        \\temperature_color_steps = 4
        \\temperature_bar_gradient = false
        \\frequency_unit = mhz
    , &config);
    try std.testing.expect(!config.core_inlay);
    try std.testing.expect(!config.cpu_compact);
    try std.testing.expectEqual(@as(usize, 18), config.inlay_line_w);
    try std.testing.expectEqual(@as(u8, 0), config.inlay_graph_min_percent);
    try std.testing.expectEqual(@as(u8, 45), config.inlay_width_percent);
    try std.testing.expectEqual(InlayVPos.bottom, config.inlay_vpos);
    try std.testing.expectEqual(InlayPercent.off, config.inlay_percent);
    try std.testing.expect(!config.inlay_percent_heat);
    try std.testing.expectEqual(InlayHeatSource.temperature, config.inlay_heat_source);
    try std.testing.expectEqual(@as(f32, 45), config.inlay_temp_cool);
    try std.testing.expectEqual(@as(f32, 95), config.inlay_temp_hot);
    try std.testing.expectEqual(InlayCpuBar.blocks, config.inlay_cpu_bar);
    try std.testing.expectEqual(TemperatureUnit.celsius, config.temperature_unit);
    try std.testing.expectEqual(@as(f32, 32), config.cpu_temp_cold);
    try std.testing.expectEqual(@as(f32, 66), config.cpu_temp_critical);
    try std.testing.expectEqual(@as(u8, 4), config.temperature_color_steps);
    try std.testing.expect(!config.temperature_bar_gradient);
    try std.testing.expectEqual(FrequencyUnit.mhz, config.frequency_unit);

    var invalid = Config{};
    try parse("inlay_graph_min_percent = 100", &config);
    try std.testing.expectEqual(@as(u8, 100), config.inlay_graph_min_percent);
    try std.testing.expectError(error.InvalidConfig, parse("inlay_graph_min_percent = 101", &invalid));
    try std.testing.expectError(error.InvalidConfig, parse("inlay_graph_min_percent = -1", &invalid));
    try std.testing.expectError(error.InvalidConfig, parse("inlay_graph_min_percent = 4.5", &invalid));
    try std.testing.expectError(error.InvalidConfig, parse("inlay_width_percent = 32", &invalid));
    try std.testing.expectError(error.InvalidConfig, parse("inlay_width_percent = 51", &invalid));
}

test "parse battery bar visibility and gradient colors" {
    var config = Config{};
    try std.testing.expect(config.battery_bar);
    try std.testing.expectEqual(@as(u8, 15), config.battery_critical_percent);
    try std.testing.expectEqual(@as(u8, 5), config.battery_color_steps);
    try std.testing.expect(config.battery_bar_gradient);
    try parse(
        \\battery_bar = false
        \\battery_critical_percent = 18
        \\battery_color_steps = 3
        \\battery_bar_gradient = false
        \\color_battery_full = #010203
        \\color_battery_high = #040506
        \\color_battery_mid = #070809
        \\color_battery_low = #0A0B0C
        \\color_battery_empty = #0D0E0F
        \\color_battery_charging = #101112
        \\color_battery_critical = #131415
        \\color_battery_danger = #161718
    , &config);
    try std.testing.expect(!config.battery_bar);
    try std.testing.expectEqual(@as(u8, 18), config.battery_critical_percent);
    try std.testing.expectEqual(@as(u8, 3), config.battery_color_steps);
    try std.testing.expect(!config.battery_bar_gradient);
    try std.testing.expectEqual(Color{ .r = 1, .g = 2, .b = 3 }, config.colors.battery_full);
    try std.testing.expectEqual(Color{ .r = 4, .g = 5, .b = 6 }, config.colors.battery_high);
    try std.testing.expectEqual(Color{ .r = 7, .g = 8, .b = 9 }, config.colors.battery_mid);
    try std.testing.expectEqual(Color{ .r = 10, .g = 11, .b = 12 }, config.colors.battery_low);
    try std.testing.expectEqual(Color{ .r = 13, .g = 14, .b = 15 }, config.colors.battery_empty);
    try std.testing.expectEqual(Color{ .r = 16, .g = 17, .b = 18 }, config.colors.battery_charging);
    try std.testing.expectEqual(Color{ .r = 19, .g = 20, .b = 21 }, config.colors.battery_critical);
    try std.testing.expectEqual(Color{ .r = 22, .g = 23, .b = 24 }, config.colors.battery_danger);

    var invalid = Config{};
    try std.testing.expectError(error.InvalidConfig, parse("battery_critical_percent = 5", &invalid));
    try std.testing.expectError(error.InvalidConfig, parse("battery_color_steps = 1", &invalid));
    try std.testing.expectError(error.InvalidConfig, parse("temperature_color_steps = 6", &invalid));
}

test "reject inverted temperature range" {
    var config = Config{};
    try std.testing.expectError(error.InvalidConfig, parse("inlay_temp_cool = 95", &config));
}

test "temperature unit aliases" {
    var config = Config{};
    try parse("temperature_unit = k", &config);
    try std.testing.expectEqual(TemperatureUnit.kelvin, config.temperature_unit);
}

test "reject unknown keys" {
    var config = Config{};
    try std.testing.expectError(error.UnknownConfigKey, parse("refesh_ms = 1000", &config));
}

test "configuration diagnostics identify the file line key and value" {
    var config = Config{};
    var diagnostic: ParseDiagnostic = .{};
    try std.testing.expectError(
        error.UnknownConfigKey,
        parseDetailed("# test\nrefesh_ms = 1000", &config, &diagnostic),
    );
    var message_buffer: [512]u8 = undefined;
    try std.testing.expectEqualStrings(
        "tiz: /tmp/tiz.conf:2: unknown configuration key 'refesh_ms'\n",
        formatParseError(&message_buffer, "/tmp/tiz.conf", error.UnknownConfigKey, diagnostic),
    );

    config = .{};
    diagnostic = .{};
    try std.testing.expectError(
        error.InvalidConfig,
        parseDetailed("refresh_ms = quickly", &config, &diagnostic),
    );
    try std.testing.expectEqualStrings(
        "tiz: /tmp/tiz.conf:1: invalid value 'quickly' for key 'refresh_ms'\n",
        formatParseError(&message_buffer, "/tmp/tiz.conf", error.InvalidConfig, diagnostic),
    );

    var colors: Colors = .{};
    diagnostic = .{};
    try std.testing.expectError(
        error.UnknownThemeKey,
        parseThemeDetailed("graph = #238fff", &colors, &diagnostic),
    );
    try std.testing.expectEqualStrings(
        "tiz: /tmp/default.theme:1: unknown theme color key 'graph'\n",
        formatParseError(&message_buffer, "/tmp/default.theme", error.UnknownThemeKey, diagnostic),
    );
}

test "accept deferred established keys" {
    var config = Config{};
    try parse("core_inlay = true\ncolor_mem_used = #ff0080", &config);
}

test "parse theme colors and local overrides" {
    var config = Config{};
    try parseTheme(
        "color_graph = #238FFF\ncolor_temperature_warm = #FFD700\ncolor_temperature_mid = #FF9215\ncolor_temperature_hot = #FF0000",
        &config.colors,
    );
    try parse("color_graph = #010203", &config);
    try std.testing.expectEqual(Color{ .r = 1, .g = 2, .b = 3 }, config.colors.graph);
    try std.testing.expectEqual(Color{ .r = 0xff, .g = 0xd7, .b = 0x00 }, config.colors.temperature_warm);
    try std.testing.expectEqual(Color{ .r = 0xff, .g = 0x92, .b = 0x15 }, config.colors.temperature_mid);
    try std.testing.expectEqual(Color{ .r = 0xff, .g = 0x00, .b = 0x00 }, config.colors.temperature_hot);
}

test "reject malformed theme color" {
    var colors = Colors{};
    try std.testing.expectError(error.InvalidConfig, parseTheme("color_graph = blue", &colors));
    try std.testing.expectError(error.UnknownThemeKey, parseTheme("graph = #238fff", &colors));
}

test "parse memory pane settings" {
    var config = Config{};
    try std.testing.expectEqual(MemoryGraph.horizontal, config.memory_graph);
    try std.testing.expect(config.memory_show_compressed);
    try parse(
        \\memory_panel = false
        \\memory_graph = vertical
        \\memory_show_swap = false
        \\memory_show_compressed = false
        \\memory_page_activity = false
        \\color_mem_used_compressed = #B06FFF
    , &config);
    try std.testing.expect(!config.memory_panel);
    try std.testing.expectEqual(MemoryGraph.vertical, config.memory_graph);
    try std.testing.expect(!config.memory_show_swap);
    try std.testing.expect(!config.memory_show_compressed);
    try std.testing.expect(!config.memory_page_activity);
    try std.testing.expectEqual(Color{ .r = 0xb0, .g = 0x6f, .b = 0xff }, config.colors.mem_compressed);
}

test "parse configured disk mount points" {
    var config = Config{};
    try std.testing.expect(!config.disk_show_free);
    try std.testing.expect(config.disk_io_direction);
    try std.testing.expect(config.disk_pressure_cards);
    try parse(
        \\disk_panel = false
        \\disk_show_free = true
        \\disk_io_direction = false
        \\disk_pressure_cards = false
        \\disk_mounts = /boot, /, /mnt/vm/, /mnt/backup, /mnt/clone
        \\color_disk_read = #010203
        \\color_disk_write = #040506
    , &config);
    try std.testing.expect(!config.disk_panel);
    try std.testing.expect(config.disk_show_free);
    try std.testing.expect(!config.disk_io_direction);
    try std.testing.expect(!config.disk_pressure_cards);
    try std.testing.expectEqual(Color{ .r = 1, .g = 2, .b = 3 }, config.colors.disk_read);
    try std.testing.expectEqual(Color{ .r = 4, .g = 5, .b = 6 }, config.colors.disk_write);
    const mounts = config.configuredDiskMounts();
    try std.testing.expectEqual(@as(usize, 5), mounts.len);
    try std.testing.expectEqualStrings("/boot", mounts[0].path());
    try std.testing.expectEqualStrings("/", mounts[1].path());
    try std.testing.expectEqualStrings("/mnt/vm", mounts[2].path());
    try std.testing.expectEqualStrings("/mnt/backup", mounts[3].path());
    try std.testing.expectEqualStrings("/mnt/clone", mounts[4].path());
}

test "parse configured network interface" {
    var config = Config{};
    try std.testing.expectEqualStrings(if (@import("darwin.zig").enabled) "en0" else "enp6s0", config.configuredNetworkInterface());
    try parse(
        \\network_panel = false
        \\network_interface = wlp5s0
    , &config);
    try std.testing.expect(!config.network_panel);
    try std.testing.expectEqualStrings("wlp5s0", config.configuredNetworkInterface());
    try std.testing.expectError(error.InvalidConfig, parse("network_interface = bad/name", &config));
}

test "platform disk defaults contain only nonempty mount paths" {
    var config: Config = .{};
    const mounts = config.configuredDiskMounts();
    try std.testing.expectEqual(@as(usize, if (@import("darwin.zig").enabled) 1 else 4), mounts.len);
    for (mounts) |mount| try std.testing.expect(std.fs.path.isAbsolute(mount.path()));
    if (@import("darwin.zig").enabled) try std.testing.expectEqualStrings("/", mounts[0].path());
}

test "parse pressure pane and colors" {
    var config = Config{};
    try std.testing.expect(config.pressure_panel);
    try parse(
        \\pressure_panel = false
        \\color_pressure = #010203
        \\color_pressure_mid = #040506
        \\color_pressure_high = #070809
    , &config);
    try std.testing.expect(!config.pressure_panel);
    try std.testing.expectEqual(Color{ .r = 1, .g = 2, .b = 3 }, config.colors.pressure);
    try std.testing.expectEqual(Color{ .r = 4, .g = 5, .b = 6 }, config.colors.pressure_mid);
    try std.testing.expectEqual(Color{ .r = 7, .g = 8, .b = 9 }, config.colors.pressure_high);
}

test "parse GPU pane and theme settings" {
    var config = Config{};
    try parse(
        \\gpu_panel = false
        \\color_gpu = #010203
        \\color_gpu_memory = #B06FFF
    , &config);
    try std.testing.expect(!config.gpu_panel);
    try std.testing.expectEqual(Color{ .r = 1, .g = 2, .b = 3 }, config.colors.gpu);
    try std.testing.expectEqual(Color{ .r = 0xb0, .g = 0x6f, .b = 0xff }, config.colors.gpu_memory);
}

test "parse process pane settings" {
    var config = Config{};
    try std.testing.expectEqual(ProcessSort.cpu_lazy, config.process_sort);
    try parse(
        \\process_panel = false
        \\process_sort = cpu_direct
        \\process_per_core = false
        \\process_cpu_graphs = false
    , &config);
    try std.testing.expect(!config.process_panel);
    try std.testing.expectEqual(ProcessSort.cpu_direct, config.process_sort);
    try std.testing.expect(!config.process_per_core);
    try std.testing.expect(!config.process_cpu_graphs);
}
