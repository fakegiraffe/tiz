//! These tests compile on both hosts, but exercise the real Darwin APIs only
//! on macOS. Ship the test executable with cross-built development packages.
const std = @import("std");
const darwin = @import("darwin.zig");

test "macOS CPU statistics agree with the online core count" {
    if (!darwin.enabled) return error.SkipZigTest;
    const cpu = @import("cpu.zig");
    var sampler = cpu.Sampler.init(std.testing.allocator);
    defer sampler.deinit();
    const sample = try sampler.update(std.testing.io);
    const cores = darwin.sysctlValue(u32, "hw.logicalcpu") orelse return error.CpuStatisticsUnavailable;
    try std.testing.expectEqual(@as(usize, cores), sample.per_core.len);
    const next = try sampler.update(std.testing.io);
    try std.testing.expect(std.math.isFinite(next.total) and next.total >= 0 and next.total <= 1);
    for (next.per_core) |value| try std.testing.expect(std.math.isFinite(value) and value >= 0 and value <= 1);
    try std.testing.expect(darwin.uptimeSeconds() != null);
}

test "macOS M1 CPU collector exposes a measured frequency range for the inlay" {
    if (!darwin.enabled) return error.SkipZigTest;
    var buffer: [128]u8 = undefined;
    const model = darwin.sysctlText("machdep.cpu.brand_string", &buffer) orelse return error.CpuModelUnavailable;
    if (!std.mem.eql(u8, model, "Apple M1") and !std.mem.startsWith(u8, model, "Apple M1 ")) return error.SkipZigTest;
    const cpu = @import("cpu.zig");
    var sampler = cpu.Sampler.init(std.testing.allocator);
    defer sampler.deinit();
    for (0..16) |_| {
        const sample = try sampler.update(std.testing.io);
        if (sample.frequency) |range| {
            try std.testing.expect(std.math.isFinite(range.min_mhz) and std.math.isFinite(range.max_mhz));
            try std.testing.expect(range.min_mhz >= 0 and range.max_mhz >= range.min_mhz and range.max_mhz <= 10_000);
            if (range.max_mhz > 0) {
                try std.testing.expect(range.min_mhz >= 100);
                return;
            }
        }
        try std.Io.sleep(std.testing.io, .fromMilliseconds(250), .awake);
    }
    return error.CpuFrequencyNotAdvancing;
}

test "macOS RAM statistics conserve physical memory and expose page activity" {
    if (!darwin.enabled) return error.SkipZigTest;
    const memory = @import("memory.zig");
    var sampler: memory.Sampler = .{};
    const stats = sampler.update(std.testing.io, 0, true) orelse return error.MemoryStatisticsUnavailable;
    try std.testing.expectEqual(darwin.sysctlValue(u64, "hw.memsize").?, stats.total);
    try std.testing.expectEqual(stats.total, stats.used + stats.available);
    try std.testing.expect(stats.compressed <= stats.used);
    try std.testing.expectEqual(stats.swap_total, stats.swap_used + stats.swap_free);
    try std.testing.expect(sampler.activity() != null);
}

test "macOS process collector finds its own PID with resident memory" {
    if (!darwin.enabled) return error.SkipZigTest;
    const process = @import("process.zig");
    var sampler = try process.Sampler.init(std.testing.allocator, std.testing.io);
    defer sampler.deinit();
    const sample = try sampler.update(std.testing.io, 0, 0, 1, true, .pid);
    const own_pid: u32 = @intCast(darwin.c.getpid());
    for (sample.entries) |entry| {
        if (entry.pid != own_pid) continue;
        try std.testing.expect(entry.rss_bytes > 0);
        try std.testing.expect(entry.name.len > 0);
        try std.testing.expect(std.math.isFinite(entry.cpu_average));
        return;
    }
    return error.OwnProcessMissing;
}

test "macOS mounted root filesystem has consistent capacity" {
    if (!darwin.enabled) return error.SkipZigTest;
    const config = @import("config.zig");
    const disk = @import("disk.zig");
    var settings: config.Config = .{};
    var sampler: disk.Sampler = .{};
    defer sampler.deinit();
    const sample = sampler.update(std.testing.io, 0, settings.configuredDiskMounts());
    try std.testing.expectEqual(@as(u8, 1), sample.count);
    const root = sample.entries[0];
    try std.testing.expectEqualStrings("/", root.mount());
    try std.testing.expect(root.total > 0);
    try std.testing.expectEqual(root.total, root.used + root.free);
}

test "macOS root disk activity has native counters and a throughput history" {
    if (!darwin.enabled) return error.SkipZigTest;
    const config = @import("config.zig");
    const disk = @import("disk.zig");
    const settings: config.Config = .{};
    var sampler: disk.Sampler = .{};
    defer sampler.deinit();
    const first = sampler.update(std.testing.io, 0, settings.configuredDiskMounts());
    try std.testing.expectEqual(@as(u8, 1), first.count);
    try std.testing.expect(first.entries[0].io_available);
    try std.testing.expectEqual(disk.IoMetric.throughput, first.entries[0].io_metric);
    try std.testing.expectEqual(@as(usize, 1024), first.entries[0].io_history.len);
    const next = sampler.update(std.testing.io, std.time.ns_per_s, settings.configuredDiskMounts());
    try std.testing.expect(next.entries[0].io_available);
    const rate = next.entries[0].io_bytes_per_second orelse return error.DiskRateUnavailable;
    try std.testing.expect(std.math.isFinite(rate) and rate >= 0);
    try std.testing.expectEqual(@as(usize, 2), next.entries[0].io_history_head);
}

test "macOS network exposes 64-bit interface counters" {
    if (!darwin.enabled) return error.SkipZigTest;
    const c = darwin.c;
    const network = @import("network.zig");
    var addresses: [*c]c.struct_ifaddrs = null;
    if (c.getifaddrs(&addresses) != 0) return error.NetworkStatisticsUnavailable;
    defer c.freeifaddrs(addresses);
    var address = addresses;
    while (address != null) : (address = address.*.ifa_next) {
        if (address.*.ifa_addr == null or address.*.ifa_addr.*.sa_family != c.AF_LINK) continue;
        const name = std.mem.span(address.*.ifa_name);
        if (name.len > 15) continue;
        var sampler: network.Sampler = .{};
        const sample = sampler.update(std.testing.io, 0, name);
        try std.testing.expect(sample.available);
        try std.testing.expectEqualStrings(name, sample.interface);
        return;
    }
    return error.NoNetworkInterfaces;
}

test "macOS internal battery has a valid capacity when present" {
    if (!darwin.enabled) return error.SkipZigTest;
    const battery = @import("battery.zig");
    var sensor = battery.Sensor.discover(std.testing.io) orelse return error.SkipZigTest;
    defer sensor.deinit();
    const reading = sensor.read(std.testing.io) orelse return error.BatteryUnavailable;
    try std.testing.expect(reading.percent <= 100);
}

test "macOS Apple GPU exposes utilization without a privileged helper" {
    if (!darwin.enabled or @import("builtin").cpu.arch != .aarch64) return error.SkipZigTest;
    const gpu = @import("gpu.zig");
    var sampler = gpu.Sampler.discover(std.testing.io) orelse return error.AppleGpuCountersUnavailable;
    defer sampler.deinit(std.testing.io);
    try std.testing.expectEqual(gpu.Kind.apple_silicon, sampler.kind());
    const stats = sampler.update(std.testing.io) orelse return error.AppleGpuSampleUnavailable;
    try std.testing.expect(std.math.isFinite(stats.usage) and stats.usage >= 0 and stats.usage <= 1);
    try std.testing.expect(stats.memory_total != null and stats.memory_total.? > 0);
}

test "macOS CPU temperature is readable in Celsius" {
    if (!darwin.enabled) return error.SkipZigTest;
    const temperature = @import("temperature.zig");
    var sensor = temperature.Sensor.discover(std.testing.io) orelse return error.CpuTemperatureUnavailable;
    defer sensor.deinit();
    const value = sensor.read(std.testing.io) orelse return error.CpuTemperatureUnavailable;
    try std.testing.expect(std.math.isFinite(value) and value > 0 and value < 150);
}

test "macOS CPU power has an advancing CPU-specific source" {
    if (!darwin.enabled) return error.SkipZigTest;
    const power = @import("power.zig");
    var sensor = power.Sensor.discover(std.testing.io) orelse return error.CpuPowerSourceUnavailable;
    defer sensor.deinit();
    for (0..32) |_| {
        if (sensor.read(std.testing.io)) |watts| {
            try std.testing.expect(std.math.isFinite(watts) and watts > 0 and watts < 5000);
            return;
        }
        try std.Io.sleep(std.testing.io, .fromMilliseconds(250), .awake);
    }
    return error.CpuPowerNotAdvancing;
}

test "macOS Apple GPU exposes measured clock and GPU-only watts" {
    if (!darwin.enabled or @import("builtin").cpu.arch != .aarch64) return error.SkipZigTest;
    const gpu = @import("gpu.zig");
    var sampler = gpu.Sampler.discover(std.testing.io) orelse return error.AppleGpuCountersUnavailable;
    defer sampler.deinit(std.testing.io);
    var saw_clock = false;
    var saw_power = false;
    for (0..32) |_| {
        if (sampler.update(std.testing.io)) |stats| {
            if (stats.graphics_clock_mhz) |mhz| {
                try std.testing.expect(mhz <= 10_000);
                saw_clock = true;
            }
            if (stats.power_watts) |watts| {
                try std.testing.expect(std.math.isFinite(watts) and watts >= 0 and watts < 5000);
                saw_power = true;
            }
            if (stats.temperature_celsius) |value| try std.testing.expect(std.math.isFinite(value) and value > 0 and value < 150);
            if (saw_clock and saw_power) return;
        }
        try std.Io.sleep(std.testing.io, .fromMilliseconds(250), .awake);
    }
    return if (!saw_clock) error.GpuFrequencyUnavailable else error.GpuPowerNotAdvancing;
}

test "macOS pressure reads CPU activity memory state and independent root I/O" {
    if (!darwin.enabled) return error.SkipZigTest;
    const pressure = @import("pressure.zig");
    var sampler: pressure.Sampler = .{};
    defer sampler.deinit();
    const sample = sampler.update(std.testing.io, 0);
    try std.testing.expectEqual(pressure.Kind.macos, sample.kind);
    try std.testing.expect(sample.memory.available and sample.memory.native_level != null);
    try std.testing.expect(sample.cpu.native_level != null);
    try std.testing.expect(!sample.cpu.available and !sample.io.available);
    try std.testing.expectEqual(@as(usize, pressure.history_len), sample.memory.history.len);
    try std.testing.expectEqual(@as(usize, 1), sample.memory.history_head);
    try std.Io.sleep(std.testing.io, .fromMilliseconds(250), .awake);
    const next = sampler.update(std.testing.io, std.time.ns_per_s);
    try std.testing.expect(next.cpu.available and next.cpu.metric == .cpu_activity);
    try std.testing.expect(next.cpu.current >= 0 and next.cpu.current <= 1);
    try std.testing.expect(next.io.available and next.io.bytes_per_second != null);
    try std.testing.expect(next.io.metric == .disk_activity or next.io.metric == .volume_activity);
    sampler.resetIntervals();
    const reset = sampler.update(std.testing.io, 2 * std.time.ns_per_s);
    try std.testing.expectEqual(@as(usize, 1), reset.memory.history_head);
    try std.testing.expect(!reset.cpu.available and !reset.io.available);
}
