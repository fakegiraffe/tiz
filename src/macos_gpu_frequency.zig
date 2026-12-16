//! Average GPU clock while active, weighted by measured DVFS-state residency.
//! The table comes from this device, not a nominal model-specific frequency.
const std = @import("std");
const report = @import("macos_ioreport.zig");
const dvfs = @import("macos_dvfs.zig");
const Table = dvfs.Table;

pub const Sampler = struct {
    session: report.Session,
    table: Table,

    pub fn init() !Sampler {
        var session = try report.Session.init("GPU Stats", "GPU Performance States");
        errdefer session.deinit();
        return .{ .session = session, .table = try dvfs.readTable(&session, &.{ "voltage-states9", "voltage-states9-sram" }) };
    }

    pub fn deinit(self: *Sampler) void {
        self.session.deinit();
    }

    pub fn read(self: *Sampler) ?u32 {
        const difference = self.session.takeDelta() orelse return null;
        defer self.session.foundation.release(difference);
        const channels = self.session.items(difference) orelse return null;
        const cf = &self.session.foundation;
        var index: c_long = 0;
        var measured: Residency = .{};
        while (index < cf.array_count(channels)) : (index += 1) {
            const item = cf.array_get(channels, index) orelse continue;
            if (cf.type_id(item) != cf.dictionary_type() or self.session.channel_format(item) != report.state_format) continue;
            var buffer: [128]u8 = undefined;
            const raw_name = cf.text(self.session.channel_name(item), &buffer) orelse continue;
            if (!std.mem.eql(u8, report.unitName(raw_name), "GPUPH")) continue;
            const count = self.session.state_count(item);
            if (count <= 0 or count > 128) return null;
            var states: Residency = .{};
            var state_index: c_int = 0;
            while (state_index < count) : (state_index += 1) {
                var state_buffer: [64]u8 = undefined;
                const state = cf.text(self.session.state_name(item, state_index), &state_buffer) orelse return null;
                states.add(state, self.session.residency(item, state_index), self.table.mhz[0..self.table.len]);
            }
            // M1 Pro reports P1..P15 with unused, zero-residency trailing slots.
            // Reject missing mapped states or actual activity beyond the table.
            if (states.invalid or states.active_states < self.table.len) return null;
            measured.weighted += states.weighted;
            measured.active += states.active;
            measured.total += states.total;
        }
        return measured.clock();
    }

    pub fn describe(self: *const Sampler, writer: *std.Io.Writer) !void {
        try writer.print("GPU DVFS table MHz: {any}\n", .{self.table.mhz[0..self.table.len]});
        const cf = &self.session.foundation;
        const channels = self.session.items(self.session.previous) orelse return;
        var index: c_long = 0;
        while (index < cf.array_count(channels)) : (index += 1) {
            const item = cf.array_get(channels, index) orelse continue;
            if (cf.type_id(item) != cf.dictionary_type()) continue;
            var buffer: [128]u8 = undefined;
            const name = cf.text(self.session.channel_name(item), &buffer) orelse continue;
            if (self.session.channel_format(item) != report.state_format) continue;
            const count = self.session.state_count(item);
            if (count < 0 or count > 128) continue;
            try writer.print("  GPU state channel {s}:", .{name});
            var state_index: c_int = 0;
            while (state_index < count) : (state_index += 1) {
                var state_buffer: [64]u8 = undefined;
                try writer.print(" {s}={d}", .{ cf.text(self.session.state_name(item, state_index), &state_buffer) orelse "?", self.session.residency(item, state_index) });
            }
            try writer.writeAll("\n");
        }
    }
};

const Residency = struct {
    weighted: f64 = 0,
    active: f64 = 0,
    total: u128 = 0,
    active_states: usize = 0,
    invalid: bool = false,

    fn add(self: *Residency, name: []const u8, ticks: u64, frequencies: []const u32) void {
        self.total += ticks;
        if (std.mem.eql(u8, name, "OFF") or std.mem.eql(u8, name, "IDLE") or std.mem.eql(u8, name, "DOWN")) return;
        const index = self.active_states;
        self.active_states += 1;
        if (index >= frequencies.len) {
            if (ticks != 0) self.invalid = true;
            return;
        }
        const active_ticks: f64 = @floatFromInt(ticks);
        self.active += active_ticks;
        self.weighted += active_ticks * @as(f64, @floatFromInt(frequencies[index]));
    }

    fn clock(self: Residency) ?u32 {
        if (self.invalid or self.total == 0) return null;
        // A measured all-idle interval is 0 MHz; missing residency is unavailable.
        return if (self.active > 0) @intFromFloat(@round(self.weighted / self.active)) else 0;
    }
};

test "Apple GPU clock weights active states and distinguishes idle from missing samples" {
    comptime {
        const frequencies = [_]u32{ 400, 800, 1200 };
        var residency: Residency = .{};
        try std.testing.expect(residency.clock() == null);
        residency.add("OFF", 100, &frequencies);
        try std.testing.expectEqual(@as(?u32, 0), residency.clock());
        residency.add("P1", 10, &frequencies);
        residency.add("P2", 30, &frequencies);
        residency.add("P3", 0, &frequencies);
        try std.testing.expectEqual(@as(?u32, 700), residency.clock());
        residency.add("P4", 0, &frequencies);
        residency.add("P5", 0, &frequencies);
        try std.testing.expectEqual(@as(?u32, 700), residency.clock());
        residency.add("P6", 1, &frequencies);
        try std.testing.expect(residency.clock() == null);
    }
}

test "M1 Pro frequency tolerates unused P7 through P15 slots from the device capture" {
    comptime {
        const frequencies = [_]u32{ 389, 486, 648, 778, 972, 1296 };
        var residency: Residency = .{};
        residency.add("OFF", 1000, &frequencies);
        residency.add("P1", 100, &frequencies);
        residency.add("P2", 0, &frequencies);
        residency.add("P3", 0, &frequencies);
        residency.add("P4", 100, &frequencies);
        residency.add("P5", 0, &frequencies);
        residency.add("P6", 0, &frequencies);
        for (0..9) |_| residency.add("unused", 0, &frequencies);
        try std.testing.expect(!residency.invalid);
        try std.testing.expectEqual(@as(usize, 15), residency.active_states);
        try std.testing.expectEqual(@as(?u32, 584), residency.clock());
    }
}

test "Apple GPU DVFS table decodes Hz and kHz without a model-specific constant" {
    comptime {
        var bytes: [24]u8 = @splat(0);
        std.mem.writeInt(u32, bytes[0..4], 396_000_000, .little);
        std.mem.writeInt(u32, bytes[8..12], 1_296_000_000, .little);
        const table = Table.parse(&bytes).?;
        try std.testing.expectEqualSlices(u32, &.{ 396, 1296 }, table.mhz[0..table.len]);
        std.mem.writeInt(u32, bytes[0..4], 396_000, .little);
        std.mem.writeInt(u32, bytes[8..12], 1_296_000, .little);
        try std.testing.expectEqualSlices(u32, table.mhz[0..table.len], Table.parse(&bytes).?.mhz[0..table.len]);
        try std.testing.expect(Table.parse(bytes[0..9]) == null);
        @memset(&bytes, 0);
        try std.testing.expect(Table.parse(&bytes) == null);
    }
}
