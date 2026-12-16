//! Native activity estimates in the shared CPU/Mem/I/O pressure layout.
//! CPU uses active ticks; I/O uses root storage throughput with adaptive scale.
//! Memory is the kernel pressure state. None is Linux PSI stalled time.
const std = @import("std");
const darwin = @import("darwin.zig");
const pressure = @import("pressure.zig");
const storage = @import("macos_disk.zig");
const Ref = ?*const anyopaque;
const Level = pressure.NativeLevel;

pub const Sampler = struct {
    cpu: State = .{},
    cpu_ticks: CpuActivity = .{},
    memory: State = .{},
    thermal_reader: ?ThermalReader = null,
    thermal_error: ?anyerror = null,
    attempted: bool = false,
    raw_memory: ?u32 = null,
    raw_thermal: ?c_long = null,
    io_reader: ?storage.Sampler = null,
    io_error: ?anyerror = null,

    pub fn update(self: *Sampler, now_ns: i96) pressure.Sample {
        if (!self.attempted) {
            self.attempted = true;
            self.thermal_reader = ThermalReader.init() catch |err| blk: {
                self.thermal_error = err;
                break :blk null;
            };
            self.io_reader = storage.Sampler.init() catch |err| blk: {
                self.io_error = err;
                break :blk null;
            };
        }
        self.raw_memory = darwin.sysctlValue(u32, "kern.memorystatus_vm_pressure_level");
        self.raw_thermal = if (self.thermal_reader) |*reader| reader.read() else null;
        var cpu = self.cpu.recordValue(self.cpu_ticks.update(), .cpu_activity);
        cpu.native_level = thermalLevel(self.raw_thermal);
        return .{
            .kind = .macos,
            .cpu = cpu,
            .memory = self.memory.record(memoryLevel(self.raw_memory)),
            .io = if (self.io_reader) |*reader| ioResource(reader.updateRoot(now_ns)) else .{ .metric = .disk_activity },
        };
    }

    pub fn resetHistories(self: *Sampler) void {
        // A hidden interval has no pressure samples. Start a fresh history
        // rather than implying the two visible periods were contiguous.
        self.memory = .{};
        self.cpu = .{};
        self.cpu_ticks = .{};
        if (self.io_reader) |*reader| reader.clear(0);
    }

    pub fn deinit(self: *Sampler) void {
        if (self.thermal_reader) |*reader| reader.deinit();
        if (self.io_reader) |*reader| reader.deinit();
    }

    pub fn describe(self: *const Sampler, writer: *std.Io.Writer) !void {
        const memory = memoryLevel(self.raw_memory);
        const thermal = thermalLevel(self.raw_thermal);
        try writer.print("macOS pressure: memory={s} (raw={any}), thermal={s} (raw={any})\n", .{
            if (memory) |value| value.label() else "unavailable",
            self.raw_memory,
            if (thermal) |value| value.label() else "unavailable",
            self.raw_thermal,
        });
        if (self.thermal_error) |err| try writer.print("  thermal pressure source: {s}\n", .{@errorName(err)});
        if (self.io_error) |err| try writer.print("  I/O activity source: {s}\n", .{@errorName(err)});
    }
};

const State = struct {
    history: [pressure.history_len]f32 = @splat(0),
    head: usize = 0,

    fn record(self: *State, level: ?Level) pressure.Resource {
        var result = self.recordValue(if (level) |value| value.severity() else null, .memory_state);
        result.native_level = level;
        return result;
    }

    fn recordValue(self: *State, reading: ?f32, metric: pressure.Metric) pressure.Resource {
        const value = reading orelse {
            self.* = .{};
            return .{ .metric = metric };
        };
        self.history[self.head] = value;
        self.head = (self.head + 1) % pressure.history_len;
        return .{
            .available = true,
            .metric = metric,
            .current = value,
            .history = &self.history,
            .history_head = self.head,
        };
    }
};

fn ioResource(activity: ?storage.Activity) pressure.Resource {
    const sample = activity orelse return .{ .metric = .disk_activity };
    const tracker = sample.tracker;
    return .{
        .metric = if (sample.physical) .disk_activity else .volume_activity,
        .available = tracker.bytes_per_second != null,
        .current = tracker.history[(tracker.head + storage.history_len - 1) % storage.history_len],
        .history = &tracker.history,
        .history_head = tracker.head,
        .bytes_per_second = tracker.bytes_per_second,
        .scale_bytes_per_second = tracker.scale,
    };
}

const CpuActivity = struct {
    previous: ?[4]u32 = null,

    fn update(self: *CpuActivity) ?f32 {
        const c = darwin.c;
        const host = c.mach_host_self();
        defer _ = c.mach_port_deallocate(c.mach_task_self_, host);
        var load: c.host_cpu_load_info_data_t = undefined;
        var count: c.mach_msg_type_number_t = c.HOST_CPU_LOAD_INFO_COUNT;
        if (c.host_statistics(host, c.HOST_CPU_LOAD_INFO, @ptrCast(&load), &count) != c.KERN_SUCCESS or count < c.HOST_CPU_LOAD_INFO_COUNT) {
            self.previous = null;
            return null;
        }
        const current: [4]u32 = load.cpu_ticks;
        const previous = self.previous;
        self.previous = current;
        return cpuActivity(current, previous orelse return null);
    }
};

fn cpuActivity(current: [4]u32, previous: [4]u32) ?f32 {
    var total: u64 = 0;
    for (current, previous) |next, before| total += next -% before;
    if (total == 0) return null;
    const idle: u64 = current[2] -% previous[2]; // CPU_STATE_IDLE
    return @as(f32, @floatFromInt(total - idle)) / @as(f32, @floatFromInt(total));
}

fn memoryLevel(raw: ?u32) ?Level {
    return switch (raw orelse return null) {
        1 => .normal,
        2 => .warning,
        4 => .critical,
        else => null,
    };
}

fn thermalLevel(raw: ?c_long) ?Level {
    return switch (raw orelse return null) {
        0 => .nominal,
        1 => .fair,
        2 => .serious,
        3 => .critical,
        else => null,
    };
}

/// NSProcessInfo.thermalState is a public Foundation API. Resolve its scalar
/// Objective-C calls at runtime so the cross build needs no Foundation SDK.
const ThermalReader = struct {
    foundation: std.DynLib,
    objc: std.DynLib,
    process: Ref,
    selector: Ref,
    send_state: *const fn (Ref, Ref) callconv(.c) c_long,
    pool_push: *const fn () callconv(.c) Ref,
    pool_pop: *const fn (Ref) callconv(.c) void,

    fn init() !ThermalReader {
        var foundation = try std.DynLib.open("/System/Library/Frameworks/Foundation.framework/Foundation");
        errdefer foundation.close();
        var objc = try std.DynLib.open("/usr/lib/libobjc.A.dylib");
        errdefer objc.close();
        const get_class = try symbol(&objc, *const fn ([*:0]const u8) callconv(.c) Ref, "objc_getClass");
        const register = try symbol(&objc, *const fn ([*:0]const u8) callconv(.c) Ref, "sel_registerName");
        const send_object = try symbol(&objc, *const fn (Ref, Ref) callconv(.c) Ref, "objc_msgSend");
        const pool_push = try symbol(&objc, @FieldType(ThermalReader, "pool_push"), "objc_autoreleasePoolPush");
        const pool_pop = try symbol(&objc, @FieldType(ThermalReader, "pool_pop"), "objc_autoreleasePoolPop");
        const pool = pool_push();
        defer pool_pop(pool);
        const class = get_class("NSProcessInfo") orelse return error.ThermalPressureUnavailable;
        const process_selector = register("processInfo") orelse return error.ThermalPressureUnavailable;
        const selector = register("thermalState") orelse return error.ThermalPressureUnavailable;
        const process = send_object(class, process_selector) orelse return error.ThermalPressureUnavailable;
        return .{
            .foundation = foundation,
            .objc = objc,
            .process = process, // Foundation owns the processInfo singleton.
            .selector = selector,
            .send_state = try symbol(&objc, @FieldType(ThermalReader, "send_state"), "objc_msgSend"),
            .pool_push = pool_push,
            .pool_pop = pool_pop,
        };
    }

    fn read(self: *const ThermalReader) c_long {
        const pool = self.pool_push();
        defer self.pool_pop(pool);
        return self.send_state(self.process, self.selector);
    }

    fn deinit(self: *ThermalReader) void {
        self.objc.close();
        self.foundation.close();
    }
};

fn symbol(library: *std.DynLib, comptime T: type, name: [:0]const u8) !T {
    return library.lookup(T, name) orelse error.ThermalPressureSymbolUnavailable;
}

test "native pressure states reject unreadable and unknown values" {
    comptime {
        try std.testing.expectEqual(@as(?Level, .normal), memoryLevel(1));
        try std.testing.expectEqual(@as(?Level, .warning), memoryLevel(2));
        try std.testing.expectEqual(@as(?Level, .critical), memoryLevel(4));
        for ([_]?u32{ null, 0, 3, 5, 100 }) |raw| try std.testing.expect(memoryLevel(raw) == null);
        try std.testing.expectEqual(@as(?Level, .nominal), thermalLevel(0));
        try std.testing.expectEqual(@as(?Level, .fair), thermalLevel(1));
        try std.testing.expectEqual(@as(?Level, .serious), thermalLevel(2));
        try std.testing.expectEqual(@as(?Level, .critical), thermalLevel(3));
        for ([_]?c_long{ null, -1, 4, 100 }) |raw| try std.testing.expect(thermalLevel(raw) == null);
    }
}

test "native pressure history preserves valid normal and clears unavailable gaps" {
    comptime {
        @setEvalBranchQuota(20_000);
        var state: State = .{};
        const normal = state.record(.normal);
        try std.testing.expect(normal.available and normal.current == 0);
        try std.testing.expectEqual(@as(usize, 1), normal.history_head);
        const warning = state.record(.warning);
        try std.testing.expectEqual(@as(f32, 0.5), warning.current);
        try std.testing.expectEqual(@as(f32, 0), warning.history[0]);
        try std.testing.expectEqual(@as(f32, 0.5), warning.history[1]);
        const missing = state.record(null);
        try std.testing.expect(!missing.available and missing.native_level == null);
        const critical = state.record(.critical);
        try std.testing.expectEqual(@as(usize, 1), critical.history_head);
        try std.testing.expectEqual(@as(f32, 1), critical.history[0]);
        try std.testing.expectEqual(@as(f32, 0), critical.history[1]);
        try std.testing.expectApproxEqAbs(@as(f32, 2.0 / 3.0), Level.serious.severity(), 0.0001);
    }
}

test "macOS CPU activity uses active tick deltas including counter wrap" {
    comptime {
        try std.testing.expectApproxEqAbs(@as(f32, 0.25), cpuActivity(.{ 15, 20, 45, 30 }, .{ 10, 20, 30, 30 }).?, 0.0001);
        try std.testing.expectEqual(@as(?f32, 0), cpuActivity(.{ 10, 20, 40, 30 }, .{ 10, 20, 30, 30 }));
        try std.testing.expect(cpuActivity(.{ 10, 20, 30, 30 }, .{ 10, 20, 30, 30 }) == null);
        try std.testing.expectApproxEqAbs(@as(f32, 0.5), cpuActivity(.{ 4, 20, 40, 30 }, .{ std.math.maxInt(u32) - 5, 20, 30, 30 }).?, 0.0001);
    }
}

test "macOS I/O activity preserves the measured rate and capture-time scale" {
    comptime {
        @setEvalBranchQuota(20_000);
        var tracker: storage.Tracker = .{};
        tracker.record(.{ .read = 0, .written = 0 }, 0);
        try std.testing.expect(!ioResource(.{ .tracker = &tracker, .physical = true }).available);
        tracker.record(.{ .read = 1024 * 1024, .written = 0 }, std.time.ns_per_s);
        const sample = ioResource(.{ .tracker = &tracker, .physical = true });
        try std.testing.expect(sample.available);
        try std.testing.expectEqual(pressure.Metric.disk_activity, sample.metric);
        try std.testing.expectEqual(@as(?f64, 1024 * 1024), sample.bytes_per_second);
        try std.testing.expect(sample.scale_bytes_per_second.? >= sample.bytes_per_second.?);
        try std.testing.expect(sample.current > 0 and sample.current <= 1);
        tracker.record(.{ .read = 1024 * 1024, .written = 0 }, 2 * std.time.ns_per_s);
        const idle = ioResource(.{ .tracker = &tracker, .physical = false });
        try std.testing.expect(idle.available and idle.current == 0);
        try std.testing.expectEqual(pressure.Metric.volume_activity, idle.metric);
        try std.testing.expectEqual(@as(?f64, 0), idle.bytes_per_second);
        try std.testing.expect(!ioResource(null).available);
    }
}
