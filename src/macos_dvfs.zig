//! Device-tree DVFS frequency tables shared by Apple CPU and GPU collectors.
const std = @import("std");
const report = @import("macos_ioreport.zig");
const Ref = report.Ref;

pub const Table = struct {
    mhz: [64]u32 = @splat(0),
    len: usize = 0,

    pub fn parse(bytes: []const u8) ?Table {
        if (bytes.len == 0 or bytes.len % 8 != 0 or bytes.len > 64 * 8) return null;
        var result: Table = .{};
        var maximum: u32 = 0;
        var offset: usize = 0;
        while (offset < bytes.len) : (offset += 8) maximum = @max(maximum, std.mem.readInt(u32, bytes[offset..][0..4], .little));
        // M1 tables use Hz. Some later device-tree tables use kHz.
        const divisor: u32 = if (maximum < 100_000_000) 1_000 else 1_000_000;
        offset = 0;
        while (offset < bytes.len) : (offset += 8) {
            const raw = std.mem.readInt(u32, bytes[offset..][0..4], .little);
            if (raw == 0) continue;
            const mhz: u32 = @intCast((@as(u64, raw) + divisor / 2) / divisor);
            if (mhz < 100 or mhz > 10_000) return null;
            if (result.len > 0 and mhz < result.mhz[result.len - 1]) return null;
            result.mhz[result.len] = mhz;
            result.len += 1;
        }
        return if (result.len > 0) result else null;
    }
};

pub fn readTable(session: *report.Session, key_names: []const [:0]const u8) !Table {
    var library = try std.DynLib.open("/System/Library/Frameworks/IOKit.framework/IOKit");
    defer library.close();
    const matching = try report.symbol(&library, *const fn ([*:0]const u8) callconv(.c) Ref, "IOServiceMatching");
    const services = try report.symbol(&library, *const fn (u32, Ref, *u32) callconv(.c) c_int, "IOServiceGetMatchingServices");
    const next = try report.symbol(&library, *const fn (u32) callconv(.c) u32, "IOIteratorNext");
    const release = try report.symbol(&library, *const fn (u32) callconv(.c) c_int, "IOObjectRelease");
    const property = try report.symbol(&library, *const fn (u32, Ref, Ref, u32) callconv(.c) Ref, "IORegistryEntryCreateCFProperty");
    const cf = &session.foundation;
    const data_type = try report.symbol(&cf.library, *const fn () callconv(.c) c_ulong, "CFDataGetTypeID");
    const data_length = try report.symbol(&cf.library, *const fn (Ref) callconv(.c) c_long, "CFDataGetLength");
    const data_bytes = try report.symbol(&cf.library, *const fn (Ref) callconv(.c) ?[*]const u8, "CFDataGetBytePtr");
    const dictionary = matching("AppleARMIODevice") orelse return error.FrequencyTableUnavailable;
    var iterator: u32 = 0;
    if (services(0, dictionary, &iterator) != 0) return error.FrequencyTableUnavailable;
    defer _ = release(iterator);
    while (true) {
        const device = next(iterator);
        if (device == 0) break;
        defer _ = release(device);
        for (key_names) |key_name| {
            const key = cf.string(null, key_name, 0x08000100) orelse continue;
            defer cf.release(key);
            const data = property(device, key, null, 0) orelse continue;
            defer cf.release(data);
            if (cf.type_id(data) != data_type()) continue;
            const length = data_length(data);
            if (length <= 0 or length > 64 * 8) continue;
            const bytes = data_bytes(data) orelse continue;
            if (Table.parse(bytes[0..@intCast(length)])) |table| return table;
        }
    }
    return error.FrequencyTableUnavailable;
}
