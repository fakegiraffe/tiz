const std = @import("std");

pub const history_len = 1024;

pub const Kind = enum { linux_psi, macos };
pub const Metric = enum { psi, cpu_activity, memory_state, disk_activity, volume_activity };

/// Native qualitative states. Severity is a graph coordinate, never a stalled
/// time percentage or an invented continuous memory/temperature measurement.
pub const NativeLevel = enum {
    normal,
    warning,
    critical,
    nominal,
    fair,
    serious,

    pub fn label(self: NativeLevel) []const u8 {
        return switch (self) {
            .normal => "Normal",
            .warning => "Warning",
            .critical => "Critical",
            .nominal => "Nominal",
            .fair => "Fair",
            .serious => "Serious",
        };
    }

    pub fn severity(self: NativeLevel) f32 {
        return switch (self) {
            .normal, .nominal => 0,
            .fair => 1.0 / 3.0,
            .warning => 0.5,
            .serious => 2.0 / 3.0,
            .critical => 1,
        };
    }

    pub fn compactLabel(self: NativeLevel) []const u8 {
        return switch (self) {
            .normal => "Normal",
            .warning => "Warn",
            .critical => "Crit",
            .nominal => "Nom.",
            .fair => "Fair",
            .serious => "Ser.",
        };
    }
};

pub const Averages = struct {
    ten: f32 = 0,
    sixty: f32 = 0,
    three_hundred: f32 = 0,
};

const Reading = struct {
    averages: Averages,
    total_us: u64,
};

pub const Resource = struct {
    metric: Metric = .psi,
    available: bool = false,
    current: f32 = 0,
    averages: Averages = .{},
    history: []const f32 = &.{},
    history_head: usize = 0,
    native_level: ?NativeLevel = null,
    bytes_per_second: ?f64 = null,
    scale_bytes_per_second: ?f64 = null,
};

pub const Sample = struct {
    kind: Kind = .linux_psi,
    cpu: Resource = .{},
    memory: Resource = .{},
    io: Resource = .{},

    pub fn available(self: Sample) bool {
        return self.cpu.available or self.memory.available or self.io.available;
    }
};

const State = struct {
    previous_total_us: ?u64 = null,
    previous_time_ns: ?i96 = null,
    current_pressure: f32 = 0,
    averages: Averages = .{},
    history: [history_len]f32 = @splat(0),
    history_head: usize = 0,

    fn update(self: *State, reading: Reading, now_ns: i96) void {
        self.current_pressure = if (self.previous_total_us) |previous_total|
            intervalPressure(reading.total_us, previous_total, now_ns, self.previous_time_ns orelse now_ns)
        else
            percentToRatio(reading.averages.ten);
        self.averages = reading.averages;
        self.history[self.history_head] = self.current_pressure;
        self.history_head = (self.history_head + 1) % history_len;
        self.previous_total_us = reading.total_us;
        self.previous_time_ns = now_ns;
    }

    fn sample(self: *const State, available: bool) Resource {
        return .{
            .available = available,
            .current = self.current_pressure,
            .averages = self.averages,
            .history = self.history[0..],
            .history_head = self.history_head,
        };
    }

    fn resetInterval(self: *State) void {
        self.previous_total_us = null;
        self.previous_time_ns = null;
        self.current_pressure = 0;
    }
};

pub const Sampler = struct {
    cpu: State = .{},
    memory: State = .{},
    io: State = .{},
    macos: if (@import("darwin.zig").enabled) @import("macos_pressure.zig").Sampler else void = if (@import("darwin.zig").enabled) .{} else {},

    pub fn update(self: *Sampler, io_context: std.Io, now_ns: i96) Sample {
        if (@import("darwin.zig").enabled) return self.macos.update(now_ns);
        return .{
            .cpu = updateResource(&self.cpu, io_context, now_ns, "/proc/pressure/cpu"),
            .memory = updateResource(&self.memory, io_context, now_ns, "/proc/pressure/memory"),
            .io = updateResource(&self.io, io_context, now_ns, "/proc/pressure/io"),
        };
    }

    pub fn resetIntervals(self: *Sampler) void {
        if (@import("darwin.zig").enabled) self.macos.resetHistories();
        self.cpu.resetInterval();
        self.memory.resetInterval();
        self.io.resetInterval();
    }

    pub fn deinit(self: *Sampler) void {
        if (@import("darwin.zig").enabled) self.macos.deinit();
    }
};

fn updateResource(state: *State, io: std.Io, now_ns: i96, path: []const u8) Resource {
    const reading = read(io, path) orelse return state.sample(false);
    state.update(reading, now_ns);
    return state.sample(true);
}

fn read(io: std.Io, path: []const u8) ?Reading {
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
    defer file.close(io);
    var buffer: [512]u8 = undefined;
    const length = file.readPositionalAll(io, &buffer, 0) catch return null;
    if (length == buffer.len) return null;
    return parse(buffer[0..length]);
}

fn parse(data: []const u8) ?Reading {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t\r");
        if (!std.mem.eql(u8, fields.next() orelse continue, "some")) continue;

        var ten: ?f32 = null;
        var sixty: ?f32 = null;
        var three_hundred: ?f32 = null;
        var total_us: ?u64 = null;
        while (fields.next()) |field| {
            if (std.mem.startsWith(u8, field, "avg10=")) {
                ten = parsePercent(field["avg10=".len..]);
            } else if (std.mem.startsWith(u8, field, "avg60=")) {
                sixty = parsePercent(field["avg60=".len..]);
            } else if (std.mem.startsWith(u8, field, "avg300=")) {
                three_hundred = parsePercent(field["avg300=".len..]);
            } else if (std.mem.startsWith(u8, field, "total=")) {
                total_us = std.fmt.parseInt(u64, field["total=".len..], 10) catch null;
            }
        }
        return .{
            .averages = .{
                .ten = ten orelse return null,
                .sixty = sixty orelse return null,
                .three_hundred = three_hundred orelse return null,
            },
            .total_us = total_us orelse return null,
        };
    }
    return null;
}

fn parsePercent(text: []const u8) ?f32 {
    const value = std.fmt.parseFloat(f32, text) catch return null;
    if (!std.math.isFinite(value) or value < 0 or value > 100) return null;
    return value;
}

fn percentToRatio(percent: f32) f32 {
    return std.math.clamp(percent / 100, 0, 1);
}

fn intervalPressure(current_total_us: u64, previous_total_us: u64, current_time_ns: i96, previous_time_ns: i96) f32 {
    if (current_total_us < previous_total_us or current_time_ns <= previous_time_ns) return 0;
    const stalled_ns = @as(f64, @floatFromInt(current_total_us - previous_total_us)) * 1000.0;
    const elapsed_ns: f64 = @floatFromInt(current_time_ns - previous_time_ns);
    return @floatCast(std.math.clamp(stalled_ns / elapsed_ns, 0, 1));
}

test "parse pressure some averages and cumulative time" {
    const reading = parse(
        \\some avg10=12.34 avg60=5.67 avg300=1.25 total=987654
        \\full avg10=3.00 avg60=2.00 avg300=1.00 total=123456
    ).?;
    try std.testing.expectApproxEqAbs(@as(f32, 12.34), reading.averages.ten, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 5.67), reading.averages.sixty, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.25), reading.averages.three_hundred, 0.001);
    try std.testing.expectEqual(@as(u64, 987654), reading.total_us);
}

test "reject incomplete or invalid pressure records" {
    try std.testing.expect(parse("some avg10=1.0 avg60=2.0 total=3\n") == null);
    try std.testing.expect(parse("some avg10=nan avg60=2.0 avg300=3.0 total=4\n") == null);
    try std.testing.expect(parse("full avg10=1.0 avg60=2.0 avg300=3.0 total=4\n") == null);
}

test "derive current pressure from cumulative stall time" {
    try std.testing.expectApproxEqAbs(
        @as(f32, 0.25),
        intervalPressure(1_250_000, 1_000_000, 2 * std.time.ns_per_s, std.time.ns_per_s),
        0.0001,
    );
    try std.testing.expectEqual(@as(f32, 0), intervalPressure(10, 20, 2, 1));
    try std.testing.expectEqual(@as(f32, 0), intervalPressure(20, 10, 1, 2));
}

test "first sample starts from the kernel ten-second average" {
    var state: State = .{};
    state.update(.{
        .averages = .{ .ten = 12.5, .sixty = 6.0, .three_hundred = 3.0 },
        .total_us = 1000,
    }, std.time.ns_per_s);
    try std.testing.expectApproxEqAbs(@as(f32, 0.125), state.current_pressure, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.125), state.history[0], 0.0001);
    try std.testing.expectEqual(@as(usize, 1), state.history_head);
}
