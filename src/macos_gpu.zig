//! Apple GPU telemetry from IOAccelerator's driver counters. Read directly
//! through IOKit; no commands, privileged helper, or external library.
const std = @import("std");
const builtin = @import("builtin");
const darwin = @import("darwin.zig");
const core = @import("macos_iokit.zig");
const gpu = @import("gpu.zig");
const Frequency = @import("macos_gpu_frequency.zig").Sampler;
const Power = @import("macos_power.zig").Sampler;
const Temperature = @import("macos_temperature.zig").Sampler;
const Ref = core.Ref;

pub const Sampler = struct {
    foundation: core.Foundation,
    library: std.DynLib,
    matching: *const fn ([*:0]const u8) callconv(.c) Ref,
    services: *const fn (u32, Ref, *u32) callconv(.c) c_int,
    next: *const fn (u32) callconv(.c) u32,
    release: *const fn (u32) callconv(.c) c_int,
    property: *const fn (u32, Ref, Ref, u32) callconv(.c) Ref,
    service: u32 = 0,
    performance_key: Ref = null,
    utilization_key: Ref = null,
    allocation_key: Ref = null,
    name_bytes: [128]u8 = @splat(0),
    name_len: usize = 0,
    system_memory: ?u64 = null,
    frequency: ?Frequency = null,
    power: ?Power = null,
    temperature: ?Temperature = null,

    pub fn discover() ?Sampler {
        if (!darwin.enabled or builtin.cpu.arch != .aarch64) return null;
        return init() catch null;
    }

    fn init() !Sampler {
        var foundation = try core.Foundation.init();
        errdefer foundation.library.close();
        var library = try std.DynLib.open("/System/Library/Frameworks/IOKit.framework/IOKit");
        errdefer library.close();
        var result: Sampler = .{
            .foundation = foundation,
            .library = library,
            .matching = try symbol(&library, @FieldType(Sampler, "matching"), "IOServiceMatching"),
            .services = try symbol(&library, @FieldType(Sampler, "services"), "IOServiceGetMatchingServices"),
            .next = try symbol(&library, @FieldType(Sampler, "next"), "IOIteratorNext"),
            .release = try symbol(&library, @FieldType(Sampler, "release"), "IOObjectRelease"),
            .property = try symbol(&library, @FieldType(Sampler, "property"), "IORegistryEntryCreateCFProperty"),
        };
        errdefer result.releaseResources();
        result.performance_key = foundation.string(null, "PerformanceStatistics", 0x08000100) orelse return error.GpuPropertyUnavailable;
        result.utilization_key = foundation.string(null, "Device Utilization %", 0x08000100) orelse return error.GpuPropertyUnavailable;
        result.allocation_key = foundation.string(null, "Alloc system memory", 0x08000100) orelse return error.GpuPropertyUnavailable;

        // Matching a superclass includes its concrete AGX driver subclasses.
        // Keep a fallback for OS versions exposing only the AGX class match.
        for ([_][:0]const u8{ "IOAccelerator", "AGXAccelerator" }) |class| {
            const matching = result.matching(class) orelse continue;
            var iterator: u32 = 0;
            // IOServiceGetMatchingServices consumes the matching dictionary.
            if (result.services(0, matching, &iterator) != 0) continue;
            defer _ = result.release(iterator);
            while (true) {
                const service = result.next(iterator);
                if (service == 0) break;
                result.service = service;
                if (result.counters() != null) break;
                _ = result.release(service);
                result.service = 0;
            }
            if (result.service != 0) break;
        }
        if (result.service == 0) return error.AppleGpuCountersUnavailable;

        var model_buffer: [96]u8 = undefined;
        const model = darwin.sysctlText("machdep.cpu.brand_string", &model_buffer) orelse "Apple Silicon";
        const model_name = try std.fmt.bufPrint(&result.name_bytes, "{s} GPU", .{model});
        result.name_len = model_name.len;
        result.system_memory = darwin.sysctlValue(u64, "hw.memsize");
        // Optional telemetry never gates the working utilization collector.
        result.frequency = Frequency.init() catch null;
        result.power = Power.initFor(.gpu) catch null;
        result.temperature = Temperature.initGpu() catch null;
        return result;
    }

    fn releaseResources(self: *Sampler) void {
        if (self.frequency) |*sampler| sampler.deinit();
        if (self.power) |*sampler| sampler.deinit();
        if (self.temperature) |*sampler| sampler.deinit();
        if (self.service != 0) _ = self.release(self.service);
        if (self.performance_key) |key| self.foundation.release(key);
        if (self.utilization_key) |key| self.foundation.release(key);
        if (self.allocation_key) |key| self.foundation.release(key);
    }

    pub fn deinit(self: *Sampler) void {
        self.releaseResources();
        self.library.close();
        self.foundation.library.close();
    }

    pub fn name(self: *const Sampler) []const u8 {
        return self.name_bytes[0..self.name_len];
    }

    pub fn update(self: *Sampler, io: std.Io) ?gpu.Stats {
        var stats = self.counters() orelse return null;
        if (self.frequency) |*sampler| stats.graphics_clock_mhz = sampler.read();
        if (self.power) |*sampler| stats.power_watts = sampler.read(io);
        if (self.temperature) |*sampler| stats.temperature_celsius = sampler.read();
        return stats;
    }

    fn counters(self: *const Sampler) ?gpu.Stats {
        const statistics = self.property(self.service, self.performance_key, null, 0) orelse return null;
        defer self.foundation.release(statistics);
        if (self.foundation.type_id(statistics) != self.foundation.dictionary_type()) return null;
        const usage = utilization(self.foundation.numberValue(self.foundation.dictionary_get(statistics, self.utilization_key))) orelse return null;
        const allocated = self.foundation.numberValue(self.foundation.dictionary_get(statistics, self.allocation_key));
        return .{
            .usage = usage,
            .memory_total = self.system_memory,
            .memory_used = if (allocated) |bytes| if (bytes >= 0) @intCast(bytes) else null else null,
        };
    }
};

fn symbol(library: *std.DynLib, comptime T: type, name: [:0]const u8) !T {
    return library.lookup(T, name) orelse error.GpuFrameworkSymbolUnavailable;
}

fn utilization(percent: ?i64) ?f32 {
    const value = percent orelse return null;
    if (value < 0 or value > 100) return null;
    return @as(f32, @floatFromInt(value)) / 100;
}

test "Apple GPU utilization preserves idle and rejects unavailable driver counters" {
    try std.testing.expectEqual(@as(?f32, 0), utilization(0));
    try std.testing.expectApproxEqAbs(@as(f32, 0.37), utilization(37).?, 0.0001);
    try std.testing.expectEqual(@as(?f32, 1), utilization(100));
    try std.testing.expect(utilization(null) == null);
    try std.testing.expect(utilization(-1) == null);
    try std.testing.expect(utilization(101) == null);
}
