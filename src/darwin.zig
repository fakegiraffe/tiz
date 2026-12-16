//! Small Darwin bindings shared by the collectors. No commands or subprocesses.
const std = @import("std");
pub const enabled = @import("builtin").os.tag == .macos;
pub const c = if (enabled) @import("libc") else struct {};

pub fn sysctlValue(comptime T: type, name: [:0]const u8) ?T {
    var value: T = undefined;
    var size: usize = @sizeOf(T);
    if (c.sysctlbyname(name, &value, &size, null, 0) != 0 or size != @sizeOf(T)) return null;
    return value;
}

pub fn sysctlText(name: [:0]const u8, buffer: []u8) ?[]const u8 {
    var size = buffer.len;
    if (c.sysctlbyname(name, buffer.ptr, &size, null, 0) != 0 or size > buffer.len) return null;
    return std.mem.sliceTo(buffer[0..size], 0);
}

pub fn uptimeSeconds() ?u64 {
    const boot = sysctlValue(c.struct_timeval, "kern.boottime") orelse return null;
    var now: c.struct_timeval = undefined;
    if (c.gettimeofday(&now, null) != 0 or now.tv_sec < boot.tv_sec) return null;
    return @intCast(now.tv_sec - boot.tv_sec);
}

/// Convert proc_taskinfo Mach absolute time to nanoseconds before comparing
/// against a wall-clock interval. M1 uses a non-unit timebase (125/3).
pub fn machNanoseconds(ticks: u64, numerator: u32, denominator: u32) ?u64 {
    if (numerator == 0 or denominator == 0) return null;
    const ns = @as(u128, ticks) * numerator / denominator;
    return @intCast(@min(ns, std.math.maxInt(u64)));
}

/// CPU-time arguments have already been converted to nanoseconds.
pub fn processCpu(current: u64, previous: u64, elapsed_ns: i96, core_count: usize, per_core: bool) f32 {
    if (current < previous or elapsed_ns <= 0) return 0;
    const capacity: f64 = if (per_core) 1 else @floatFromInt(@max(core_count, 1));
    return @floatCast(@as(f64, @floatFromInt(current - previous)) /
        @as(f64, @floatFromInt(elapsed_ns)) / capacity);
}

/// Parse only argv from KERN_PROCARGS2. Never retain the following environment.
pub fn processArguments(data: []const u8) ?[]const u8 {
    if (data.len < @sizeOf(i32)) return null;
    const argc = std.mem.readInt(i32, data[0..4], .little);
    if (argc <= 0) return null;
    var offset: usize = 4;
    const executable_end = std.mem.indexOfScalarPos(u8, data, offset, 0) orelse return null;
    offset = executable_end + 1;
    while (offset < data.len and data[offset] == 0) : (offset += 1) {}
    const start = offset;
    var argument: i32 = 0;
    while (argument < argc) : (argument += 1) {
        const end = std.mem.indexOfScalarPos(u8, data, offset, 0) orelse return null;
        offset = end + 1;
    }
    return data[start .. offset - 1];
}

pub fn readProcessCommand(pid: u32, buffer: []u8) ?[]const u8 {
    var mib = [_]c_int{ c.CTL_KERN, c.KERN_PROCARGS2, @intCast(pid) };
    var length = buffer.len;
    if (c.sysctl(&mib, mib.len, buffer.ptr, &length, null, 0) == 0 and length <= buffer.len) {
        if (processArguments(buffer[0..length])) |arguments| return arguments;
    }
    const count = c.proc_pidpath(@intCast(pid), buffer.ptr, @intCast(buffer.len));
    return if (count > 0) std.mem.sliceTo(buffer[0..@min(@as(usize, @intCast(count)), buffer.len)], 0) else null;
}

test "Darwin process CPU uses wall time and respects machine normalization" {
    try std.testing.expectApproxEqAbs(@as(f32, 2), processCpu(3_000_000_000, 1_000_000_000, std.time.ns_per_s, 8, true), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), processCpu(3_000_000_000, 1_000_000_000, std.time.ns_per_s, 8, false), 0.0001);
    try std.testing.expectEqual(@as(f32, 0), processCpu(1, 2, 10, 8, true));
    try std.testing.expectEqual(@as(f32, 0), processCpu(2, 1, 0, 8, true));
}

test "Apple Silicon Mach timebase conversion retains precision without overflow" {
    try std.testing.expectEqual(@as(?u64, 1_000_000_000), machNanoseconds(24_000_000, 125, 3));
    try std.testing.expectEqual(@as(?u64, 42), machNanoseconds(42, 1, 1));
    try std.testing.expectEqual(@as(?u64, std.math.maxInt(u64)), machNanoseconds(std.math.maxInt(u64), 125, 3));
    try std.testing.expectEqual(@as(?u64, null), machNanoseconds(42, 1, 0));
}

test "Darwin process arguments exclude environment and reject truncation" {
    const data = "\x03\x00\x00\x00/usr/bin/test\x00\x00test\x00--flag\x00value\x00LANG=C\x00";
    try std.testing.expectEqualStrings("test\x00--flag\x00value", processArguments(data).?);
    try std.testing.expect(processArguments(data[0..30]) == null);
    try std.testing.expect(processArguments("\xff\xff\xff\xff") == null);
}
