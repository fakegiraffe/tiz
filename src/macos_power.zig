//! CPU/GPU-only power from SMC and IOReport. Alternative groups and overlapping
//! aggregate/cluster counters have independent meters and are never added.
const std = @import("std");
const report = @import("macos_ioreport.zig");
const Smc = @import("macos_smc.zig").Sampler;
const Ref = report.Ref;
pub const Domain = enum { cpu, gpu };
const groups = [_]struct { name: [:0]const u8, subgroup: ?[:0]const u8 }{
    .{ .name = "Energy Model", .subgroup = null },
    .{ .name = "PMP", .subgroup = "Energy Counters" },
    .{ .name = "PMP0", .subgroup = "Energy Counters" },
};

pub const Sampler = struct {
    domain: Domain,
    smc: ?Smc = null,
    smc_error: ?anyerror = null,
    clpc: ?Report = null,
    clpc_error: ?anyerror = null,
    reports: [groups.len]?Report = @splat(null),
    errors: [groups.len]?anyerror = @splat(null),

    pub fn init(io: std.Io) !Sampler {
        _ = io;
        return initFor(.cpu);
    }

    pub fn initFor(domain: Domain) !Sampler {
        var result = inspect(domain, false);
        if (result.smc != null) return result;
        if (result.clpc != null) return result;
        for (result.reports) |source| if (source != null) return result;
        result.deinit();
        return error.EnergySourcesUnavailable;
    }

    pub fn inspect(domain: Domain, all_sources: bool) Sampler {
        var result: Sampler = .{ .domain = domain };
        if (domain == .cpu) {
            result.smc = Smc.initPower() catch |err| blk: {
                result.smc_error = err;
                break :blk null;
            };
            if (result.smc != null and !all_sources) return result;
            result.clpc = Report.initClpc() catch |err| blk: {
                result.clpc_error = err;
                break :blk null;
            };
        }
        for (groups, 0..) |group, index| {
            result.reports[index] = Report.init(domain, group.name, group.subgroup) catch |err| blk: {
                result.errors[index] = err;
                break :blk null;
            };
        }
        return result;
    }

    pub fn read(self: *Sampler, io: std.Io) ?f32 {
        var result: ?f32 = if (self.smc) |*source| source.readPower() else null;
        if (self.clpc) |*source| {
            const watts = source.read(io);
            if (result == null) result = watts;
        }
        // Sample every subscribed source, even while another one works, so a
        // frozen aggregate cannot prevent a live M1 PMP fallback taking over.
        for (&self.reports) |*source| if (source.*) |*active| {
            const watts = active.read(io);
            if (result == null) result = watts;
        };
        return result;
    }

    pub fn deinit(self: *Sampler) void {
        if (self.smc) |*source| source.deinit();
        if (self.clpc) |*source| source.deinit();
        for (&self.reports) |*source| if (source.*) |*active| active.deinit();
    }

    pub fn describe(self: *const Sampler, writer: *std.Io.Writer) !void {
        try writer.print("{s} power sources:\n", .{@tagName(self.domain)});
        if (self.domain == .cpu) try writer.print("  SMC PCPC/PCPR: {s}\n", .{if (self.smc_error) |err| @errorName(err) else "readable"});
        if (self.domain == .cpu) {
            try writer.writeAll("  CLPC/Energy Counters: ");
            if (self.clpc_error) |err| {
                try writer.print("{s}\n", .{@errorName(err)});
            } else if (self.clpc) |*source| {
                try writer.writeAll("subscribed\n");
                try source.describe(writer);
            }
        }
        for (groups, 0..) |group, index| {
            try writer.print("  {s}/{s}: ", .{ group.name, group.subgroup orelse "*" });
            if (self.errors[index]) |err| {
                try writer.print("{s}\n", .{@errorName(err)});
            } else if (self.reports[index]) |*source| {
                try writer.writeAll("subscribed\n");
                try source.describe(writer);
            }
        }
    }

    pub fn describeDeltas(self: *const Sampler, writer: *std.Io.Writer) !void {
        if (self.clpc) |source| try writer.print("  cpu CLPC delta J [aggregate, die, cluster, rail]: {any}\n", .{source.last_energy});
        for (self.reports, 0..) |source, index| if (source) |active| {
            try writer.print("  {s} {s} delta J [aggregate, die, cluster, rail]: {any}\n", .{ @tagName(self.domain), groups[index].name, active.last_energy });
        };
    }
};

const Report = struct {
    session: report.Session,
    domain: Domain,
    pmp: bool,
    meters: [4]Meter = @splat(.{}),
    last_energy: [4]?f64 = @splat(null),

    fn init(domain: Domain, group: [:0]const u8, subgroup: ?[:0]const u8) !Report {
        return .{ .session = try report.Session.init(group, subgroup), .domain = domain, .pmp = subgroup != null };
    }

    fn initClpc() !Report {
        var result: Report = .{
            .session = try report.Session.initCustom(@import("macos_clpc.zig").channels),
            .domain = .cpu,
            .pmp = false,
        };
        errdefer result.deinit();
        if (result.energy(result.session.previous)[0] == null) return error.ClpcCpuReportUnavailable;
        return result;
    }

    fn deinit(self: *Report) void {
        self.session.deinit();
    }

    fn energy(self: *const Report, sample: Ref) [4]?f64 {
        const cf = &self.session.foundation;
        const channels = self.session.items(sample) orelse return @splat(null);
        var cpu: CpuEnergy = .{};
        var gpu: GpuEnergy = .{};
        var index: c_long = 0;
        while (index < cf.array_count(channels)) : (index += 1) {
            const item = cf.array_get(channels, index) orelse continue;
            if (cf.type_id(item) != cf.dictionary_type()) continue;
            if (self.session.channel_format(item) != report.simple_format) continue;
            var name_buffer: [256]u8 = undefined;
            var unit_buffer: [32]u8 = undefined;
            const name = cf.text(self.session.channel_name(item), &name_buffer) orelse continue;
            const unit = cf.text(self.session.channel_unit(item), &unit_buffer) orelse continue;
            const value = self.session.integer(item, 0);
            if (self.domain == .cpu) cpu.addSource(name, unit, value, self.pmp) else gpu.add(name, unit, value, self.pmp);
        }
        return if (self.domain == .cpu) cpu.values() else gpu.values();
    }

    fn read(self: *Report, io: std.Io) ?f32 {
        const difference = self.session.takeDelta();
        defer if (difference) |value| self.session.foundation.release(value);
        self.last_energy = self.energy(difference);
        const now = std.Io.Clock.awake.now(io).nanoseconds;
        var result: ?f32 = null;
        for (&self.meters, self.last_energy) |*meter, joules| {
            const watts = meter.record(joules, now);
            if (result == null) result = watts;
        }
        return result;
    }

    fn describe(self: *const Report, writer: *std.Io.Writer) !void {
        const cf = &self.session.foundation;
        const channels = self.session.items(self.session.previous) orelse return;
        var index: c_long = 0;
        var shown: usize = 0;
        while (index < cf.array_count(channels) and shown < 80) : (index += 1) {
            const item = cf.array_get(channels, index) orelse continue;
            if (cf.type_id(item) != cf.dictionary_type()) continue;
            var name_buffer: [256]u8 = undefined;
            var unit_buffer: [32]u8 = undefined;
            const name = cf.text(self.session.channel_name(item), &name_buffer) orelse continue;
            const relevant = if (self.domain == .cpu) std.mem.indexOf(u8, name, "CPU") != null or std.mem.indexOf(u8, name, "ACC") != null else std.mem.indexOf(u8, name, "GPU") != null;
            if (!relevant) continue;
            shown += 1;
            const format = self.session.channel_format(item);
            try writer.print("    {s}: format={d}, unit={s}", .{ name, format, cf.text(self.session.channel_unit(item), &unit_buffer) orelse "<none>" });
            if (format == report.simple_format) try writer.print(", raw={d}", .{self.session.integer(item, 0)});
            // CLPC channels have opaque full report IDs; include them so a
            // device probe can distinguish unsupported IDs from frozen data.
            if (cf.number(item, "DriverID")) |driver| try writer.print(", driver=0x{x}", .{@as(u64, @bitCast(driver))});
            if (cf.value(item, "LegendChannel")) |legend| {
                if (cf.type_id(legend) == cf.array_type() and cf.array_count(legend) > 0) {
                    if (cf.numberValue(cf.array_get(legend, 0))) |id| try writer.print(", report=0x{x}", .{@as(u64, @bitCast(id))});
                }
            }
            try writer.writeAll("\n");
        }
        if (shown == 0) try writer.writeAll("    no CPU/GPU-named channels\n");
    }
};

/// IOReport rails can publish less often than Tiz refreshes. Meter observed
/// publications, not individual polls. Discard the first publication because
/// its accumulation window may predate startup; reject stale windows entirely.
const Meter = struct {
    last_progress_ns: ?i96 = null,
    watts: ?f32 = null,

    fn record(self: *Meter, delta_joules: ?f64, now: i96) ?f32 {
        const joules = delta_joules orelse {
            self.* = .{};
            return null;
        };
        if (!std.math.isFinite(joules) or joules < 0) {
            self.* = .{};
            return null;
        }
        if (joules == 0) {
            const previous = self.last_progress_ns orelse return null;
            if (now < previous or now - previous > 3 * std.time.ns_per_s) self.watts = null;
            return self.watts;
        }
        const previous = self.last_progress_ns;
        self.last_progress_ns = now;
        self.watts = null;
        const elapsed = now - (previous orelse return null);
        if (elapsed <= 0 or elapsed > 10 * std.time.ns_per_s) return null;
        self.watts = energyWatts(joules, elapsed);
        return self.watts;
    }
};

const Bucket = struct {
    joules: f64 = 0,
    seen: bool = false,
    valid: bool = true,

    fn add(self: *Bucket, reading: i64, unit: []const u8) void {
        self.seen = true;
        const joules = energyJoules(reading, unit) orelse {
            self.valid = false;
            return;
        };
        self.joules += joules;
    }

    fn value(self: Bucket) ?f64 {
        return if (self.seen and self.valid) self.joules else null;
    }
};

const CpuEnergy = struct {
    aggregate: Bucket = .{},
    dies: Bucket = .{},
    efficiency: Bucket = .{},
    performance: Bucket = .{},
    efficiency_rail: Bucket = .{},
    performance_rail: Bucket = .{},

    fn add(self: *CpuEnergy, name: []const u8, unit: []const u8, value: i64) void {
        self.addSource(name, unit, value, false);
    }

    fn addSource(self: *CpuEnergy, raw_name: []const u8, unit: []const u8, value: i64, pmp: bool) void {
        const name = report.unitName(raw_name);
        if (pmp) {
            if (numberedUnit(name, "ECPU")) self.efficiency_rail.add(value, unit) else if (numberedUnit(name, "PCPU")) self.performance_rail.add(value, unit);
        } else if (std.mem.eql(u8, name, "CPU Energy")) {
            if (std.mem.eql(u8, raw_name, name)) self.aggregate.add(value, unit) else self.dies.add(value, unit);
        } else if (std.mem.eql(u8, name, "ECPU Energy")) self.efficiency.add(value, unit) else if (std.mem.eql(u8, name, "PCPU Energy")) self.performance.add(value, unit) else if (clusterRail(name, "EACC")) self.efficiency_rail.add(value, unit) else if (clusterRail(name, "PACC")) self.performance_rail.add(value, unit);
    }

    fn values(self: CpuEnergy) [4]?f64 {
        return .{ self.aggregate.value(), self.dies.value(), pair(self.efficiency, self.performance), pair(self.efficiency_rail, self.performance_rail) };
    }

    fn total(self: CpuEnergy) ?f64 {
        // Kept for arithmetic tests; runtime meters each representation alone.
        if (self.aggregate.seen) return self.aggregate.value();
        for (self.values()[1..]) |value| if (value != null) return value;
        return null;
    }
};

const GpuEnergy = struct {
    aggregate: Bucket = .{},
    dies: Bucket = .{},
    core: Bucket = .{},
    sram: Bucket = .{},

    fn add(self: *GpuEnergy, raw_name: []const u8, unit: []const u8, value: i64, pmp: bool) void {
        const name = report.unitName(raw_name);
        if (!pmp and std.mem.eql(u8, name, "GPU Energy")) {
            if (std.mem.eql(u8, raw_name, name)) self.aggregate.add(value, unit) else self.dies.add(value, unit);
        } else if (numberedUnit(name, "GPU")) self.core.add(value, unit) else if (numberedUnit(name, "GPU SRAM")) self.sram.add(value, unit);
    }

    fn values(self: GpuEnergy) [4]?f64 {
        // The core rail is required; some models omit a separate SRAM rail.
        const rail = if (self.core.value()) |value| if (self.sram.seen) value + (self.sram.value() orelse return .{ self.aggregate.value(), self.dies.value(), null, null }) else value else null;
        return .{ self.aggregate.value(), self.dies.value(), null, rail };
    }
};

fn pair(a: Bucket, b: Bucket) ?f64 {
    return (a.value() orelse return null) + (b.value() orelse return null);
}

fn numberedUnit(name: []const u8, prefix: []const u8) bool {
    if (!std.mem.startsWith(u8, name, prefix)) return false;
    for (name[prefix.len..]) |byte| if (!std.ascii.isDigit(byte)) return false;
    return true;
}

fn clusterRail(name: []const u8, prefix: []const u8) bool {
    if (!std.mem.endsWith(u8, name, "_CPU")) return false;
    return numberedUnit(name[0 .. name.len - 4], prefix);
}

fn energyJoules(value: i64, unit: []const u8) ?f64 {
    if (value < 0) return null;
    const divisor: f64 = if (std.mem.eql(u8, unit, "J")) 1 else if (std.mem.eql(u8, unit, "mJ")) 1_000 else if (std.mem.eql(u8, unit, "uJ") or std.mem.eql(u8, unit, "µJ") or std.mem.eql(u8, unit, "μJ")) 1_000_000 else if (std.mem.eql(u8, unit, "nJ")) 1_000_000_000 else return null;
    return @as(f64, @floatFromInt(value)) / divisor;
}

fn energyWatts(joules: f64, elapsed_ns: i96) ?f32 {
    if (!std.math.isFinite(joules) or joules < 0 or elapsed_ns <= 0) return null;
    const watts = joules / (@as(f64, @floatFromInt(elapsed_ns)) / std.time.ns_per_s);
    if (!std.math.isFinite(watts) or watts >= 5000) return null;
    return @floatCast(watts);
}

test "Apple CPU energy units and actual interval determine watts" {
    comptime {
        try std.testing.expectApproxEqAbs(@as(f32, 2), energyWatts(energyJoules(500, "mJ").?, std.time.ns_per_s / 4).?, 0.0001);
        try std.testing.expectApproxEqAbs(@as(f64, 1), energyJoules(1_000_000_000, "nJ").?, 0.0001);
        try std.testing.expectApproxEqAbs(@as(f64, 1), energyJoules(1_000_000, "µJ").?, 0.0001);
        try std.testing.expect(energyJoules(-1, "mJ") == null);
        try std.testing.expect(energyJoules(100, "unknown") == null);
        try std.testing.expect(energyWatts(1, 0) == null);
    }
}

test "Apple CPU power excludes other components and avoids double-counting clusters" {
    comptime {
        var energy: CpuEnergy = .{};
        energy.add("GPU Energy", "J", 100);
        energy.add("DRAM Energy", "J", 100);
        try std.testing.expect(energy.total() == null);
        energy.add("ECPU Energy", "mJ", 500);
        try std.testing.expect(energy.total() == null);
        energy.add("PCPU Energy", "mJ", 1500);
        try std.testing.expectEqual(@as(?f64, 2), energy.total());
        energy.add("CPU Energy", "mJ", 2500);
        try std.testing.expectEqual(@as(?f64, 2.5), energy.total());
        energy.add("CPU Energy", "unknown", 10);
        try std.testing.expect(energy.total() == null);
    }
}

test "Apple CPU power meters observed publications and rejects frozen-counter bursts" {
    comptime {
        var meter: Meter = .{};
        try std.testing.expect(meter.record(0, 0) == null);
        try std.testing.expect(meter.record(2, std.time.ns_per_s) == null);
        try std.testing.expect(meter.record(0, 2 * std.time.ns_per_s) == null);
        try std.testing.expectApproxEqAbs(@as(f32, 2), meter.record(4, 3 * std.time.ns_per_s).?, 0.001);
        try std.testing.expectApproxEqAbs(@as(f32, 2), meter.record(0, 4 * std.time.ns_per_s).?, 0.001);
        try std.testing.expect(meter.record(0, 7 * std.time.ns_per_s) == null);
        try std.testing.expect(meter.record(80, 20 * std.time.ns_per_s) == null);
        try std.testing.expectApproxEqAbs(@as(f32, 2), meter.record(2, 21 * std.time.ns_per_s).?, 0.001);
        try std.testing.expect(meter.record(null, 22 * std.time.ns_per_s) == null);
    }
}

test "base M1 PMP CPU rails require both clusters and exclude per-core and other rails" {
    comptime {
        var energy: CpuEnergy = .{};
        energy.addSource("ECPU", "mJ", 100, true);
        try std.testing.expect(energy.values()[3] == null);
        energy.addSource("PCPU", "mJ", 900, true);
        energy.addSource("ECORE0", "mJ", 100, true);
        energy.addSource("PCORE0", "mJ", 100, true);
        energy.addSource("PCPU_SRAM", "mJ", 100, true);
        energy.addSource("GPU", "mJ", 5000, true);
        energy.addSource("DRAM", "mJ", 5000, true);
        try std.testing.expectEqual(@as(?f64, 1), energy.values()[3]);
        // A frozen aggregate stays separate from a live cluster representation.
        var model: CpuEnergy = .{};
        model.add("CPU Energy", "mJ", 0);
        model.add("DIE0 EACC_CPU", "mJ", 100);
        model.add("DIE0 PACC0_CPU", "mJ", 900);
        model.add("DIE0 PACC0_CPU0", "mJ", 900);
        model.add("DIE0 PACC0_CPM", "mJ", 900);
        try std.testing.expectEqual(@as(?f64, 0), model.values()[0]);
        try std.testing.expectEqual(@as(?f64, 1), model.values()[3]);
    }
}

test "Apple GPU energy keeps nJ aggregate independent of mJ rails and excludes CPU" {
    comptime {
        var energy: GpuEnergy = .{};
        energy.add("GPU Energy", "nJ", 1_000_000_000, false);
        energy.add("GPU0", "mJ", 600, false);
        energy.add("GPU SRAM0", "mJ", 400, false);
        energy.add("CPU Energy", "mJ", 9000, false);
        energy.add("DRAM0", "mJ", 9000, false);
        try std.testing.expectEqual(@as(?f64, 1), energy.values()[0]);
        try std.testing.expectEqual(@as(?f64, 1), energy.values()[3]);
        var pmp: GpuEnergy = .{};
        pmp.add("DIE0 GPU", "mJ", 600, true);
        pmp.add("DIE0 GPU SRAM", "mJ", 400, true);
        pmp.add("GPU0_CORE", "mJ", 9000, true);
        pmp.add("PCPU", "mJ", 9000, true);
        try std.testing.expectEqual(@as(?f64, 1), pmp.values()[3]);
        pmp.add("GPU SRAM1", "unknown", 100, true);
        try std.testing.expect(pmp.values()[3] == null);
    }
}
