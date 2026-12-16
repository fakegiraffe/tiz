//! M1-family live CPU cluster clocks from IOReport residency and device DVFS
//! tables. No nominal sysctl clock, subprocess, or privileged helper fallback.
const std = @import("std");
const darwin = @import("darwin.zig");
const cpu = @import("cpu.zig");
const dvfs = @import("macos_dvfs.zig");
const report = @import("macos_ioreport.zig");
const Ref = report.Ref;
const Kind = enum { efficiency, performance };
const max_clusters = 16;

const Cluster = struct {
    name_bytes: [128]u8 = @splat(0),
    name_len: usize = 0,
    kind: Kind = .efficiency,
    mhz: ?f32 = null,

    fn name(self: *const Cluster) []const u8 {
        return self.name_bytes[0..self.name_len];
    }
};

pub const Sampler = struct {
    session: report.Session,
    efficiency: dvfs.Table,
    performance: dvfs.Table,
    clusters: [max_clusters]Cluster = @splat(.{}),
    count: usize = 0,

    pub fn init() !Sampler {
        var model_buffer: [128]u8 = undefined;
        const model = darwin.sysctlText("machdep.cpu.brand_string", &model_buffer) orelse return error.CpuFrequencyModelUnavailable;
        if (!supportsModel(model)) return error.CpuFrequencyUnsupportedModel;
        var session = try report.Session.init("CPU Stats", "CPU Complex Performance States");
        errdefer session.deinit();
        var result: Sampler = .{
            .session = session,
            .efficiency = try dvfs.readTable(&session, &.{ "voltage-states1-sram", "voltage-states1" }),
            .performance = try dvfs.readTable(&session, &.{ "voltage-states5-sram", "voltage-states5" }),
        };
        const cf = &result.session.foundation;
        const channels = result.session.items(result.session.previous) orelse return error.CpuFrequencyChannelsUnavailable;
        var index: c_long = 0;
        var saw_efficiency = false;
        var saw_performance = false;
        while (index < cf.array_count(channels)) : (index += 1) {
            const item = cf.array_get(channels, index) orelse continue;
            if (cf.type_id(item) != cf.dictionary_type() or result.session.channel_format(item) != report.state_format) continue;
            var name_buffer: [128]u8 = undefined;
            const name = cf.text(result.session.channel_name(item), &name_buffer) orelse continue;
            const kind = clusterKind(name) orelse continue;
            if (result.count == result.clusters.len or result.findCluster(name) != null) return error.CpuFrequencyChannelsUnavailable;
            var cluster = &result.clusters[result.count];
            @memcpy(cluster.name_bytes[0..name.len], name);
            cluster.name_len = name.len;
            cluster.kind = kind;
            result.count += 1;
            if (kind == .efficiency) saw_efficiency = true else saw_performance = true;
        }
        if (!saw_efficiency or !saw_performance) return error.CpuFrequencyChannelsUnavailable;
        return result;
    }

    pub fn deinit(self: *Sampler) void {
        self.session.deinit();
    }

    fn findCluster(self: *const Sampler, name: []const u8) ?usize {
        for (self.clusters[0..self.count], 0..) |*cluster, index| {
            if (std.mem.eql(u8, cluster.name(), name)) return index;
        }
        return null;
    }

    pub fn read(self: *Sampler) ?cpu.FrequencyRange {
        for (self.clusters[0..self.count]) |*cluster| cluster.mhz = null;
        const difference = self.session.takeDelta() orelse return null;
        defer self.session.foundation.release(difference);
        const cf = &self.session.foundation;
        const channels = self.session.items(difference) orelse return null;
        var seen: [max_clusters]bool = @splat(false);
        var index: c_long = 0;
        while (index < cf.array_count(channels)) : (index += 1) {
            const item = cf.array_get(channels, index) orelse continue;
            if (cf.type_id(item) != cf.dictionary_type()) continue;
            var name_buffer: [128]u8 = undefined;
            const name = cf.text(self.session.channel_name(item), &name_buffer) orelse continue;
            if (clusterKind(name) == null) continue;
            const slot = self.findCluster(name) orelse return null;
            if (seen[slot] or self.session.channel_format(item) != report.state_format) return null;
            seen[slot] = true;
            const table = if (self.clusters[slot].kind == .efficiency) &self.efficiency else &self.performance;
            self.clusters[slot].mhz = self.channelClock(item, table.mhz[0..table.len]);
        }
        var range: Range = .{};
        for (self.clusters[0..self.count]) |cluster| range.add(cluster.mhz);
        return range.value();
    }

    fn channelClock(self: *const Sampler, channel: Ref, frequencies: []const u32) ?f32 {
        const count = self.session.state_count(channel);
        if (count <= 0 or count > 128) return null;
        var residency: Residency = .{};
        var index: c_int = 0;
        while (index < count) : (index += 1) {
            var buffer: [64]u8 = undefined;
            const name = self.session.foundation.text(self.session.state_name(channel, index), &buffer) orelse return null;
            residency.add(name, self.session.residency(channel, index), frequencies);
        }
        return residency.clock(frequencies.len);
    }

    pub fn describe(self: *const Sampler, writer: *std.Io.Writer) !void {
        try writer.print("CPU efficiency DVFS MHz: {any}\n", .{self.efficiency.mhz[0..self.efficiency.len]});
        try writer.print("CPU performance DVFS MHz: {any}\n", .{self.performance.mhz[0..self.performance.len]});
        const cf = &self.session.foundation;
        const channels = self.session.items(self.session.previous) orelse return;
        var index: c_long = 0;
        while (index < cf.array_count(channels)) : (index += 1) {
            const item = cf.array_get(channels, index) orelse continue;
            if (cf.type_id(item) != cf.dictionary_type() or self.session.channel_format(item) != report.state_format) continue;
            var buffer: [128]u8 = undefined;
            const name = cf.text(self.session.channel_name(item), &buffer) orelse continue;
            if (clusterKind(name) == null) continue;
            try writer.print("  CPU state channel {s}:", .{name});
            const count = self.session.state_count(item);
            if (count <= 0 or count > 128) {
                try writer.writeAll(" invalid state count\n");
                continue;
            }
            var state_index: c_int = 0;
            while (state_index < count) : (state_index += 1) {
                var state_buffer: [64]u8 = undefined;
                try writer.print(" {s}={d}", .{ cf.text(self.session.state_name(item, state_index), &state_buffer) orelse "?", self.session.residency(item, state_index) });
            }
            try writer.writeAll("\n");
        }
    }

    pub fn describeReadings(self: *const Sampler, writer: *std.Io.Writer) !void {
        try writer.writeAll("  CPU cluster MHz:");
        for (self.clusters[0..self.count]) |cluster| try writer.print(" {s}={any}", .{ cluster.name(), cluster.mhz });
        try writer.writeAll("\n");
    }
};

const Residency = struct {
    weighted: f64 = 0,
    active: u128 = 0,
    total: u128 = 0,
    mapped: usize = 0,
    invalid: bool = false,

    fn add(self: *Residency, name: []const u8, ticks: u64, frequencies: []const u32) void {
        // Invalid/underflowed signed counters can appear through the unsigned
        // residency API. They cannot describe a valid refresh interval.
        if (ticks > std.math.maxInt(i64)) {
            self.invalid = true;
            return;
        }
        self.total += ticks;
        if (std.mem.eql(u8, name, "IDLE") or std.mem.eql(u8, name, "DOWN") or std.mem.eql(u8, name, "OFF")) return;
        const slot = self.mapped;
        self.mapped += 1;
        if (slot >= frequencies.len) {
            if (ticks != 0) self.invalid = true;
            return;
        }
        self.active += ticks;
        self.weighted += @as(f64, @floatFromInt(ticks)) * @as(f64, @floatFromInt(frequencies[slot]));
    }

    fn clock(self: Residency, frequency_count: usize) ?f32 {
        if (self.invalid or self.mapped < frequency_count or self.total == 0) return null;
        return if (self.active == 0) 0 else @floatCast(self.weighted / @as(f64, @floatFromInt(self.active)));
    }
};

/// Preserve actionable device data even when table/channel discovery fails.
pub fn diagnose(writer: *std.Io.Writer) !void {
    var session = report.Session.init("CPU Stats", null) catch |err| {
        try writer.print("  CPU Stats probe: {s}\n", .{@errorName(err)});
        return;
    };
    defer session.deinit();
    for ([_][:0]const u8{ "voltage-states1-sram", "voltage-states5-sram" }) |key| {
        const table = dvfs.readTable(&session, &.{key}) catch |err| {
            try writer.print("  CPU {s}: {s}\n", .{ key, @errorName(err) });
            continue;
        };
        try writer.print("  CPU {s} MHz: {any}\n", .{ key, table.mhz[0..table.len] });
    }
    const cf = &session.foundation;
    const channels = session.items(session.previous) orelse return;
    var index: c_long = 0;
    while (index < @min(cf.array_count(channels), 64)) : (index += 1) {
        const item = cf.array_get(channels, index) orelse continue;
        if (cf.type_id(item) != cf.dictionary_type()) continue;
        var buffer: [128]u8 = undefined;
        const name = cf.text(session.channel_name(item), &buffer) orelse continue;
        const format = session.channel_format(item);
        try writer.print("  CPU Stats channel {s}, format={d}", .{ name, format });
        if (format == report.state_format) {
            const count = session.state_count(item);
            try writer.print(", states={d}:", .{count});
            var state: c_int = 0;
            while (state < @min(count, 8)) : (state += 1) {
                var state_buffer: [64]u8 = undefined;
                try writer.print(" {s}={d}", .{ cf.text(session.state_name(item, state), &state_buffer) orelse "?", session.residency(item, state) });
            }
        }
        try writer.writeAll("\n");
    }
}

const Range = struct {
    minimum: f32 = std.math.floatMax(f32),
    maximum: f32 = 0,
    measured: bool = false,
    invalid: bool = false,

    fn add(self: *Range, clock_mhz: ?f32) void {
        const mhz = clock_mhz orelse {
            self.invalid = true;
            return;
        };
        if (!std.math.isFinite(mhz) or mhz < 0) {
            self.invalid = true;
            return;
        }
        self.measured = true;
        // A power-gated cluster contributes no active clock. Preserve the
        // min/max of active clusters rather than forcing the lower bound to 0.
        if (mhz == 0) return;
        self.minimum = @min(self.minimum, mhz);
        self.maximum = @max(self.maximum, mhz);
    }

    fn value(self: Range) ?cpu.FrequencyRange {
        if (self.invalid or !self.measured) return null;
        return .{ .min_mhz = if (self.maximum > 0) self.minimum else 0, .max_mhz = self.maximum };
    }
};

fn supportsModel(model: []const u8) bool {
    return std.mem.eql(u8, model, "Apple M1") or std.mem.startsWith(u8, model, "Apple M1 ");
}

fn clusterKind(raw_name: []const u8) ?Kind {
    const name = report.unitName(raw_name);
    const prefixes = [_][]const u8{ "ECPU", "PCPU" };
    for (prefixes, 0..) |prefix, index| {
        if (!std.mem.startsWith(u8, name, prefix)) continue;
        for (name[prefix.len..]) |byte| if (!std.ascii.isDigit(byte)) return null;
        return if (index == 0) .efficiency else .performance;
    }
    return null;
}

test "M1 frequency selects CPU clusters and excludes fabric per-core and other chips" {
    comptime {
        try std.testing.expectEqual(@as(?Kind, .efficiency), clusterKind("ECPU"));
        try std.testing.expectEqual(@as(?Kind, .performance), clusterKind("PCPU1"));
        try std.testing.expectEqual(@as(?Kind, .performance), clusterKind("DIE0 PCPU"));
        for ([_][]const u8{ "ECPM", "PCPM1", "PCPU0_CPU0", "GPU", "CPU0" }) |name| try std.testing.expect(clusterKind(name) == null);
        try std.testing.expect(supportsModel("Apple M1 Pro"));
        try std.testing.expect(supportsModel("Apple M1 Max"));
        try std.testing.expect(!supportsModel("Apple M10"));
        try std.testing.expect(!supportsModel("Apple M5 Max"));
    }
}

test "CPU clocks weight active residency and tolerate only unused padded states" {
    comptime {
        const frequencies = [_]u32{ 600, 1200, 2000 };
        var measured: Residency = .{};
        try std.testing.expect(measured.clock(frequencies.len) == null);
        measured.add("IDLE", 1000, &frequencies);
        measured.add("V0P0", 1, &frequencies);
        measured.add("V1P0", 3, &frequencies);
        measured.add("V2P0", 0, &frequencies);
        measured.add("V3P0", 0, &frequencies);
        try std.testing.expectEqual(@as(?f32, 1050), measured.clock(frequencies.len));
        measured.add("V4P0", 1, &frequencies);
        try std.testing.expect(measured.clock(frequencies.len) == null);
        var idle: Residency = .{};
        idle.add("DOWN", 100, &frequencies);
        for (0..frequencies.len) |_| idle.add("active", 0, &frequencies);
        try std.testing.expectEqual(@as(?f32, 0), idle.clock(frequencies.len));
        var incomplete: Residency = .{};
        incomplete.add("V0P0", 10, &frequencies);
        try std.testing.expect(incomplete.clock(frequencies.len) == null);
        var invalid: Residency = .{};
        invalid.add("IDLE", std.math.maxInt(u64), &frequencies);
        try std.testing.expect(invalid.invalid and invalid.clock(frequencies.len) == null);
    }
}

test "CPU inlay frequency range uses all active clusters and distinguishes idle from missing" {
    comptime {
        var range: Range = .{};
        try std.testing.expect(range.value() == null);
        range.add(972);
        range.add(3000);
        range.add(2800);
        try std.testing.expectEqual(@as(f32, 972), range.value().?.min_mhz);
        try std.testing.expectEqual(@as(f32, 3000), range.value().?.max_mhz);
        range.add(0);
        try std.testing.expectEqual(@as(f32, 972), range.value().?.min_mhz);
        range.add(null);
        try std.testing.expect(range.value() == null);
        var idle: Range = .{};
        idle.add(0);
        idle.add(0);
        try std.testing.expectEqual(@as(f32, 0), idle.value().?.min_mhz);
        try std.testing.expectEqual(@as(f32, 0), idle.value().?.max_mhz);
    }
}
