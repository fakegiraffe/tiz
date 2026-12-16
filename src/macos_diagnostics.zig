//! Plain-text device probe: runs before config/terminal setup, without helpers.
const std = @import("std");
const darwin = @import("darwin.zig");
const power = @import("macos_power.zig");
const frequency = @import("macos_gpu_frequency.zig");
const cpu_frequency = @import("macos_cpu_frequency.zig");
const temperature = @import("macos_temperature.zig");
const pressure = @import("macos_pressure.zig");

pub fn run(init: std.process.Init) !void {
    var buffer: [4096]u8 = undefined;
    var file = std.Io.File.stdout().writer(init.io, &buffer);
    const writer = &file.interface;
    try writer.writeAll("tiz Apple Silicon sensor diagnostics\n");
    for ([_][:0]const u8{ "hw.model", "machdep.cpu.brand_string", "kern.osproductversion", "kern.osversion" }) |key| {
        var value_buffer: [128]u8 = undefined;
        try writer.print("{s}: {s}\n", .{ key, darwin.sysctlText(key, &value_buffer) orelse "unavailable" });
    }
    var cpu = power.Sampler.inspect(.cpu, true);
    defer cpu.deinit();
    var gpu = power.Sampler.inspect(.gpu, true);
    defer gpu.deinit();
    try cpu.describe(writer);
    try gpu.describe(writer);
    var clock: ?frequency.Sampler = frequency.Sampler.init() catch |err| blk: {
        try writer.print("GPU frequency: {s}\n", .{@errorName(err)});
        break :blk null;
    };
    defer if (clock) |*sensor| sensor.deinit();
    if (clock) |*sensor| try sensor.describe(writer);
    var cpu_clock: ?cpu_frequency.Sampler = cpu_frequency.Sampler.init() catch |err| blk: {
        try writer.print("CPU frequency: {s}\n", .{@errorName(err)});
        try cpu_frequency.diagnose(writer);
        break :blk null;
    };
    defer if (cpu_clock) |*sensor| sensor.deinit();
    if (cpu_clock) |*sensor| try sensor.describe(writer);
    var thermal: ?temperature.Sampler = temperature.Sampler.initGpu() catch |err| blk: {
        try writer.print("GPU temperature: {s}\n", .{@errorName(err)});
        break :blk null;
    };
    defer if (thermal) |*sensor| sensor.deinit();
    var native_pressure: pressure.Sampler = .{};
    defer native_pressure.deinit();
    _ = native_pressure.update(std.Io.Clock.awake.now(init.io).nanoseconds);
    try native_pressure.describe(writer);
    try writer.writeAll("Sampling for 10 seconds; null means unavailable or awaiting energy publication.\n");
    try writer.flush();
    const started = std.Io.Clock.awake.now(init.io).nanoseconds;
    for (0..10) |index| {
        try std.Io.sleep(init.io, .fromMilliseconds(1000), .awake);
        const cpu_watts = cpu.read(init.io);
        const gpu_watts = gpu.read(init.io);
        const mhz = if (clock) |*sensor| sensor.read() else null;
        const cpu_mhz = if (cpu_clock) |*sensor| sensor.read() else null;
        const celsius = if (thermal) |*sensor| sensor.read() else null;
        const elapsed = std.Io.Clock.awake.now(init.io).nanoseconds - started;
        try writer.print("sample {d}, elapsed_ms={d}: CPU W={any}, GPU W={any}, Gfx MHz={any}, GPU C={any}\n", .{ index + 1, @divTrunc(elapsed, std.time.ns_per_ms), cpu_watts, gpu_watts, mhz, celsius });
        try writer.print("  CPU frequency range MHz={any}\n", .{cpu_mhz});
        if (cpu_clock) |*sensor| try sensor.describeReadings(writer);
        try cpu.describeDeltas(writer);
        try gpu.describeDeltas(writer);
        const activity = native_pressure.update(std.Io.Clock.awake.now(init.io).nanoseconds);
        try native_pressure.describe(writer);
        try writer.print("  CPU activity={any}, I/O B/s={any}, I/O scale B/s={any}\n", .{ if (activity.cpu.available) activity.cpu.current else null, activity.io.bytes_per_second, activity.io.scale_bytes_per_second });
        try writer.flush();
    }
}
