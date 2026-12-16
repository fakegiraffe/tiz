const std = @import("std");

const Path = struct {
    bytes: [192]u8 = undefined,
    len: usize = 0,

    fn init(value: []const u8) ?Path {
        if (value.len > 192) return null;
        var result: Path = .{};
        result.len = value.len;
        @memcpy(result.bytes[0..value.len], value);
        return result;
    }

    fn slice(self: *const Path) []const u8 {
        return self.bytes[0..self.len];
    }
};

const Energy = struct {
    path: Path,
    max_uj: ?u64,
    previous_uj: ?u64 = null,
    previous_ns: ?i96 = null,
};

const VoltageCurrent = struct {
    voltage: Path,
    current: Path,
};

const Source = union(enum) {
    energy: Energy,
    direct: Path,
    voltage_current: VoltageCurrent,
    macos,
};

pub const Discovery = struct {
    sensor: ?Sensor = null,
    permission_denied: bool = false,
};

pub const Sensor = struct {
    source: Source,
    macos_sampler: if (@import("darwin.zig").enabled) ?@import("macos_power.zig").Sampler else void = if (@import("darwin.zig").enabled) null else {},

    pub fn discover(io: std.Io) ?Sensor {
        return discoverWithStatus(io).sensor;
    }

    pub fn discoverWithStatus(io: std.Io) Discovery {
        if (@import("darwin.zig").enabled) return .{ .sensor = .{
            .source = .macos,
            .macos_sampler = @import("macos_power.zig").Sampler.init(io) catch return .{},
        } };
        return discoverAt(io, "/sys/class/powercap", "/sys/class/hwmon");
    }

    pub fn read(self: *Sensor, io: std.Io) ?f32 {
        const watts = switch (self.source) {
            .macos => if (@import("darwin.zig").enabled) self.macos_sampler.?.read(io) else null,
            .energy => |*source| readEnergy(source, io),
            .direct => |*path| directWatts(readNumber(io, path.slice()) orelse return null),
            .voltage_current => |*source| voltageCurrentWatts(
                readNumber(io, source.voltage.slice()) orelse return null,
                readNumber(io, source.current.slice()) orelse return null,
            ),
        } orelse return null;
        return if (watts >= 0 and watts < 5000) watts else null;
    }

    pub fn deinit(self: *Sensor) void {
        if (@import("darwin.zig").enabled) {
            if (self.macos_sampler) |*sampler| sampler.deinit();
        }
    }
};

fn discoverAt(io: std.Io, powercap_root: []const u8, hwmon_root: []const u8) Discovery {
    var result: Discovery = .{};
    result.sensor = discoverEnergy(io, powercap_root, 0, &result.permission_denied) orelse discoverHwmon(io, hwmon_root);
    if (result.sensor != null) result.permission_denied = false;
    return result;
}

// Class entries may be package symlinks or control directories containing the
// packages. Enumerate the actual names to include intel-rapl-mmio and other
// RAPL transports, without mistaking core/uncore/psys for package power.
fn discoverEnergy(io: std.Io, root: []const u8, depth: u8, permission_denied: *bool) ?Sensor {
    var directory = std.Io.Dir.openDirAbsolute(io, root, .{ .iterate = true }) catch return null;
    defer directory.close(io);
    var iterator = directory.iterateAssumeFirstIteration();
    while (iterator.next(io) catch return null) |entry| {
        if (!std.mem.startsWith(u8, entry.name, "intel-rapl") and
            !std.mem.startsWith(u8, entry.name, "amd-rapl")) continue;
        var root_buffer: [192]u8 = undefined;
        const zone = std.fmt.bufPrint(&root_buffer, "{s}/{s}", .{ root, entry.name }) catch continue;
        var path_buffer: [224]u8 = undefined;
        const name_path = std.fmt.bufPrint(&path_buffer, "{s}/name", .{zone}) catch continue;
        var text_buffer: [64]u8 = undefined;
        const name = readText(io, name_path, &text_buffer) orelse "";
        if (std.mem.startsWith(u8, name, "package")) {
            const energy_path = std.fmt.bufPrint(&path_buffer, "{s}/energy_uj", .{zone}) catch continue;
            if (readEnergyCounter(io, energy_path, permission_denied) != null) {
                const path = Path.init(energy_path) orelse continue;
                const max_path = std.fmt.bufPrint(&path_buffer, "{s}/max_energy_range_uj", .{zone}) catch continue;
                const max_uj = readInteger(io, max_path);
                return .{ .source = .{ .energy = .{ .path = path, .max_uj = max_uj } } };
            }
        }
        if (depth < 2) {
            if (discoverEnergy(io, zone, depth + 1, permission_denied)) |sensor| return sensor;
        }
    }
    return null;
}

fn discoverHwmon(io: std.Io, hwmon_root: []const u8) ?Sensor {
    var hwmon: usize = 0;
    while (hwmon < 256) : (hwmon += 1) {
        var root_buffer: [160]u8 = undefined;
        const root = std.fmt.bufPrint(&root_buffer, "{s}/hwmon{d}", .{ hwmon_root, hwmon }) catch continue;
        var path_buffer: [192]u8 = undefined;
        const name_path = std.fmt.bufPrint(&path_buffer, "{s}/name", .{root}) catch continue;
        var text_buffer: [80]u8 = undefined;
        const device_name = readText(io, name_path, &text_buffer) orelse continue;
        const cpu_device = isCpuDevice(device_name);
        var voltage: ?Path = null;
        var current: ?Path = null;

        var input: usize = 1;
        while (input <= 32) : (input += 1) {
            const power_path = std.fmt.bufPrint(&path_buffer, "{s}/power{d}_average", .{ root, input }) catch continue;
            var label_buffer: [80]u8 = undefined;
            const power_label = readLabel(io, root, "power", input, &label_buffer);
            if ((cpu_device or isCpuLabel(power_label)) and readNumber(io, power_path) != null) {
                return .{ .source = .{ .direct = Path.init(power_path) orelse continue } };
            }
            const input_path = std.fmt.bufPrint(&path_buffer, "{s}/power{d}_input", .{ root, input }) catch continue;
            if ((cpu_device or isCpuLabel(power_label)) and readNumber(io, input_path) != null) {
                return .{ .source = .{ .direct = Path.init(input_path) orelse continue } };
            }

            var current_label_buffer: [80]u8 = undefined;
            const current_label = readLabel(io, root, "curr", input, &current_label_buffer);
            if (isCpuLabel(current_label)) {
                const current_path = std.fmt.bufPrint(&path_buffer, "{s}/curr{d}_input", .{ root, input }) catch continue;
                if (readNumber(io, current_path) != null) current = Path.init(current_path);
            }

            var voltage_label_buffer: [80]u8 = undefined;
            const voltage_label = readLabel(io, root, "in", input - 1, &voltage_label_buffer);
            if (isCpuLabel(voltage_label)) {
                const voltage_path = std.fmt.bufPrint(&path_buffer, "{s}/in{d}_input", .{ root, input - 1 }) catch continue;
                if (readNumber(io, voltage_path) != null) voltage = Path.init(voltage_path);
            }
        }

        if (voltage != null and current != null) {
            return .{ .source = .{ .voltage_current = .{
                .voltage = voltage.?,
                .current = current.?,
            } } };
        }
    }
    return null;
}

fn readEnergy(source: *Energy, io: std.Io) ?f32 {
    const current_uj = readInteger(io, source.path.slice()) orelse return null;
    return sampleEnergy(source, current_uj, std.Io.Clock.awake.now(io).nanoseconds);
}

fn sampleEnergy(source: *Energy, current_uj: u64, current_ns: i96) ?f32 {
    const previous_uj = source.previous_uj orelse {
        source.previous_uj = current_uj;
        source.previous_ns = current_ns;
        return null;
    };
    const previous_ns = source.previous_ns orelse return null;
    source.previous_uj = current_uj;
    source.previous_ns = current_ns;
    if (current_ns <= previous_ns) return null;

    const delta_uj = if (current_uj >= previous_uj)
        current_uj - previous_uj
    else if (source.max_uj != null and source.max_uj.? >= previous_uj and current_uj <= source.max_uj.?)
        source.max_uj.? - previous_uj + current_uj
    else
        return null;
    return energyWatts(delta_uj, current_ns - previous_ns);
}

fn energyWatts(delta_uj: u64, elapsed_ns: i96) ?f32 {
    if (elapsed_ns <= 0) return null;
    return @floatCast(@as(f64, @floatFromInt(delta_uj)) * 1000.0 /
        @as(f64, @floatFromInt(elapsed_ns)));
}

fn directWatts(microwatts: f32) ?f32 {
    if (microwatts < 0) return null;
    return microwatts / 1_000_000.0;
}

fn voltageCurrentWatts(millivolts: f32, milliamps: f32) ?f32 {
    if (millivolts < 0 or milliamps < 0) return null;
    return millivolts * milliamps / 1_000_000.0;
}

fn readLabel(io: std.Io, root: []const u8, prefix: []const u8, input: usize, buffer: []u8) []const u8 {
    var path_buffer: [192]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "{s}/{s}{d}_label", .{ root, prefix, input }) catch return "";
    return readText(io, path, buffer) orelse "";
}

fn isCpuDevice(name: []const u8) bool {
    const names = [_][]const u8{ "coretemp", "k10temp", "zenpower", "x86_pkg_temp" };
    for (names) |candidate| {
        if (std.ascii.eqlIgnoreCase(name, candidate)) return true;
    }
    return false;
}

fn isCpuLabel(label: []const u8) bool {
    return label.len >= 3 and std.ascii.eqlIgnoreCase(label[0..3], "cpu") or
        (label.len >= 7 and std.ascii.eqlIgnoreCase(label[0..7], "package"));
}

fn readInteger(io: std.Io, path: []const u8) ?u64 {
    var buffer: [48]u8 = undefined;
    const text = readText(io, path, &buffer) orelse return null;
    return std.fmt.parseInt(u64, text, 10) catch null;
}

fn readEnergyCounter(io: std.Io, path: []const u8, permission_denied: *bool) ?u64 {
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch |err| {
        if (err == error.AccessDenied) permission_denied.* = true;
        return null;
    };
    defer file.close(io);
    var buffer: [48]u8 = undefined;
    const length = file.readPositionalAll(io, &buffer, 0) catch return null;
    if (length == buffer.len) return null;
    return std.fmt.parseInt(u64, std.mem.trim(u8, buffer[0..length], " \t\r\n"), 10) catch null;
}

fn readNumber(io: std.Io, path: []const u8) ?f32 {
    var buffer: [48]u8 = undefined;
    const text = readText(io, path, &buffer) orelse return null;
    return std.fmt.parseFloat(f32, text) catch null;
}

fn readText(io: std.Io, path: []const u8, buffer: []u8) ?[]const u8 {
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
    defer file.close(io);
    const length = file.readPositionalAll(io, buffer, 0) catch return null;
    if (length == buffer.len) return null;
    return std.mem.trim(u8, buffer[0..length], " \t\r\n");
}

test "power conversions" {
    try std.testing.expectApproxEqAbs(@as(f32, 25), directWatts(25_000_000).?, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 23.814), voltageCurrentWatts(1134, 21_000).?, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 50), energyWatts(50_000_000, std.time.ns_per_s).?, 0.001);
}

test "power discovery includes flat MMIO and nested RAPL package zones" {
    const io = std.testing.io;
    for ([_][]const u8{ "intel-rapl-mmio:7", "intel-rapl/intel-rapl:0" }) |zone| {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.createDirPath(io, zone);
        var relative_buffer: [128]u8 = undefined;
        try tmp.dir.writeFile(io, .{
            .sub_path = try std.fmt.bufPrint(&relative_buffer, "{s}/name", .{zone}),
            .data = "package-0\n",
        });
        try tmp.dir.writeFile(io, .{
            .sub_path = try std.fmt.bufPrint(&relative_buffer, "{s}/energy_uj", .{zone}),
            .data = "1000000\n",
        });
        try tmp.dir.writeFile(io, .{
            .sub_path = try std.fmt.bufPrint(&relative_buffer, "{s}/max_energy_range_uj", .{zone}),
            .data = "1000000000\n",
        });
        var root_buffer: [160]u8 = undefined;
        const root = root_buffer[0..try tmp.dir.realPath(io, &root_buffer)];
        const discovery = discoverAt(io, root, root);
        var sensor = discovery.sensor orelse return error.PackageNotFound;
        try std.testing.expect(!discovery.permission_denied);
        try std.testing.expect(std.mem.endsWith(u8, sensor.source.energy.path.slice(), try std.fmt.bufPrint(&relative_buffer, "{s}/energy_uj", .{zone})));
        try std.testing.expectEqual(@as(?u64, 1000000000), sensor.source.energy.max_uj);
        // Discovery validates readability without consuming the first baseline.
        try std.testing.expect(sensor.read(io) == null);
        try std.testing.expectEqual(@as(?u64, 1000000), sensor.source.energy.previous_uj);
    }
}

test "RAPL discovery excludes core and system domains and keeps hwmon fallback" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "intel-rapl:0:0");
    try tmp.dir.writeFile(io, .{ .sub_path = "intel-rapl:0:0/name", .data = "core\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "intel-rapl:0:0/energy_uj", .data = "1000000\n" });
    try tmp.dir.createDirPath(io, "intel-rapl:1");
    try tmp.dir.writeFile(io, .{ .sub_path = "intel-rapl:1/name", .data = "psys\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "intel-rapl:1/energy_uj", .data = "1000000\n" });
    var root_buffer: [160]u8 = undefined;
    const root = root_buffer[0..try tmp.dir.realPath(io, &root_buffer)];
    try std.testing.expect(discoverAt(io, root, root).sensor == null);

    try tmp.dir.createDirPath(io, "hwmon0");
    try tmp.dir.writeFile(io, .{ .sub_path = "hwmon0/name", .data = "BAT0\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "hwmon0/power1_input", .data = "12000000\n" });
    try std.testing.expect(discoverAt(io, root, root).sensor == null);
    try tmp.dir.writeFile(io, .{ .sub_path = "hwmon0/name", .data = "zenpower\n" });
    var sensor = discoverAt(io, root, root).sensor.?;
    try std.testing.expectApproxEqAbs(@as(f32, 12), sensor.read(io).?, 0.001);
}

test "energy power handles baseline wrap and unknown-range reset" {
    var source: Energy = .{ .path = Path.init("unused").?, .max_uj = 100000000 };
    try std.testing.expect(sampleEnergy(&source, 90000000, 0) == null);
    try std.testing.expectApproxEqAbs(@as(f32, 25), sampleEnergy(&source, 15000000, std.time.ns_per_s).?, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 10), sampleEnergy(&source, 25000000, 2 * std.time.ns_per_s).?, 0.001);
    source.max_uj = null;
    try std.testing.expect(sampleEnergy(&source, 1000000, 3 * std.time.ns_per_s) == null);
    try std.testing.expectApproxEqAbs(@as(f32, 5), sampleEnergy(&source, 6000000, 4 * std.time.ns_per_s).?, 0.001);
    try std.testing.expect(sampleEnergy(&source, 6000000, 4 * std.time.ns_per_s) == null);
}

test "RAPL access denial is distinguished from missing counters and readable fallback" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    if (std.os.linux.geteuid() == 0) return error.SkipZigTest;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "intel-rapl:0");
    try tmp.dir.writeFile(io, .{ .sub_path = "intel-rapl:0/name", .data = "package-0\n" });
    var root_buffer: [160]u8 = undefined;
    const root = root_buffer[0..try tmp.dir.realPath(io, &root_buffer)];
    const missing = discoverAt(io, root, root);
    try std.testing.expect(missing.sensor == null and !missing.permission_denied);
    try tmp.dir.writeFile(io, .{ .sub_path = "intel-rapl:0/energy_uj", .data = "1000000\n" });
    try tmp.dir.setFilePermissions(io, "intel-rapl:0/energy_uj", .fromMode(0), .{});
    const denied = discoverAt(io, root, root);
    try std.testing.expect(denied.sensor == null and denied.permission_denied);

    try tmp.dir.createDirPath(io, "hwmon0");
    try tmp.dir.writeFile(io, .{ .sub_path = "hwmon0/name", .data = "zenpower\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "hwmon0/power1_average", .data = "25000000\n" });
    const fallback = discoverAt(io, root, root);
    var sensor = fallback.sensor.?;
    try std.testing.expect(!fallback.permission_denied);
    try std.testing.expectApproxEqAbs(@as(f32, 25), sensor.read(io).?, 0.001);
}
