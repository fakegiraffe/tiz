const std = @import("std");
const darwin = @import("darwin.zig");

pub const Stats = struct {
    total: u64,
    used: u64,
    available: u64,
    cached: u64,
    free: u64,
    compressed: u64,
    swap_total: u64,
    swap_used: u64,
    swap_free: u64,
};

pub const page_history_len = 1024;
const page_scale_floor: f64 = 64 * 1024;

pub const PageActivity = struct {
    page_in_bytes_per_second: f64,
    page_out_bytes_per_second: f64,
    page_in_history: []const f64,
    page_out_history: []const f64,
    history_head: usize,
};

const PageCounters = struct {
    page_in_kib: u64,
    page_out_kib: u64,
};

pub const Sampler = struct {
    previous_counters: ?PageCounters = null,
    previous_time_ns: ?i96 = null,
    page_in_rate: f64 = 0,
    page_out_rate: f64 = 0,
    page_in_history: [page_history_len]f64 = @splat(0),
    page_out_history: [page_history_len]f64 = @splat(0),
    history_head: usize = 0,
    scale: f64 = page_scale_floor,
    activity_available: bool = false,

    pub fn update(self: *Sampler, io: std.Io, now_ns: i96, page_activity: bool) ?Stats {
        const stats = read(io) orelse return null;
        if (page_activity) {
            if (readPageCounters(io)) |counters| self.recordPageActivity(counters, now_ns);
        } else {
            self.resetPageActivity();
        }
        return stats;
    }

    pub fn activity(self: *const Sampler) ?PageActivity {
        if (!self.activity_available) return null;
        return .{
            .page_in_bytes_per_second = self.page_in_rate,
            .page_out_bytes_per_second = self.page_out_rate,
            .page_in_history = self.page_in_history[0..],
            .page_out_history = self.page_out_history[0..],
            .history_head = self.history_head,
        };
    }

    pub fn resetPageActivity(self: *Sampler) void {
        self.previous_counters = null;
        self.previous_time_ns = null;
        self.page_in_rate = 0;
        self.page_out_rate = 0;
        @memset(&self.page_in_history, 0);
        @memset(&self.page_out_history, 0);
        self.history_head = 0;
        self.scale = page_scale_floor;
        self.activity_available = false;
    }

    fn recordPageActivity(self: *Sampler, counters: PageCounters, now_ns: i96) void {
        if (self.previous_counters) |previous| {
            const previous_time = self.previous_time_ns orelse now_ns;
            if (now_ns > previous_time) {
                const elapsed = now_ns - previous_time;
                self.page_in_rate = counterRate(counters.page_in_kib, previous.page_in_kib, elapsed);
                self.page_out_rate = counterRate(counters.page_out_kib, previous.page_out_kib, elapsed);
                const seconds = @as(f64, @floatFromInt(elapsed)) / std.time.ns_per_s;
                const decay = 1.0 - @min(seconds * 0.05, 0.5);
                self.scale = @max(page_scale_floor, @max(self.page_in_rate, self.page_out_rate), self.scale * decay);
            }
        }

        self.page_in_history[self.history_head] = self.page_in_rate / self.scale;
        self.page_out_history[self.history_head] = self.page_out_rate / self.scale;
        self.history_head = (self.history_head + 1) % page_history_len;
        self.previous_counters = counters;
        self.previous_time_ns = now_ns;
        self.activity_available = true;
    }
};

pub fn read(io: std.Io) ?Stats {
    if (darwin.enabled) return readDarwin();
    const file = std.Io.Dir.openFileAbsolute(io, "/proc/meminfo", .{}) catch return null;
    defer file.close(io);

    var buffer: [64 * 1024]u8 = undefined;
    const length = file.readPositionalAll(io, &buffer, 0) catch return null;
    if (length == buffer.len) return null;
    const meminfo = buffer[0..length];
    var result = parseMeminfo(meminfo) orelse return null;
    result.compressed = combinedCompressed(
        result.used,
        result.compressed,
        readZswapCompressed(io, meminfo),
        readZramCompressed(io),
    );
    return result;
}

fn parseMeminfo(data: []const u8) ?Stats {
    var total: u64 = 0;
    var available: u64 = 0;
    var cached: u64 = 0;
    var free: u64 = 0;
    var swap_total: u64 = 0;
    var swap_free: u64 = 0;
    var compressed: u64 = 0;

    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        const separator = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const key = line[0..separator];
        const value = parseKilobytes(line[separator + 1 ..]) orelse continue;
        if (std.mem.eql(u8, key, "MemTotal")) total = value else if (std.mem.eql(u8, key, "MemAvailable")) available = value else if (std.mem.eql(u8, key, "Cached")) cached = value else if (std.mem.eql(u8, key, "MemFree")) free = value else if (std.mem.eql(u8, key, "SwapTotal")) swap_total = value else if (std.mem.eql(u8, key, "SwapFree")) swap_free = value else if (std.mem.eql(u8, key, "Compressed")) compressed = value;
    }
    if (total == 0) return null;

    return .{
        .total = total,
        .used = total -| available,
        .available = available,
        .cached = cached,
        .free = free,
        .compressed = compressed,
        .swap_total = swap_total,
        .swap_used = swap_total -| swap_free,
        .swap_free = swap_free,
    };
}

fn parseKilobytes(value: []const u8) ?u64 {
    var fields = std.mem.tokenizeAny(u8, value, " \t\r");
    const amount = std.fmt.parseInt(u64, fields.next() orelse return null, 10) catch return null;
    return std.math.mul(u64, amount, 1024) catch null;
}

fn readPageCounters(io: std.Io) ?PageCounters {
    if (darwin.enabled) {
        const vm = darwinVm() orelse return null;
        const page_kib: u64 = std.heap.pageSize() / 1024;
        return .{ .page_in_kib = vm.pageins *| page_kib, .page_out_kib = vm.pageouts *| page_kib };
    }
    const file = std.Io.Dir.openFileAbsolute(io, "/proc/vmstat", .{}) catch return null;
    defer file.close(io);
    var buffer: [32 * 1024]u8 = undefined;
    const length = file.readPositionalAll(io, &buffer, 0) catch return null;
    if (length == buffer.len) return null;
    return parsePageCounters(buffer[0..length]);
}

fn darwinVm() ?darwin.c.vm_statistics64_data_t {
    const c = darwin.c;
    const host = c.mach_host_self();
    defer _ = c.mach_port_deallocate(c.mach_task_self_, host);
    var vm: c.vm_statistics64_data_t = undefined;
    var count: c.mach_msg_type_number_t = c.HOST_VM_INFO64_COUNT;
    if (c.host_statistics64(host, c.HOST_VM_INFO64, @ptrCast(&vm), &count) != c.KERN_SUCCESS) return null;
    return vm;
}

fn readDarwin() ?Stats {
    const c = darwin.c;
    const total = darwin.sysctlValue(u64, "hw.memsize") orelse return null;
    const vm = darwinVm() orelse return null;
    var result = darwinMemoryPages(total, std.heap.pageSize(), vm.free_count, vm.inactive_count, vm.compressor_page_count);
    const swap = darwin.sysctlValue(c.struct_xsw_usage, "vm.swapusage");
    if (swap) |value| {
        result.swap_total = value.xsu_total;
        result.swap_used = value.xsu_used;
        result.swap_free = value.xsu_avail;
    }
    return result;
}

fn darwinMemoryPages(total: u64, page: u64, free_pages: u64, inactive_pages: u64, compressor_pages: u64) Stats {
    // Free + inactive is a reclaimable-memory estimate, not Linux MemAvailable
    // or Activity Monitor's pressure metric. The compressed segment represents
    // physical compressor occupancy, not the original uncompressed page count.
    const free = @min(total, free_pages *| page);
    const cached = @min(total - free, inactive_pages *| page);
    const available = free + cached;
    const compressed = @min(total - available, compressor_pages *| page);
    return .{
        .total = total,
        .used = total - available,
        .available = available,
        .cached = cached,
        .free = free,
        .compressed = compressed,
        .swap_total = 0,
        .swap_used = 0,
        .swap_free = 0,
    };
}

test "Darwin memory uses the native page size and physical compression" {
    const stats = darwinMemoryPages(16 * 16384, 16384, 2, 3, 4);
    try std.testing.expectEqual(@as(u64, 11 * 16384), stats.used);
    try std.testing.expectEqual(@as(u64, 5 * 16384), stats.available);
    try std.testing.expectEqual(@as(u64, 4 * 16384), stats.compressed);
    const inconsistent = darwinMemoryPages(1024, 16384, std.math.maxInt(u64), 10, 10);
    try std.testing.expectEqual(@as(u64, 0), inconsistent.used);
    try std.testing.expectEqual(@as(u64, 0), inconsistent.compressed);
}

fn parsePageCounters(data: []const u8) ?PageCounters {
    var page_in: ?u64 = null;
    var page_out: ?u64 = null;
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        const key = fields.next() orelse continue;
        if (std.mem.eql(u8, key, "pgpgin")) {
            page_in = std.fmt.parseInt(u64, fields.next() orelse return null, 10) catch return null;
        } else if (std.mem.eql(u8, key, "pgpgout")) {
            page_out = std.fmt.parseInt(u64, fields.next() orelse return null, 10) catch return null;
        }
        if (page_in != null and page_out != null) break;
    }
    return .{ .page_in_kib = page_in orelse return null, .page_out_kib = page_out orelse return null };
}

fn counterRate(current: u64, previous: u64, elapsed_ns: i96) f64 {
    if (current < previous or elapsed_ns <= 0) return 0;
    const seconds = @as(f64, @floatFromInt(elapsed_ns)) / std.time.ns_per_s;
    return @as(f64, @floatFromInt(current - previous)) * 1024.0 / seconds;
}

fn readZswapCompressed(io: std.Io, meminfo: []const u8) u64 {
    if (parseZswapCompressed(meminfo)) |value| return value;

    var buffer: [64]u8 = undefined;
    const value = readText(io, "/sys/kernel/debug/zswap/pool_total_size", &buffer) orelse return 0;
    return std.fmt.parseInt(u64, value, 10) catch 0;
}

fn parseZswapCompressed(meminfo: []const u8) ?u64 {
    var lines = std.mem.splitScalar(u8, meminfo, '\n');
    while (lines.next()) |line| {
        const separator = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        if (std.mem.eql(u8, line[0..separator], "Zswap"))
            return parseKilobytes(line[separator + 1 ..]);
    }
    return null;
}

fn combinedCompressed(used: u64, fallback: u64, zswap: u64, zram: u64) u64 {
    return @min(used, (if (zswap > 0) zswap else fallback) +| zram);
}

fn readZramCompressed(io: std.Io) u64 {
    var total: u64 = 0;
    var device: usize = 0;
    while (device < 32) : (device += 1) {
        var path_buffer: [128]u8 = undefined;
        const path = std.fmt.bufPrint(&path_buffer, "/sys/block/zram{d}/mm_stat", .{device}) catch continue;
        var text_buffer: [256]u8 = undefined;
        const text = readText(io, path, &text_buffer) orelse break;
        var fields = std.mem.tokenizeAny(u8, text, " \t\r\n");
        _ = fields.next() orelse continue; // uncompressed size
        const compressed = std.fmt.parseInt(u64, fields.next() orelse continue, 10) catch continue;
        total +|= compressed;
    }
    return total;
}

fn readText(io: std.Io, path: []const u8, buffer: []u8) ?[]const u8 {
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
    defer file.close(io);
    const length = file.readPositionalAll(io, buffer, 0) catch return null;
    if (length == buffer.len) return null;
    return std.mem.trim(u8, buffer[0..length], " \t\r\n");
}

test "parse Linux memory statistics" {
    const stats = parseMeminfo(
        \\MemTotal:       65536 kB
        \\MemFree:         4096 kB
        \\MemAvailable:   40000 kB
        \\Cached:         32000 kB
        \\SwapTotal:      16384 kB
        \\SwapFree:       12288 kB
        \\Compressed:       256 kB
    ).?;
    try std.testing.expectEqual(@as(u64, 65_536 * 1024), stats.total);
    try std.testing.expectEqual(@as(u64, 25_536 * 1024), stats.used);
    try std.testing.expectEqual(@as(u64, 256 * 1024), stats.compressed);
    try std.testing.expectEqual(@as(u64, 4096 * 1024), stats.swap_used);
}

test "parse zswap compressed size, not original size" {
    const meminfo =
        \\Zswap:             512 kB
        \\Zswapped:         2048 kB
    ;
    try std.testing.expectEqual(@as(u64, 512 * 1024), parseZswapCompressed(meminfo).?);
}

test "combine zswap and zram compressed memory" {
    try std.testing.expectEqual(
        @as(u64, 768 * 1024),
        combinedCompressed(4096 * 1024, 128 * 1024, 512 * 1024, 256 * 1024),
    );
    try std.testing.expectEqual(
        @as(u64, 384 * 1024),
        combinedCompressed(4096 * 1024, 128 * 1024, 0, 256 * 1024),
    );
}

test "parse page input and output counters" {
    const counters = parsePageCounters(
        \\pgfault 10
        \\pgpgin 1024
        \\pgpgout 2048
    ).?;
    try std.testing.expectEqual(@as(u64, 1024), counters.page_in_kib);
    try std.testing.expectEqual(@as(u64, 2048), counters.page_out_kib);
}

test "page activity records rates with stable normalized history" {
    var sampler: Sampler = .{};
    sampler.recordPageActivity(.{ .page_in_kib = 100, .page_out_kib = 200 }, 0);
    sampler.recordPageActivity(.{ .page_in_kib = 1124, .page_out_kib = 712 }, std.time.ns_per_s);
    const activity = sampler.activity().?;
    try std.testing.expectApproxEqAbs(@as(f64, 1024 * 1024), activity.page_in_bytes_per_second, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 512 * 1024), activity.page_out_bytes_per_second, 0.001);
    try std.testing.expectEqual(@as(usize, 2), activity.history_head);
    try std.testing.expectApproxEqAbs(@as(f64, 1), activity.page_in_history[1], 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), activity.page_out_history[1], 0.001);

    sampler.recordPageActivity(.{ .page_in_kib = 1124, .page_out_kib = 4808 }, 2 * std.time.ns_per_s);
    const after_larger_spike = sampler.activity().?;
    try std.testing.expectApproxEqAbs(@as(f64, 1), after_larger_spike.page_in_history[1], 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), after_larger_spike.page_out_history[1], 0.001);
}
