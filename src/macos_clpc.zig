//! CPU energy reports hidden from macOS 27's normal IOReport enumeration.
//! Report IDs were identified from Apple's 27.0/27.0.1 CLPC drivers by macmon:
//! https://github.com/vladkens/macmon/blob/main/docs/clpc-discovery.md
//! Match the live driver bundle and registry ID, never a marketing chip name.
const std = @import("std");
const darwin = @import("darwin.zig");
const core = @import("macos_iokit.zig");
const report = @import("macos_ioreport.zig");
const Ref = core.Ref;
const channel_type: u64 = 1 | (2 << 16) | (1 << 32); // Simple, power category, one element
const nanojoule_unit: u64 = (3 << 56) | (118 << 32);

fn cpuReportID(bundle: []const u8, version: []const u8) ?u64 {
    if (!std.mem.eql(u8, version, "27.0") and !std.mem.eql(u8, version, "27.0.1")) return null;
    const key: u32 = if (std.mem.eql(u8, bundle, "com.apple.driver.AppleT8103CLPCv3"))
        0x2cdd_31f2 // M1
    else if (std.mem.eql(u8, bundle, "com.apple.driver.AppleT6000CLPCv3"))
        0x4747_9059 // M1 Pro/Max
    else
        return null;
    return (@as(u64, 16) << 32) | key;
}

/// Build exactly one CPU aggregate descriptor, using the verified running
/// driver's identity. The caller owns the returned mutable dictionary.
pub fn channels(cf: *core.Foundation) !Ref {
    var version_buffer: [32]u8 = undefined;
    const version = darwin.sysctlText("kern.osproductversion", &version_buffer) orelse return error.ClpcOSVersionUnavailable;
    if (!std.mem.eql(u8, version, "27.0") and !std.mem.eql(u8, version, "27.0.1")) return error.ClpcUnverifiedOSVersion;
    const builder = try Builder.init(cf);
    var library = try std.DynLib.open("/System/Library/Frameworks/IOKit.framework/IOKit");
    defer library.close();
    const matching = try report.symbol(&library, *const fn ([*:0]const u8) callconv(.c) Ref, "IOServiceMatching");
    const services = try report.symbol(&library, *const fn (u32, Ref, *u32) callconv(.c) c_int, "IOServiceGetMatchingServices");
    const next = try report.symbol(&library, *const fn (u32) callconv(.c) u32, "IOIteratorNext");
    const release = try report.symbol(&library, *const fn (u32) callconv(.c) c_int, "IOObjectRelease");
    const registry_id = try report.symbol(&library, *const fn (u32, *u64) callconv(.c) c_int, "IORegistryEntryGetRegistryEntryID");
    const property = try report.symbol(&library, *const fn (u32, Ref, Ref, u32) callconv(.c) Ref, "IORegistryEntryCreateCFProperty");
    const query = matching("AppleCLPC") orelse return error.ClpcDriverUnavailable;
    var iterator: u32 = 0;
    if (services(0, query, &iterator) != 0) return error.ClpcDriverUnavailable;
    defer _ = release(iterator);
    const bundle_key = try builder.string("CFBundleIdentifier");
    defer cf.release(bundle_key);
    var found_driver = false;
    while (true) {
        const device = next(iterator);
        if (device == 0) break;
        defer _ = release(device);
        found_driver = true;
        var driver: u64 = 0;
        if (registry_id(device, &driver) != 0 or driver == 0) continue;
        const bundle_value = property(device, bundle_key, null, 0) orelse continue;
        defer cf.release(bundle_value);
        var bundle_buffer: [128]u8 = undefined;
        const bundle = cf.text(bundle_value, &bundle_buffer) orelse continue;
        const id = cpuReportID(bundle, version) orelse continue;
        // Preserve IOReport's root metadata, replacing its channel list before
        // subscribing. Never subscribe to the full enumerated channel set.
        var report_library = try std.DynLib.open("/usr/lib/libIOReport.dylib");
        defer report_library.close();
        const copy_all = try report.symbol(&report_library, *const fn (u64, u64) callconv(.c) Ref, "IOReportCopyAllChannels");
        const mutable_copy = try report.symbol(&cf.library, *const fn (Ref, c_long, Ref) callconv(.c) Ref, "CFDictionaryCreateMutableCopy");
        const source = copy_all(0, 0) orelse return error.ClpcChannelTemplateUnavailable;
        defer cf.release(source);
        if (cf.type_id(source) != cf.dictionary_type()) return error.ClpcChannelTemplateUnavailable;
        const root = mutable_copy(null, 0, source) orelse return error.ClpcDescriptorAllocationFailed;
        errdefer cf.release(root);
        const array = try builder.array();
        defer cf.release(array);
        const descriptor = try builder.cpuDescriptor(driver, id);
        defer cf.release(descriptor);
        builder.append(array, descriptor);
        try builder.put(root, "IOReportChannels", array);
        return root;
    }
    return if (found_driver) error.ClpcUnverifiedDriver else error.ClpcDriverUnavailable;
}

const Builder = struct {
    cf: *const core.Foundation,
    dictionary_create: *const fn (Ref, c_long, Ref, Ref) callconv(.c) Ref,
    dictionary_set: *const fn (Ref, Ref, Ref) callconv(.c) void,
    array_create: *const fn (Ref, c_long, Ref) callconv(.c) Ref,
    append: *const fn (Ref, Ref) callconv(.c) void,
    number_create: *const fn (Ref, c_int, *const i64) callconv(.c) Ref,
    key_callbacks: Ref,
    value_callbacks: Ref,
    array_callbacks: Ref,

    fn init(cf: *core.Foundation) !Builder {
        return .{
            .cf = cf,
            .dictionary_create = try report.symbol(&cf.library, @FieldType(Builder, "dictionary_create"), "CFDictionaryCreateMutable"),
            .dictionary_set = try report.symbol(&cf.library, @FieldType(Builder, "dictionary_set"), "CFDictionarySetValue"),
            .array_create = try report.symbol(&cf.library, @FieldType(Builder, "array_create"), "CFArrayCreateMutable"),
            .append = try report.symbol(&cf.library, @FieldType(Builder, "append"), "CFArrayAppendValue"),
            .number_create = try report.symbol(&cf.library, @FieldType(Builder, "number_create"), "CFNumberCreate"),
            .key_callbacks = try report.symbol(&cf.library, *const anyopaque, "kCFTypeDictionaryKeyCallBacks"),
            .value_callbacks = try report.symbol(&cf.library, *const anyopaque, "kCFTypeDictionaryValueCallBacks"),
            .array_callbacks = try report.symbol(&cf.library, *const anyopaque, "kCFTypeArrayCallBacks"),
        };
    }

    fn string(self: Builder, bytes: [:0]const u8) !Ref {
        return self.cf.string(null, bytes, 0x08000100) orelse error.ClpcDescriptorAllocationFailed;
    }

    fn dictionary(self: Builder) !Ref {
        return self.dictionary_create(null, 0, self.key_callbacks, self.value_callbacks) orelse error.ClpcDescriptorAllocationFailed;
    }

    fn array(self: Builder) !Ref {
        return self.array_create(null, 0, self.array_callbacks) orelse error.ClpcDescriptorAllocationFailed;
    }

    fn number(self: Builder, value: u64) !Ref {
        const signed: i64 = @bitCast(value);
        return self.number_create(null, 4, &signed) orelse error.ClpcDescriptorAllocationFailed;
    }

    fn put(self: Builder, target: Ref, key_name: [:0]const u8, value: Ref) !void {
        const key = try self.string(key_name);
        defer self.cf.release(key);
        self.dictionary_set(target, key, value);
    }

    fn putText(self: Builder, target: Ref, key_name: [:0]const u8, value: [:0]const u8) !void {
        const item = try self.string(value);
        defer self.cf.release(item);
        try self.put(target, key_name, item);
    }

    fn putNumber(self: Builder, target: Ref, key_name: [:0]const u8, value: u64) !void {
        const item = try self.number(value);
        defer self.cf.release(item);
        try self.put(target, key_name, item);
    }

    fn cpuDescriptor(self: Builder, driver: u64, id: u64) !Ref {
        const result = try self.dictionary();
        errdefer self.cf.release(result);
        try self.putNumber(result, "DriverID", driver);
        try self.putText(result, "DriverName", "AppleCLPC");
        try self.putText(result, "IOReportGroupName", "CLPC");
        try self.putText(result, "IOReportSubGroupName", "Energy Counters");
        const info = try self.dictionary();
        defer self.cf.release(info);
        try self.putNumber(info, "IOReportChannelUnit", nanojoule_unit);
        try self.put(result, "IOReportChannelInfo", info);
        const legend = try self.array();
        defer self.cf.release(legend);
        const id_number = try self.number(id);
        defer self.cf.release(id_number);
        const type_number = try self.number(channel_type);
        defer self.cf.release(type_number);
        const label = try self.string("CPU Energy");
        defer self.cf.release(label);
        self.append(legend, id_number);
        self.append(legend, type_number);
        self.append(legend, label);
        try self.put(result, "LegendChannel", legend);
        return result;
    }
};

test "CLPC CPU reports select verified M1 driver and OS identities" {
    comptime {
        try std.testing.expectEqual(@as(?u64, 0x0000_0010_4747_9059), cpuReportID("com.apple.driver.AppleT6000CLPCv3", "27.0"));
        try std.testing.expectEqual(@as(?u64, 0x0000_0010_2cdd_31f2), cpuReportID("com.apple.driver.AppleT8103CLPCv3", "27.0.1"));
        try std.testing.expect(cpuReportID("com.apple.driver.AppleT6000CLPCv3", "26.6.2") == null);
        try std.testing.expect(cpuReportID("com.apple.driver.AppleT6000CLPCv3", "28.0") == null);
        try std.testing.expect(cpuReportID("com.apple.driver.AppleUnknownCLPC", "27.0") == null);
        try std.testing.expectEqual(@as(u64, 0x0000_0001_0002_0001), channel_type);
        try std.testing.expectEqual(@as(u64, 0x0300_0076_0000_0000), nanojoule_unit);
    }
}

test "CLPC descriptor is understood by native IOReport metadata readers" {
    if (!darwin.enabled) return error.SkipZigTest;
    var cf = try core.Foundation.init();
    defer cf.library.close();
    const builder = try Builder.init(&cf);
    const descriptor = try builder.cpuDescriptor(0x1_0000_0428, 0x0000_0010_4747_9059);
    defer cf.release(descriptor);
    var library = try std.DynLib.open("/usr/lib/libIOReport.dylib");
    defer library.close();
    const get_id = try report.symbol(&library, *const fn (Ref) callconv(.c) u64, "IOReportChannelGetChannelID");
    const get_driver = try report.symbol(&library, *const fn (Ref) callconv(.c) u64, "IOReportChannelGetDriverID");
    const get_unit = try report.symbol(&library, *const fn (Ref) callconv(.c) Ref, "IOReportChannelGetUnitLabel");
    const get_format = try report.symbol(&library, *const fn (Ref) callconv(.c) c_int, "IOReportChannelGetFormat");
    var buffer: [32]u8 = undefined;
    try std.testing.expectEqual(@as(u64, 0x1_0000_0428), get_driver(descriptor));
    try std.testing.expectEqual(@as(u64, 0x0000_0010_4747_9059), get_id(descriptor));
    try std.testing.expectEqualStrings("nJ", cf.text(get_unit(descriptor), &buffer).?);
    try std.testing.expectEqual(@as(c_int, report.simple_format), get_format(descriptor));
}
