const std = @import("std");

const power_supply_root = "/sys/class/power_supply";
const max_path_len = 384;
const max_name_len = 255;

const Path = struct {
    bytes: [max_path_len]u8 = undefined,
    len: usize = 0,

    fn init(value: []const u8) ?Path {
        if (value.len > max_path_len) return null;
        var result: Path = .{};
        result.len = value.len;
        @memcpy(result.bytes[0..value.len], value);
        return result;
    }

    fn slice(self: *const Path) []const u8 {
        return self.bytes[0..self.len];
    }
};

const Ratio = struct {
    current: Path,
    full: Path,
};

const Source = union(enum) {
    capacity: Path,
    ratio: Ratio,
};

const TimeRatio = struct {
    remaining: Path,
    rate: Path,
};

const TimeSources = struct {
    direct: ?Path = null,
    energy: ?TimeRatio = null,
    charge: ?TimeRatio = null,
};

pub const Status = enum {
    charging,
    discharging,
    full,
    not_charging,
    unknown,
};

pub const Reading = struct {
    percent: u8,
    status: Status,
    seconds_to_empty: ?u64 = null,
};

const Candidate = struct {
    sensor: LinuxSensor,
    rank: u8,
};

/// One system battery selected once at startup. Device-scoped batteries such
/// as controllers, mice, and headsets are intentionally excluded.
pub const Sensor = if (@import("darwin.zig").enabled) @import("macos_iokit.zig").Battery else LinuxSensor;

const LinuxSensor = struct {
    source: Source,
    status: Path,
    time_to_empty: TimeSources,

    pub fn discover(io: std.Io) ?LinuxSensor {
        var directory = std.Io.Dir.openDirAbsolute(io, power_supply_root, .{ .iterate = true }) catch return null;
        defer directory.close(io);
        var iterator = directory.iterateAssumeFirstIteration();

        var best: ?LinuxSensor = null;
        var best_rank: u8 = std.math.maxInt(u8);
        var best_name: [max_name_len]u8 = undefined;
        var best_name_len: usize = 0;

        while (iterator.next(io) catch return best) |entry| {
            if (entry.name.len > best_name.len) continue;
            const candidate = discoverCandidate(io, entry.name) orelse continue;
            const preferred = candidate.rank < best_rank or
                (candidate.rank == best_rank and
                    std.mem.order(u8, entry.name, best_name[0..best_name_len]) == .lt);
            if (!preferred) continue;

            best = candidate.sensor;
            best_rank = candidate.rank;
            best_name_len = entry.name.len;
            @memcpy(best_name[0..best_name_len], entry.name);
        }
        return best;
    }

    pub fn deinit(_: *LinuxSensor) void {}

    pub fn read(self: *const LinuxSensor, io: std.Io) ?Reading {
        const percent = switch (self.source) {
            .capacity => |*path| readPercent(io, path.slice()),
            .ratio => |*ratio| ratioPercent(
                readInteger(io, ratio.current.slice()) orelse return null,
                readInteger(io, ratio.full.slice()) orelse return null,
            ),
        } orelse return null;

        var status_buffer: [64]u8 = undefined;
        const status_text = readText(io, self.status.slice(), &status_buffer) orelse "";
        const status = parseStatus(status_text);
        return .{
            .percent = percent,
            .status = status,
            .seconds_to_empty = if (status == .discharging) readTimeToEmpty(io, &self.time_to_empty) else null,
        };
    }
};

fn discoverCandidate(io: std.Io, name: []const u8) ?Candidate {
    var path_buffer: [max_path_len]u8 = undefined;
    const type_path = supplyPath(&path_buffer, name, "type") orelse return null;
    var text_buffer: [64]u8 = undefined;
    const supply_type = readText(io, type_path, &text_buffer) orelse return null;
    if (!std.ascii.eqlIgnoreCase(supply_type, "Battery")) return null;

    const present_path = supplyPath(&path_buffer, name, "present") orelse return null;
    if (readInteger(io, present_path)) |present| if (present == 0) return null;

    const scope_path = supplyPath(&path_buffer, name, "scope") orelse return null;
    const scope = readText(io, scope_path, &text_buffer) orelse "";
    const rank = candidateRank(name, scope) orelse return null;

    const source: Source = source: {
        const capacity_path = supplyPath(&path_buffer, name, "capacity") orelse return null;
        if (readPercent(io, capacity_path) != null) {
            break :source .{ .capacity = Path.init(capacity_path) orelse return null };
        }

        const pairs = [_][2][]const u8{
            .{ "energy_now", "energy_full" },
            .{ "charge_now", "charge_full" },
        };
        for (pairs) |pair| {
            const current_path = supplyPath(&path_buffer, name, pair[0]) orelse continue;
            const current = readInteger(io, current_path) orelse continue;
            const current_copy = Path.init(current_path) orelse continue;
            const full_path = supplyPath(&path_buffer, name, pair[1]) orelse continue;
            const full = readInteger(io, full_path) orelse continue;
            if (ratioPercent(current, full) == null) continue;
            break :source .{ .ratio = .{
                .current = current_copy,
                .full = Path.init(full_path) orelse continue,
            } };
        }
        return null;
    };

    const status_path = supplyPath(&path_buffer, name, "status") orelse return null;
    return .{
        .sensor = .{
            .source = source,
            .status = Path.init(status_path) orelse return null,
            .time_to_empty = discoverTimeSources(io, name),
        },
        .rank = rank,
    };
}

fn discoverTimeSources(io: std.Io, name: []const u8) TimeSources {
    var result: TimeSources = .{};
    var path_buffer: [max_path_len]u8 = undefined;

    if (supplyPath(&path_buffer, name, "time_to_empty_now")) |path| {
        if (readInteger(io, path) != null) result.direct = Path.init(path);
    }

    const pairs = [_]struct {
        remaining: []const u8,
        rate: []const u8,
        energy: bool,
    }{
        .{ .remaining = "energy_now", .rate = "power_now", .energy = true },
        .{ .remaining = "charge_now", .rate = "current_now", .energy = false },
    };
    for (pairs) |pair| {
        const remaining_path = supplyPath(&path_buffer, name, pair.remaining) orelse continue;
        if (readInteger(io, remaining_path) == null) continue;
        const remaining_copy = Path.init(remaining_path) orelse continue;
        const rate_path = supplyPath(&path_buffer, name, pair.rate) orelse continue;
        if (readMagnitude(io, rate_path) == null) continue;
        const ratio: TimeRatio = .{
            .remaining = remaining_copy,
            .rate = Path.init(rate_path) orelse continue,
        };
        if (pair.energy) result.energy = ratio else result.charge = ratio;
    }
    return result;
}

fn readTimeToEmpty(io: std.Io, sources: *const TimeSources) ?u64 {
    if (sources.direct) |*path| {
        const seconds = readInteger(io, path.slice()) orelse 0;
        if (seconds > 0) return seconds;
    }
    if (sources.energy) |*ratio| {
        if (estimateSeconds(
            readInteger(io, ratio.remaining.slice()) orelse 0,
            readMagnitude(io, ratio.rate.slice()) orelse 0,
        )) |seconds| return seconds;
    }
    if (sources.charge) |*ratio| {
        if (estimateSeconds(
            readInteger(io, ratio.remaining.slice()) orelse 0,
            readMagnitude(io, ratio.rate.slice()) orelse 0,
        )) |seconds| return seconds;
    }
    return null;
}

fn estimateSeconds(remaining: u64, rate: u64) ?u64 {
    if (remaining == 0 or rate == 0) return null;
    const numerator = @as(u128, remaining) * 3_600;
    const seconds = (numerator + rate / 2) / rate;
    if (seconds == 0 or seconds > std.math.maxInt(u64)) return null;
    return @intCast(seconds);
}

fn candidateRank(name: []const u8, scope: []const u8) ?u8 {
    if (std.ascii.eqlIgnoreCase(scope, "Device")) return null;
    const system = std.ascii.eqlIgnoreCase(scope, "System");
    const conventional = std.mem.startsWith(u8, name, "BAT") or std.mem.startsWith(u8, name, "CMB");
    if (system and conventional) return 0;
    if (system) return 1;
    if (conventional) return 2;
    return 3;
}

fn supplyPath(buffer: []u8, name: []const u8, property: []const u8) ?[]const u8 {
    return std.fmt.bufPrint(buffer, "{s}/{s}/{s}", .{ power_supply_root, name, property }) catch null;
}

fn readPercent(io: std.Io, path: []const u8) ?u8 {
    const value = readInteger(io, path) orelse return null;
    return if (value <= 100) @intCast(value) else null;
}

fn ratioPercent(current: u64, full: u64) ?u8 {
    if (full == 0) return null;
    const rounded = (@as(u128, current) * 100 + full / 2) / full;
    return @intCast(@min(rounded, 100));
}

fn parseStatus(value: []const u8) Status {
    if (std.ascii.eqlIgnoreCase(value, "Charging")) return .charging;
    if (std.ascii.eqlIgnoreCase(value, "Discharging")) return .discharging;
    if (std.ascii.eqlIgnoreCase(value, "Full")) return .full;
    if (std.ascii.eqlIgnoreCase(value, "Not charging")) return .not_charging;
    return .unknown;
}

fn readInteger(io: std.Io, path: []const u8) ?u64 {
    var buffer: [64]u8 = undefined;
    const text = readText(io, path, &buffer) orelse return null;
    return std.fmt.parseInt(u64, text, 10) catch null;
}

fn readMagnitude(io: std.Io, path: []const u8) ?u64 {
    var buffer: [64]u8 = undefined;
    const text = readText(io, path, &buffer) orelse return null;
    const magnitude = if (std.mem.startsWith(u8, text, "-")) text[1..] else text;
    if (magnitude.len == 0) return null;
    return std.fmt.parseInt(u64, magnitude, 10) catch null;
}

fn readText(io: std.Io, path: []const u8, buffer: []u8) ?[]const u8 {
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
    defer file.close(io);
    const length = file.readPositionalAll(io, buffer, 0) catch return null;
    if (length == buffer.len) return null;
    return std.mem.trim(u8, buffer[0..length], " \t\r\n");
}

test "battery selection rejects peripherals and prefers system BAT devices" {
    try std.testing.expectEqual(@as(?u8, null), candidateRank("controller-battery", "Device"));
    try std.testing.expectEqual(@as(?u8, 0), candidateRank("BAT0", "System"));
    try std.testing.expectEqual(@as(?u8, 1), candidateRank("macsmc-battery", "System"));
    try std.testing.expectEqual(@as(?u8, 2), candidateRank("BAT1", "Unknown"));
}

test "battery capacity ratios are rounded and bounded" {
    try std.testing.expectEqual(@as(?u8, 50), ratioPercent(1, 2));
    try std.testing.expectEqual(@as(?u8, 67), ratioPercent(2, 3));
    try std.testing.expectEqual(@as(?u8, 100), ratioPercent(12, 10));
    try std.testing.expectEqual(@as(?u8, null), ratioPercent(1, 0));
}

test "battery status recognizes standard power supply values" {
    try std.testing.expectEqual(Status.charging, parseStatus("Charging"));
    try std.testing.expectEqual(Status.discharging, parseStatus("discharging"));
    try std.testing.expectEqual(Status.not_charging, parseStatus("Not charging"));
    try std.testing.expectEqual(Status.unknown, parseStatus("Pending"));
}

test "battery remaining time derives seconds from energy or charge rate" {
    try std.testing.expectEqual(@as(?u64, 7_200), estimateSeconds(10_000, 5_000));
    try std.testing.expectEqual(@as(?u64, 5_400), estimateSeconds(3_000, 2_000));
    try std.testing.expectEqual(@as(?u64, null), estimateSeconds(3_000, 0));
    try std.testing.expectEqual(@as(?u64, null), estimateSeconds(0, 2_000));
}
