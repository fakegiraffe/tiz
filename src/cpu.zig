const std = @import("std");
const darwin = @import("darwin.zig");

const Counters = struct {
    total: u64,
    idle: u64,
};

pub const Sample = struct {
    total: f32,
    per_core: []const f32,
    total_delta_ticks: u64,
    frequency: ?FrequencyRange,
};

pub const FrequencyRange = struct { min_mhz: f32, max_mhz: f32 };
pub const LoadAverage = struct { one: f32, five: f32, fifteen: f32 };

pub fn modelName(io: std.Io, allocator: std.mem.Allocator) ![]const u8 {
    if (darwin.enabled) {
        var buffer: [256]u8 = undefined;
        return allocator.dupe(u8, darwin.sysctlText("machdep.cpu.brand_string", &buffer) orelse "Apple Silicon");
    }
    const file = try std.Io.Dir.openFileAbsolute(io, "/proc/cpuinfo", .{});
    defer file.close(io);

    var buffer: [8192]u8 = undefined;
    const length = try file.readPositionalAll(io, &buffer, 0);
    const model = parseModelName(buffer[0..length]) orelse return error.CpuModelNotFound;
    return allocator.dupe(u8, withoutCoreCount(model));
}

fn withoutCoreCount(model: []const u8) []const u8 {
    const suffix = "-Core Processor";
    if (!std.mem.endsWith(u8, model, suffix)) return model;
    var digit_start = model.len - suffix.len;
    while (digit_start > 0 and std.ascii.isDigit(model[digit_start - 1])) digit_start -= 1;
    if (digit_start == model.len - suffix.len or digit_start == 0 or model[digit_start - 1] != ' ') return model;
    return std.mem.trim(u8, model[0 .. digit_start - 1], " \t");
}

fn parseModelName(data: []const u8) ?[]const u8 {
    const keys = [_][]const u8{ "model name", "Hardware", "Processor", "cpu model" };
    for (keys) |wanted| {
        var lines = std.mem.splitScalar(u8, data, '\n');
        while (lines.next()) |line| {
            const separator = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            const key = std.mem.trim(u8, line[0..separator], " \t");
            if (!std.mem.eql(u8, key, wanted)) continue;
            const value = std.mem.trim(u8, line[separator + 1 ..], " \t\r");
            if (value.len > 0) return value;
        }
    }
    return null;
}

pub const Sampler = struct {
    allocator: std.mem.Allocator,
    previous_total: Counters = .{ .total = 0, .idle = 0 },
    previous_cores: std.ArrayList(Counters) = .empty,
    core_usage: std.ArrayList(f32) = .empty,
    started: bool = false,
    macos_frequency: if (darwin.enabled) ?@import("macos_cpu_frequency.zig").Sampler else void = if (darwin.enabled) null else {},
    frequency_attempted: bool = false,

    pub fn init(allocator: std.mem.Allocator) Sampler {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Sampler) void {
        if (darwin.enabled) if (self.macos_frequency) |*sampler| sampler.deinit();
        self.previous_cores.deinit(self.allocator);
        self.core_usage.deinit(self.allocator);
    }

    pub fn update(self: *Sampler, io: std.Io) !Sample {
        if (darwin.enabled) return self.updateDarwin();
        const file = try std.Io.Dir.openFileAbsolute(io, "/proc/stat", .{});
        defer file.close(io);

        var buffer: [64 * 1024]u8 = undefined;
        const data = buffer[0..try file.readPositionalAll(io, &buffer, 0)];

        self.core_usage.clearRetainingCapacity();
        var aggregate_usage: f32 = 0;
        var total_delta_ticks: u64 = 0;
        var saw_aggregate = false;
        var core_index: usize = 0;

        var lines = std.mem.splitScalar(u8, data, '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "cpu")) break;

            var fields = std.mem.tokenizeAny(u8, line, " \t");
            const label = fields.next() orelse return error.InvalidProcStat;
            const current = try parseCounters(&fields);

            if (std.mem.eql(u8, label, "cpu")) {
                if (self.started) {
                    aggregate_usage = calculateUsage(self.previous_total, current);
                    total_delta_ticks = current.total -| self.previous_total.total;
                }
                self.previous_total = current;
                saw_aggregate = true;
                continue;
            }

            const value = if (self.started and core_index < self.previous_cores.items.len)
                calculateUsage(self.previous_cores.items[core_index], current)
            else
                0;
            try self.core_usage.append(self.allocator, value);

            if (core_index < self.previous_cores.items.len) {
                self.previous_cores.items[core_index] = current;
            } else {
                try self.previous_cores.append(self.allocator, current);
            }
            core_index += 1;
        }

        if (!saw_aggregate) return error.InvalidProcStat;
        self.previous_cores.items.len = core_index;
        self.started = true;

        return .{
            .total = aggregate_usage,
            .per_core = self.core_usage.items,
            .total_delta_ticks = total_delta_ticks,
            .frequency = readFrequencyRange(io),
        };
    }

    fn updateDarwin(self: *Sampler) !Sample {
        const c = darwin.c;
        const host = c.mach_host_self();
        defer _ = c.mach_port_deallocate(c.mach_task_self_, host);
        var count: c.natural_t = 0;
        var data: c.processor_info_array_t = null;
        var length: c.mach_msg_type_number_t = 0;
        if (c.host_processor_info(host, c.PROCESSOR_CPU_LOAD_INFO, &count, &data, &length) != c.KERN_SUCCESS)
            return error.CpuStatisticsUnavailable;
        defer _ = c.vm_deallocate(c.mach_task_self_, @intFromPtr(data), @as(usize, length) * @sizeOf(c.integer_t));
        if (count == 0 or length < @as(usize, count) * c.CPU_STATE_MAX) return error.InvalidCpuStatistics;
        const cores: [*]const c.processor_cpu_load_info_data_t = @ptrCast(@alignCast(data));
        try self.core_usage.resize(self.allocator, count);
        const old_count = self.previous_cores.items.len;
        try self.previous_cores.resize(self.allocator, count);
        var total: Counters = .{ .total = 0, .idle = 0 };
        for (cores[0..count], 0..) |core, index| {
            var current: Counters = .{ .total = 0, .idle = core.cpu_ticks[c.CPU_STATE_IDLE] };
            for (core.cpu_ticks) |ticks| current.total += ticks;
            self.core_usage.items[index] = if (self.started and index < old_count)
                calculateUsage(self.previous_cores.items[index], current)
            else
                0;
            self.previous_cores.items[index] = current;
            total.total += current.total;
            total.idle += current.idle;
        }
        const usage = if (self.started) calculateUsage(self.previous_total, total) else 0;
        const delta = if (self.started) total.total -| self.previous_total.total else 0;
        self.previous_total = total;
        self.started = true;
        if (!self.frequency_attempted) {
            self.frequency_attempted = true;
            self.macos_frequency = @import("macos_cpu_frequency.zig").Sampler.init() catch null;
        }
        return .{
            .total = usage,
            .per_core = self.core_usage.items,
            .total_delta_ticks = delta,
            .frequency = if (self.macos_frequency) |*sampler| sampler.read() else null,
        };
    }
};

fn readFrequencyRange(io: std.Io) ?FrequencyRange {
    const file = std.Io.Dir.openFileAbsolute(io, "/proc/cpuinfo", .{}) catch return null;
    defer file.close(io);

    var buffer: [4096]u8 = undefined;
    var file_reader = file.reader(io, &buffer);
    var result: FrequencyRange = .{ .min_mhz = std.math.floatMax(f32), .max_mhz = 0 };
    var found = false;
    while (file_reader.interface.takeDelimiter('\n') catch return null) |line| {
        const mhz = parseMhz(line) orelse continue;
        result.min_mhz = @min(result.min_mhz, mhz);
        result.max_mhz = @max(result.max_mhz, mhz);
        found = true;
    }
    return if (found) result else null;
}

pub fn loadAverage(io: std.Io) ?LoadAverage {
    if (darwin.enabled) {
        var averages: [3]f64 = undefined;
        if (darwin.c.getloadavg(&averages, 3) != 3) return null;
        return .{ .one = @floatCast(averages[0]), .five = @floatCast(averages[1]), .fifteen = @floatCast(averages[2]) };
    }
    const file = std.Io.Dir.openFileAbsolute(io, "/proc/loadavg", .{}) catch return null;
    defer file.close(io);

    var buffer: [128]u8 = undefined;
    const length = file.readPositionalAll(io, &buffer, 0) catch return null;
    if (length == buffer.len) return null;
    return parseLoadAverage(buffer[0..length]);
}

fn parseLoadAverage(data: []const u8) ?LoadAverage {
    var fields = std.mem.tokenizeAny(u8, data, " \t\r\n");
    return .{
        .one = std.fmt.parseFloat(f32, fields.next() orelse return null) catch return null,
        .five = std.fmt.parseFloat(f32, fields.next() orelse return null) catch return null,
        .fifteen = std.fmt.parseFloat(f32, fields.next() orelse return null) catch return null,
    };
}

fn parseMhz(line: []const u8) ?f32 {
    const separator = std.mem.indexOfScalar(u8, line, ':') orelse return null;
    const key = std.mem.trim(u8, line[0..separator], " \t");
    if (!std.mem.eql(u8, key, "cpu MHz")) return null;
    return std.fmt.parseFloat(f32, std.mem.trim(u8, line[separator + 1 ..], " \t\r")) catch null;
}

fn parseCounters(fields: anytype) !Counters {
    var total: u64 = 0;
    var idle: u64 = 0;
    var index: usize = 0;

    while (fields.next()) |field| : (index += 1) {
        const value = try std.fmt.parseInt(u64, field, 10);
        if (index < 8) total += value; // guest values are already included in user/nice
        if (index == 3 or index == 4) idle += value;
    }
    if (index < 4) return error.InvalidProcStat;
    return .{ .total = total, .idle = idle };
}

fn calculateUsage(previous: Counters, current: Counters) f32 {
    if (current.total <= previous.total or current.idle < previous.idle) return 0;
    const total_delta = current.total - previous.total;
    const idle_delta = current.idle - previous.idle;
    if (idle_delta >= total_delta) return 0;
    const busy_delta = total_delta - idle_delta;
    return @as(f32, @floatFromInt(busy_delta)) / @as(f32, @floatFromInt(total_delta));
}

test "parse counters excludes guest fields" {
    var fields = std.mem.tokenizeAny(u8, "10 2 3 40 5 1 2 4 9 8", " \t");
    const counters = try parseCounters(&fields);
    try std.testing.expectEqual(@as(u64, 67), counters.total);
    try std.testing.expectEqual(@as(u64, 45), counters.idle);
}

test "calculate usage from counter deltas" {
    const value = calculateUsage(
        .{ .total = 100, .idle = 60 },
        .{ .total = 200, .idle = 85 },
    );
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), value, 0.0001);
    // Whole-percent cutoffs must include a sample with exactly that fraction of busy ticks.
    try std.testing.expectEqual(@as(f32, 0.01), calculateUsage(.{ .total = 0, .idle = 0 }, .{ .total = 100, .idle = 99 }));
}

test "parse CPU model name" {
    const data = "processor: 0\nmodel name: AMD Ryzen Test CPU\n";
    try std.testing.expectEqualStrings("AMD Ryzen Test CPU", parseModelName(data).?);
}

test "remove AMD core count suffix without changing Intel Core branding" {
    try std.testing.expectEqualStrings(
        "AMD Ryzen 9 5950X",
        withoutCoreCount("AMD Ryzen 9 5950X 16-Core Processor"),
    );
    try std.testing.expectEqualStrings(
        "Intel(R) Core(TM) i9-13900K",
        withoutCoreCount("Intel(R) Core(TM) i9-13900K"),
    );
}

test "parse load average" {
    const load = parseLoadAverage("1.25 0.75 0.50 2/100 1234\n").?;
    try std.testing.expectApproxEqAbs(@as(f32, 1.25), load.one, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), load.five, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.50), load.fifteen, 0.001);
}

test "parse current MHz" {
    try std.testing.expectApproxEqAbs(@as(f32, 4099.781), parseMhz("cpu MHz\t: 4099.781").?, 0.001);
    try std.testing.expect(parseMhz("model name: Test CPU") == null);
}
