//! CPU/GPU die temperatures, preferring Apple HID thermal services with a
//! read-only SMC fallback. All readings are Celsius; rendering owns conversion.
const std = @import("std");
const core = @import("macos_iokit.zig");
const Ref = core.Ref;

pub const Sampler = union(enum) {
    hid: Hid,
    smc: @import("macos_smc.zig").Sampler,

    pub fn init() !Sampler {
        if (Hid.init(false)) |sampler| return .{ .hid = sampler } else |_| {}
        return .{ .smc = try @import("macos_smc.zig").Sampler.init() };
    }

    pub fn initGpu() !Sampler {
        if (Hid.init(true)) |sampler| return .{ .hid = sampler } else |_| {}
        return .{ .smc = try @import("macos_smc.zig").Sampler.initGpu() };
    }

    pub fn deinit(self: *Sampler) void {
        switch (self.*) {
            .hid => |*sampler| sampler.deinit(),
            .smc => |*sampler| sampler.deinit(),
        }
    }

    pub fn read(self: *const Sampler) ?f32 {
        return switch (self.*) {
            .hid => |*sampler| sampler.read(),
            .smc => |*sampler| sampler.read(),
        };
    }
};

const Hid = struct {
    foundation: core.Foundation,
    library: std.DynLib,
    client: Ref = null,
    matching: Ref = null,
    services: Ref = null,
    indices: [128]c_long = undefined,
    count: usize = 0,
    event: *const fn (Ref, i64, i32, i64) callconv(.c) Ref,
    value: *const fn (Ref, i32) callconv(.c) f64,

    fn init(gpu: bool) !Hid {
        var foundation = try core.Foundation.init();
        errdefer foundation.library.close();
        var library = try std.DynLib.open("/System/Library/Frameworks/IOKit.framework/IOKit");
        errdefer library.close();
        const create = try symbol(&library, *const fn (Ref) callconv(.c) Ref, "IOHIDEventSystemClientCreate");
        const set_matching = try symbol(&library, *const fn (Ref, Ref) callconv(.c) void, "IOHIDEventSystemClientSetMatching");
        const copy_services = try symbol(&library, *const fn (Ref) callconv(.c) Ref, "IOHIDEventSystemClientCopyServices");
        const copy_property = try symbol(&library, *const fn (Ref, Ref) callconv(.c) Ref, "IOHIDServiceClientCopyProperty");
        const number = try symbol(&foundation.library, *const fn (Ref, c_int, *const i32) callconv(.c) Ref, "CFNumberCreate");
        const dictionary = try symbol(&foundation.library, *const fn (Ref, [*]const Ref, [*]const Ref, c_long, Ref, Ref) callconv(.c) Ref, "CFDictionaryCreate");
        const key_callbacks = try symbol(&foundation.library, *const anyopaque, "kCFTypeDictionaryKeyCallBacks");
        const value_callbacks = try symbol(&foundation.library, *const anyopaque, "kCFTypeDictionaryValueCallBacks");
        var result: Hid = .{
            .foundation = foundation,
            .library = library,
            .event = try symbol(&library, @FieldType(Hid, "event"), "IOHIDServiceClientCopyEvent"),
            .value = try symbol(&library, @FieldType(Hid, "value"), "IOHIDEventGetFloatValue"),
        };
        errdefer result.releaseResources();
        const page_key = foundation.string(null, "PrimaryUsagePage", 0x08000100) orelse return error.ThermalSensorUnavailable;
        defer foundation.release(page_key);
        const usage_key = foundation.string(null, "PrimaryUsage", 0x08000100) orelse return error.ThermalSensorUnavailable;
        defer foundation.release(usage_key);
        const page: i32 = 0xff00;
        const usage: i32 = 5;
        const page_value = number(null, 3, &page) orelse return error.ThermalSensorUnavailable;
        defer foundation.release(page_value);
        const usage_value = number(null, 3, &usage) orelse return error.ThermalSensorUnavailable;
        defer foundation.release(usage_value);
        const keys = [_]Ref{ page_key, usage_key };
        const values = [_]Ref{ page_value, usage_value };
        result.matching = dictionary(null, &keys, &values, 2, key_callbacks, value_callbacks) orelse return error.ThermalSensorUnavailable;
        result.client = create(null) orelse return error.ThermalSensorUnavailable;
        set_matching(result.client, result.matching);
        result.services = copy_services(result.client) orelse return error.ThermalSensorUnavailable;
        if (foundation.type_id(result.services) != foundation.array_type()) return error.ThermalSensorUnavailable;
        const product_key = foundation.string(null, "Product", 0x08000100) orelse return error.ThermalSensorUnavailable;
        defer foundation.release(product_key);
        var index: c_long = 0;
        while (index < foundation.array_count(result.services)) : (index += 1) {
            const service = foundation.array_get(result.services, index) orelse continue;
            const product = copy_property(service, product_key) orelse continue;
            defer foundation.release(product);
            var buffer: [256]u8 = undefined;
            const name = foundation.text(product, &buffer) orelse continue;
            if (!(if (gpu) isGpuSensor(name) else isCpuSensor(name))) continue;
            if (result.count == result.indices.len) return error.TooManyTemperatureSensors;
            result.indices[result.count] = index;
            result.count += 1;
        }
        if (result.count == 0 or result.read() == null) return error.ThermalSensorUnavailable;
        return result;
    }

    fn releaseResources(self: *Hid) void {
        if (self.services) |services| self.foundation.release(services);
        if (self.client) |client| self.foundation.release(client);
        if (self.matching) |matching| self.foundation.release(matching);
    }

    fn deinit(self: *Hid) void {
        self.releaseResources();
        self.library.close();
        self.foundation.library.close();
    }

    fn read(self: *const Hid) ?f32 {
        var hottest: ?f32 = null;
        for (self.indices[0..self.count]) |index| {
            const service = self.foundation.array_get(self.services, index) orelse continue;
            const event = self.event(service, 15, 0, 0) orelse continue;
            defer self.foundation.release(event);
            const value = self.value(event, 15 << 16);
            if (!std.math.isFinite(value) or value <= 0 or value >= 150) continue;
            const celsius: f32 = @floatCast(value);
            hottest = @max(hottest orelse celsius, celsius);
        }
        return hottest;
    }
};

fn symbol(library: *std.DynLib, comptime T: type, name: [:0]const u8) !T {
    return library.lookup(T, name) orelse error.ThermalSymbolUnavailable;
}

fn isCpuSensor(name: []const u8) bool {
    return std.mem.indexOf(u8, name, "eACC MTR Temp Sensor") != null or
        std.mem.indexOf(u8, name, "pACC MTR Temp Sensor") != null or
        std.mem.startsWith(u8, name, "CPU Die");
}

fn isGpuSensor(name: []const u8) bool {
    return std.mem.indexOf(u8, name, "GPU MTR Temp Sensor") != null or
        std.mem.startsWith(u8, name, "GPU Die");
}

test "Apple GPU sensor selection excludes CPU and battery sensors" {
    try std.testing.expect(isGpuSensor("GPU MTR Temp Sensor0"));
    try std.testing.expect(isGpuSensor("die1 GPU MTR Temp Sensor3"));
    try std.testing.expect(!isGpuSensor("pACC MTR Temp Sensor0"));
    try std.testing.expect(!isGpuSensor("gas gauge battery"));
}

test "Apple CPU sensor selection excludes battery GPU and enclosure sensors" {
    try std.testing.expect(isCpuSensor("eACC MTR Temp Sensor0"));
    try std.testing.expect(isCpuSensor("die1 pACC MTR Temp Sensor3"));
    for ([_][]const u8{ "GPU MTR Temp Sensor0", "gas gauge battery", "NAND CH0 temp", "PMU tdev7" }) |name|
        try std.testing.expect(!isCpuSensor(name));
}
