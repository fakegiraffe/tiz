//! Shared CoreFoundation bindings and the public IOPowerSources collector.
//! Runtime framework loading avoids a build-time framework SDK.
const std = @import("std");
const battery = @import("battery.zig");
pub const Ref = ?*const anyopaque;
const utf8: u32 = 0x08000100;

pub const Foundation = struct {
    library: std.DynLib,
    release: *const fn (Ref) callconv(.c) void,
    string: *const fn (Ref, [*:0]const u8, u32) callconv(.c) Ref,
    get_string: *const fn (Ref, [*]u8, c_long, u32) callconv(.c) u8,
    dictionary_get: *const fn (Ref, Ref) callconv(.c) Ref,
    array_count: *const fn (Ref) callconv(.c) c_long,
    array_get: *const fn (Ref, c_long) callconv(.c) Ref,
    number_get: *const fn (Ref, c_int, *i64) callconv(.c) u8,
    boolean_get: *const fn (Ref) callconv(.c) u8,
    type_id: *const fn (Ref) callconv(.c) c_ulong,
    number_type: *const fn () callconv(.c) c_ulong,
    boolean_type: *const fn () callconv(.c) c_ulong,
    string_type: *const fn () callconv(.c) c_ulong,
    dictionary_type: *const fn () callconv(.c) c_ulong,
    array_type: *const fn () callconv(.c) c_ulong,

    pub fn init() !Foundation {
        var lib = try std.DynLib.open("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation");
        errdefer lib.close();
        return .{
            .release = try symbol(&lib, @FieldType(Foundation, "release"), "CFRelease"),
            .string = try symbol(&lib, @FieldType(Foundation, "string"), "CFStringCreateWithCString"),
            .get_string = try symbol(&lib, @FieldType(Foundation, "get_string"), "CFStringGetCString"),
            .dictionary_get = try symbol(&lib, @FieldType(Foundation, "dictionary_get"), "CFDictionaryGetValue"),
            .array_count = try symbol(&lib, @FieldType(Foundation, "array_count"), "CFArrayGetCount"),
            .array_get = try symbol(&lib, @FieldType(Foundation, "array_get"), "CFArrayGetValueAtIndex"),
            .number_get = try symbol(&lib, @FieldType(Foundation, "number_get"), "CFNumberGetValue"),
            .boolean_get = try symbol(&lib, @FieldType(Foundation, "boolean_get"), "CFBooleanGetValue"),
            .type_id = try symbol(&lib, @FieldType(Foundation, "type_id"), "CFGetTypeID"),
            .number_type = try symbol(&lib, @FieldType(Foundation, "number_type"), "CFNumberGetTypeID"),
            .boolean_type = try symbol(&lib, @FieldType(Foundation, "boolean_type"), "CFBooleanGetTypeID"),
            .string_type = try symbol(&lib, @FieldType(Foundation, "string_type"), "CFStringGetTypeID"),
            .dictionary_type = try symbol(&lib, @FieldType(Foundation, "dictionary_type"), "CFDictionaryGetTypeID"),
            .array_type = try symbol(&lib, @FieldType(Foundation, "array_type"), "CFArrayGetTypeID"),
            .library = lib,
        };
    }

    pub fn value(self: *const Foundation, dictionary: Ref, key: [:0]const u8) Ref {
        const string = self.string(null, key, utf8) orelse return null;
        defer self.release(string);
        return self.dictionary_get(dictionary, string);
    }

    pub fn number(self: *const Foundation, dictionary: Ref, key: [:0]const u8) ?i64 {
        const raw = self.value(dictionary, key) orelse return null;
        return self.numberValue(raw);
    }

    pub fn numberValue(self: *const Foundation, raw: Ref) ?i64 {
        if (raw == null) return null;
        if (self.type_id(raw) != self.number_type()) return null;
        var result: i64 = 0;
        // kCFNumberSInt64Type = 4.
        return if (self.number_get(raw, 4, &result) != 0) result else null;
    }

    pub fn text(self: *const Foundation, raw: Ref, buffer: []u8) ?[]const u8 {
        if (raw == null or self.type_id(raw) != self.string_type()) return null;
        if (self.get_string(raw, buffer.ptr, @intCast(buffer.len), utf8) == 0) return null;
        return std.mem.sliceTo(buffer, 0);
    }

    fn boolean(self: *const Foundation, dictionary: Ref, key: [:0]const u8) ?bool {
        const raw = self.value(dictionary, key) orelse return null;
        if (self.type_id(raw) != self.boolean_type()) return null;
        return self.boolean_get(raw) != 0;
    }

    fn equals(self: *const Foundation, dictionary: Ref, key: [:0]const u8, expected: []const u8) bool {
        const raw = self.value(dictionary, key) orelse return false;
        if (self.type_id(raw) != self.string_type()) return false;
        var buffer: [128]u8 = undefined;
        if (self.get_string(raw, &buffer, buffer.len, utf8) == 0) return false;
        return std.mem.eql(u8, std.mem.sliceTo(&buffer, 0), expected);
    }
};

fn symbol(library: *std.DynLib, comptime T: type, name: [:0]const u8) !T {
    return library.lookup(T, name) orelse error.FrameworkSymbolUnavailable;
}

pub const Battery = struct {
    foundation: Foundation,
    library: std.DynLib,
    copy_info: *const fn () callconv(.c) Ref,
    copy_sources: *const fn (Ref) callconv(.c) Ref,
    description: *const fn (Ref, Ref) callconv(.c) Ref,

    pub fn discover(_: std.Io) ?Battery {
        return init() catch null;
    }

    fn init() !Battery {
        var foundation = try Foundation.init();
        errdefer foundation.library.close();
        var lib = try std.DynLib.open("/System/Library/Frameworks/IOKit.framework/IOKit");
        errdefer lib.close();
        const result: Battery = .{
            .foundation = foundation,
            .library = lib,
            .copy_info = try symbol(&lib, @FieldType(Battery, "copy_info"), "IOPSCopyPowerSourcesInfo"),
            .copy_sources = try symbol(&lib, @FieldType(Battery, "copy_sources"), "IOPSCopyPowerSourcesList"),
            .description = try symbol(&lib, @FieldType(Battery, "description"), "IOPSGetPowerSourceDescription"),
        };
        if (result.readInternal() == null) return error.SystemBatteryUnavailable;
        return result;
    }

    pub fn deinit(self: *Battery) void {
        self.library.close();
        self.foundation.library.close();
    }

    pub fn read(self: *const Battery, _: std.Io) ?battery.Reading {
        return self.readInternal();
    }

    fn readInternal(self: *const Battery) ?battery.Reading {
        const cf = &self.foundation;
        const info = self.copy_info() orelse return null;
        defer cf.release(info);
        const sources = self.copy_sources(info) orelse return null;
        defer cf.release(sources);
        const count = cf.array_count(sources);
        var index: c_long = 0;
        while (index < count) : (index += 1) {
            const source = cf.array_get(sources, index) orelse continue;
            const description = self.description(info, source) orelse continue;
            if (!cf.equals(description, "Type", "InternalBattery")) continue;
            if (cf.boolean(description, "Is Present") == false) continue;
            return batteryReading(
                cf.number(description, "Current Capacity") orelse return null,
                cf.number(description, "Max Capacity") orelse return null,
                cf.boolean(description, "Is Charging") orelse false,
                cf.equals(description, "Power Source State", "AC Power"),
                cf.number(description, "Time to Empty"),
            );
        }
        return null;
    }
};

pub fn batteryReading(current: i64, maximum: i64, charging: bool, ac: bool, minutes: ?i64) ?battery.Reading {
    if (maximum <= 0 or current < 0) return null;
    const percent: u8 = @intFromFloat(@round(@min(@as(f64, 100), @as(f64, @floatFromInt(current)) / @as(f64, @floatFromInt(maximum)) * 100)));
    const status: battery.Status = if (charging) .charging else if (ac and percent == 100) .full else if (ac) .not_charging else .discharging;
    return .{
        .percent = percent,
        .status = status,
        .seconds_to_empty = if (status == .discharging and minutes != null and minutes.? > 0)
            std.math.mul(u64, @intCast(minutes.?), 60) catch null
        else
            null,
    };
}

test "macOS battery distinguishes AC, charging, and unknown time" {
    try std.testing.expectEqual(battery.Status.charging, batteryReading(50, 100, true, true, 10).?.status);
    try std.testing.expectEqual(battery.Status.not_charging, batteryReading(80, 100, false, true, null).?.status);
    try std.testing.expectEqual(battery.Status.full, batteryReading(100, 100, false, true, null).?.status);
    try std.testing.expectEqual(@as(?u64, 600), batteryReading(20, 100, false, false, 10).?.seconds_to_empty);
    try std.testing.expectEqual(@as(?u64, null), batteryReading(20, 100, false, false, -1).?.seconds_to_empty);
    try std.testing.expect(batteryReading(20, 0, false, false, null) == null);
}
