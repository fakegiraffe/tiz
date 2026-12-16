//! Runtime IOReport subscription shared by Apple energy and DVFS collectors.
const std = @import("std");
const core = @import("macos_iokit.zig");
pub const Ref = core.Ref;
pub const simple_format = 1;
pub const state_format = 2;

pub const Session = struct {
    foundation: core.Foundation,
    library: std.DynLib,
    channels: Ref = null,
    subscribed_channels: Ref = null,
    subscription: Ref = null,
    channels_key: Ref = null,
    previous: Ref = null,
    samples: *const fn (Ref, Ref, Ref) callconv(.c) Ref,
    delta: *const fn (Ref, Ref, Ref) callconv(.c) Ref,
    channel_name: *const fn (Ref) callconv(.c) Ref,
    channel_unit: *const fn (Ref) callconv(.c) Ref,
    channel_format: *const fn (Ref) callconv(.c) c_int,
    integer: *const fn (Ref, c_int) callconv(.c) i64,
    state_count: *const fn (Ref) callconv(.c) c_int,
    state_name: *const fn (Ref, c_int) callconv(.c) Ref,
    residency: *const fn (Ref, c_int) callconv(.c) u64,

    fn load() !Session {
        var foundation = try core.Foundation.init();
        errdefer foundation.library.close();
        var library = try std.DynLib.open("/usr/lib/libIOReport.dylib");
        errdefer library.close();
        var result: Session = .{
            .foundation = foundation,
            .library = library,
            .samples = try symbol(&library, @FieldType(Session, "samples"), "IOReportCreateSamples"),
            .delta = try symbol(&library, @FieldType(Session, "delta"), "IOReportCreateSamplesDelta"),
            .channel_name = try symbol(&library, @FieldType(Session, "channel_name"), "IOReportChannelGetChannelName"),
            .channel_unit = try symbol(&library, @FieldType(Session, "channel_unit"), "IOReportChannelGetUnitLabel"),
            .channel_format = try symbol(&library, @FieldType(Session, "channel_format"), "IOReportChannelGetFormat"),
            .integer = try symbol(&library, @FieldType(Session, "integer"), "IOReportSimpleGetIntegerValue"),
            .state_count = try symbol(&library, @FieldType(Session, "state_count"), "IOReportStateGetCount"),
            .state_name = try symbol(&library, @FieldType(Session, "state_name"), "IOReportStateGetNameForIndex"),
            .residency = try symbol(&library, @FieldType(Session, "residency"), "IOReportStateGetResidency"),
        };
        errdefer result.releaseResources();
        result.channels_key = foundation.string(null, "IOReportChannels", 0x08000100) orelse return error.IOReportGroupUnavailable;
        return result;
    }

    pub fn init(group_name: [:0]const u8, subgroup_name: ?[:0]const u8) !Session {
        var result = try load();
        errdefer result.deinit();
        const foundation = &result.foundation;
        const copy = try symbol(&result.library, *const fn (Ref, Ref, u64, u64, u64) callconv(.c) Ref, "IOReportCopyChannelsInGroup");
        const mutable_copy = try symbol(&result.foundation.library, *const fn (Ref, c_long, Ref) callconv(.c) Ref, "CFDictionaryCreateMutableCopy");
        const group = foundation.string(null, group_name, 0x08000100) orelse return error.IOReportGroupUnavailable;
        defer foundation.release(group);
        const subgroup = if (subgroup_name) |label| foundation.string(null, label, 0x08000100) orelse return error.IOReportGroupUnavailable else null;
        defer if (subgroup) |value| foundation.release(value);
        const source = copy(group, subgroup, 0, 0, 0) orelse return error.IOReportGroupUnavailable;
        defer foundation.release(source);
        if (foundation.type_id(source) != foundation.dictionary_type()) return error.IOReportGroupUnavailable;
        result.channels = mutable_copy(null, 0, source) orelse return error.IOReportGroupUnavailable;
        try result.subscribe();
        return result;
    }

    /// The factory returns an owned mutable channel dictionary. Used for
    /// verified CLPC reports that the normal group enumeration cannot discover.
    pub fn initCustom(comptime factory: anytype) !Session {
        var result = try load();
        errdefer result.deinit();
        result.channels = try factory(&result.foundation);
        try result.subscribe();
        return result;
    }

    fn subscribe(self: *Session) !void {
        const create = try symbol(&self.library, *const fn (Ref, Ref, *Ref, u64, Ref) callconv(.c) Ref, "IOReportCreateSubscription");
        self.subscription = create(null, self.channels, &self.subscribed_channels, 0, null) orelse return error.IOReportSubscriptionUnavailable;
        self.previous = self.samples(self.subscription, self.sampleChannels(), null) orelse return error.IOReportSampleUnavailable;
    }

    fn sampleChannels(self: *const Session) Ref {
        return self.subscribed_channels orelse self.channels;
    }

    /// Returned delta is owned by the caller. Failed samples reset the baseline
    /// so the next delta cannot silently cover an unknown interval.
    pub fn takeDelta(self: *Session) Ref {
        const current = self.samples(self.subscription, self.sampleChannels(), null);
        const difference = if (self.previous != null and current != null) self.delta(self.previous, current, null) else null;
        if (self.previous) |previous| self.foundation.release(previous);
        self.previous = current;
        return difference;
    }

    pub fn items(self: *const Session, sample: Ref) Ref {
        const cf = &self.foundation;
        if (sample == null or cf.type_id(sample) != cf.dictionary_type()) return null;
        const array = cf.dictionary_get(sample, self.channels_key) orelse return null;
        if (cf.type_id(array) != cf.array_type()) return null;
        const count = cf.array_count(array);
        return if (count > 0 and count <= 4096) array else null;
    }

    fn releaseResources(self: *Session) void {
        if (self.previous) |value| self.foundation.release(value);
        if (self.subscription) |value| self.foundation.release(value);
        if (self.subscribed_channels) |value| self.foundation.release(value);
        if (self.channels) |value| self.foundation.release(value);
        if (self.channels_key) |value| self.foundation.release(value);
    }

    pub fn deinit(self: *Session) void {
        self.releaseResources();
        self.library.close();
        self.foundation.library.close();
    }
};

pub fn symbol(library: *std.DynLib, comptime T: type, symbol_name: [:0]const u8) !T {
    return library.lookup(T, symbol_name) orelse error.IOReportSymbolUnavailable;
}

/// Newer drivers prefix units with a die/chip token. Strip only recognized
/// tokens, keeping the entire rail name so CPU/per-core/fabric remain distinct.
pub fn unitName(raw: []const u8) []const u8 {
    const name = std.mem.trim(u8, raw, " \t");
    const space = std.mem.indexOfScalar(u8, name, ' ') orelse return name;
    const prefix = name[0..space];
    if (std.mem.eql(u8, prefix, "PRIM") or std.mem.eql(u8, prefix, "AUX")) return std.mem.trimStart(u8, name[space + 1 ..], " ");
    if (!std.mem.startsWith(u8, prefix, "DIE")) return name;
    var digits: []const u8 = prefix[3..];
    if (std.mem.startsWith(u8, digits, "_")) digits = digits[1..];
    if (digits.len == 0) return name;
    for (digits) |byte| if (!std.ascii.isDigit(byte)) return name;
    return std.mem.trimStart(u8, name[space + 1 ..], " ");
}

test "IOReport unit names preserve rail identity across die prefixes" {
    comptime {
        try std.testing.expectEqualStrings("CPU Energy", unitName("DIE0 CPU Energy"));
        try std.testing.expectEqualStrings("PACC0_CPU", unitName("DIE_1 PACC0_CPU"));
        try std.testing.expectEqualStrings("ECPU", unitName("PRIM ECPU"));
        try std.testing.expectEqualStrings("ECORE0", unitName("ECORE0"));
        try std.testing.expectEqualStrings("DIESEL CPU Energy", unitName("DIESEL CPU Energy"));
    }
}
