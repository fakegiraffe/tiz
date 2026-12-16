const std = @import("std");
const config = @import("config.zig");
const darwin = @import("darwin.zig");

const c = @import("libc");

/// Covers two independent samples in every graph cell up to Tiz's supported
/// 512-column history width. Sixteen configured mounts consume only 64 KiB.
pub const history_len = 1024;

pub const IoDirection = enum { none, read, write };
pub const IoMetric = enum { busy_time, throughput };
pub const IoScope = enum { device, volume };

pub const Entry = struct {
    mount_bytes: [config.max_disk_path]u8 = @splat(0),
    mount_len: u8 = 0,
    total: u64 = 0,
    used: u64 = 0,
    free: u64 = 0,
    io_usage: f32 = 0,
    io_available: bool = true,
    io_metric: IoMetric = .busy_time,
    io_scope: IoScope = .device,
    io_bytes_per_second: ?f64 = null,
    io_direction: IoDirection = .none,
    io_history: []const f32 = &.{},
    io_history_head: usize = 0,

    pub fn mount(self: *const Entry) []const u8 {
        return self.mount_bytes[0..self.mount_len];
    }

    pub fn label(self: *const Entry) []const u8 {
        const path = self.mount();
        if (std.mem.eql(u8, path, "/")) return "root";
        return std.fs.path.basename(path);
    }

    pub fn ioLabel(self: *const Entry) []const u8 {
        if (self.io_metric == .busy_time) return "I/O";
        return if (self.io_scope == .device) "Disk I/O" else "Vol I/O";
    }
};

pub const Sample = struct {
    entries: [config.max_disk_mounts]Entry = @splat(.{}),
    count: u8 = 0,

    pub fn mounted(self: *const Sample) []const Entry {
        return self.entries[0..self.count];
    }
};

const Device = struct {
    major: u32,
    minor: u32,
};

const MountRecord = struct {
    device: Device,
    source: []const u8,
};

const DiskStats = struct {
    sectors_read: u64,
    sectors_written: u64,
    io_ms: u64,
};

const State = struct {
    mounted: bool = false,
    filesystem_device: Device = .{ .major = 0, .minor = 0 },
    io_device: ?Device = null,
    previous_stats: ?DiskStats = null,
    previous_time_ns: ?i96 = null,
    history: [history_len]f32 = @splat(0),
    history_head: usize = 0,

    fn reset(self: *State) void {
        self.* = .{};
    }

    fn push(self: *State, usage: f32) void {
        self.history[self.history_head] = usage;
        self.history_head = (self.history_head + 1) % history_len;
    }
};

pub const Sampler = struct {
    states: [config.max_disk_mounts]State = @splat(.{}),
    macos_sampler: if (darwin.enabled) ?@import("macos_disk.zig").Sampler else void = if (darwin.enabled) null else {},

    pub fn deinit(self: *Sampler) void {
        if (darwin.enabled) {
            if (self.macos_sampler) |*sampler| sampler.deinit();
        }
    }

    pub fn update(self: *Sampler, io: std.Io, now_ns: i96, mounts: []const config.DiskMount) Sample {
        if (darwin.enabled) return self.updateDarwin(now_ns, mounts);
        var mount_buffer: [64 * 1024]u8 = undefined;
        const mount_data = readFile(io, "/proc/self/mountinfo", &mount_buffer) orelse return .{};
        var disk_buffer: [32 * 1024]u8 = undefined;
        const disk_data = readFile(io, "/proc/diskstats", &disk_buffer) orelse "";
        var sample: Sample = .{};

        for (mounts, 0..) |configured, index| {
            const record = findMount(mount_data, configured.path()) orelse {
                if (self.states[index].mounted) self.states[index].reset();
                continue;
            };
            const capacity = readCapacity(configured.path()) orelse continue;
            var state = &self.states[index];
            if (!state.mounted or !std.meta.eql(state.filesystem_device, record.device)) {
                state.reset();
                state.mounted = true;
                state.filesystem_device = record.device;
                state.io_device = resolveIoDevice(io, disk_data, record);
            }

            var io_usage: f32 = 0;
            var io_bytes_per_second: ?f64 = null;
            var io_direction: IoDirection = .none;
            if (state.io_device) |device| {
                if (findDiskStats(disk_data, device)) |stats| {
                    if (state.previous_stats) |previous| {
                        const previous_ns = state.previous_time_ns orelse now_ns;
                        io_bytes_per_second = diskIoBytesPerSecond(previous, stats, now_ns - previous_ns);
                        if (stats.io_ms >= previous.io_ms and now_ns > previous_ns) {
                            const elapsed_ms = @as(f64, @floatFromInt(now_ns - previous_ns)) / std.time.ns_per_ms;
                            io_usage = @floatCast(std.math.clamp(@as(f64, @floatFromInt(stats.io_ms - previous.io_ms)) / elapsed_ms, 0, 1));
                            io_direction = dominantIoDirection(previous, stats);
                        }
                    }
                    state.previous_stats = stats;
                    state.previous_time_ns = now_ns;
                }
            }
            state.push(io_usage);

            var entry = &sample.entries[sample.count];
            @memcpy(entry.mount_bytes[0..configured.path().len], configured.path());
            entry.mount_len = @intCast(configured.path().len);
            entry.total = capacity.total;
            entry.used = capacity.used;
            entry.free = capacity.free;
            entry.io_usage = io_usage;
            entry.io_bytes_per_second = io_bytes_per_second;
            entry.io_direction = io_direction;
            entry.io_history = state.history[0..];
            entry.io_history_head = state.history_head;
            sample.count += 1;
        }
        return sample;
    }

    fn updateDarwin(self: *Sampler, now_ns: i96, mounts: []const config.DiskMount) Sample {
        var mounted: [*c]c.struct_statfs = null;
        const count = c.getmntinfo(&mounted, c.MNT_NOWAIT);
        if (count <= 0 or mounted == null) return .{};
        if (self.macos_sampler == null) self.macos_sampler = @import("macos_disk.zig").Sampler.init() catch null;
        var sample: Sample = .{};
        for (mounts, 0..) |configured, slot| {
            var found = false;
            for (mounted[0..@intCast(count)]) |filesystem| {
                if (!std.mem.eql(u8, std.mem.sliceTo(&filesystem.f_mntonname, 0), configured.path())) continue;
                const capacity = readCapacity(configured.path()) orelse break;
                const state = &self.states[slot];
                if (!state.mounted) state.reset();
                state.mounted = true;
                var entry = &sample.entries[sample.count];
                @memcpy(entry.mount_bytes[0..configured.path().len], configured.path());
                entry.mount_len = @intCast(configured.path().len);
                entry.total = capacity.total;
                entry.used = capacity.used;
                entry.free = capacity.free;
                entry.io_available = false;
                entry.io_metric = .throughput;
                if (self.macos_sampler) |*sampler| {
                    const source = std.mem.sliceTo(&filesystem.f_mntfromname, 0);
                    if (sampler.update(slot, configured.path(), source, now_ns)) |activity| {
                        entry.io_available = true;
                        entry.io_scope = if (activity.physical) .device else .volume;
                        entry.io_bytes_per_second = activity.tracker.bytes_per_second;
                        entry.io_direction = switch (activity.tracker.direction) {
                            .none => .none,
                            .read => .read,
                            .write => .write,
                        };
                        entry.io_history = &activity.tracker.history;
                        entry.io_history_head = activity.tracker.head;
                    }
                }
                sample.count += 1;
                found = true;
                break;
            }
            if (!found) {
                self.states[slot].reset();
                if (self.macos_sampler) |*sampler| sampler.clear(slot);
            }
        }
        return sample;
    }
};

const Capacity = struct { total: u64, used: u64, free: u64 };

fn readCapacity(path: []const u8) ?Capacity {
    var path_z: [config.max_disk_path + 1]u8 = @splat(0);
    @memcpy(path_z[0..path.len], path);
    var stats: c.struct_statvfs = undefined;
    if (c.statvfs(path_z[0..path.len :0].ptr, &stats) != 0) return null;
    const block_size: u64 = @intCast(if (stats.f_frsize > 0) stats.f_frsize else stats.f_bsize);
    const total = std.math.mul(u64, @intCast(stats.f_blocks), block_size) catch std.math.maxInt(u64);
    const free = std.math.mul(u64, @intCast(stats.f_bfree), block_size) catch std.math.maxInt(u64);
    return .{ .total = total, .used = total -| free, .free = @min(free, total) };
}

fn findMount(data: []const u8, path: []const u8) ?MountRecord {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        const separator = std.mem.indexOf(u8, line, " - ") orelse continue;
        var fields = std.mem.tokenizeScalar(u8, line[0..separator], ' ');
        _ = fields.next() orelse continue;
        _ = fields.next() orelse continue;
        const device_text = fields.next() orelse continue;
        _ = fields.next() orelse continue;
        const mount_text = fields.next() orelse continue;
        if (!mountFieldEquals(mount_text, path)) continue;

        var trailing = std.mem.tokenizeScalar(u8, line[separator + 3 ..], ' ');
        _ = trailing.next() orelse continue;
        const source = trailing.next() orelse continue;
        return .{ .device = parseDevice(device_text) orelse continue, .source = source };
    }
    return null;
}

fn mountFieldEquals(encoded: []const u8, path: []const u8) bool {
    var source: usize = 0;
    var target: usize = 0;
    while (source < encoded.len and target < path.len) {
        var byte = encoded[source];
        if (byte == '\\' and source + 3 < encoded.len and
            encoded[source + 1] >= '0' and encoded[source + 1] <= '7' and
            encoded[source + 2] >= '0' and encoded[source + 2] <= '7' and
            encoded[source + 3] >= '0' and encoded[source + 3] <= '7')
        {
            byte = (encoded[source + 1] - '0') * 64 + (encoded[source + 2] - '0') * 8 + encoded[source + 3] - '0';
            source += 4;
        } else {
            source += 1;
        }
        if (byte != path[target]) return false;
        target += 1;
    }
    return source == encoded.len and target == path.len;
}

fn parseDevice(value: []const u8) ?Device {
    const separator = std.mem.indexOfScalar(u8, value, ':') orelse return null;
    return .{
        .major = std.fmt.parseInt(u32, value[0..separator], 10) catch return null,
        .minor = std.fmt.parseInt(u32, value[separator + 1 ..], 10) catch return null,
    };
}

fn resolveIoDevice(io: std.Io, disk_data: []const u8, mount: MountRecord) ?Device {
    if (findDiskStats(disk_data, mount.device) != null) return mount.device;
    const source_name = std.fs.path.basename(mount.source);
    if (findDeviceByName(disk_data, source_name)) |device| return device;
    if (!std.mem.startsWith(u8, mount.source, "/dev/mapper/")) return null;

    var index: usize = 0;
    while (index < 64) : (index += 1) {
        var path_buffer: [96]u8 = undefined;
        const path = std.fmt.bufPrint(&path_buffer, "/sys/class/block/dm-{d}/dm/name", .{index}) catch continue;
        var name_buffer: [128]u8 = undefined;
        const name = readFile(io, path, &name_buffer) orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, name, " \t\r\n"), source_name)) continue;
        var device_name_buffer: [24]u8 = undefined;
        const device_name = std.fmt.bufPrint(&device_name_buffer, "dm-{d}", .{index}) catch return null;
        return findDeviceByName(disk_data, device_name);
    }
    return null;
}

fn findDeviceByName(data: []const u8, wanted: []const u8) ?Device {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        const major = std.fmt.parseInt(u32, fields.next() orelse continue, 10) catch continue;
        const minor = std.fmt.parseInt(u32, fields.next() orelse continue, 10) catch continue;
        const name = fields.next() orelse continue;
        if (std.mem.eql(u8, name, wanted)) return .{ .major = major, .minor = minor };
    }
    return null;
}

fn findDiskStats(data: []const u8, wanted: Device) ?DiskStats {
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        const major = std.fmt.parseInt(u32, fields.next() orelse continue, 10) catch continue;
        const minor = std.fmt.parseInt(u32, fields.next() orelse continue, 10) catch continue;
        if (major != wanted.major or minor != wanted.minor) continue;
        _ = fields.next() orelse return null;
        _ = fields.next() orelse return null; // reads completed
        _ = fields.next() orelse return null; // reads merged
        const sectors_read = std.fmt.parseInt(u64, fields.next() orelse return null, 10) catch return null;
        _ = fields.next() orelse return null; // milliseconds reading
        _ = fields.next() orelse return null; // writes completed
        _ = fields.next() orelse return null; // writes merged
        const sectors_written = std.fmt.parseInt(u64, fields.next() orelse return null, 10) catch return null;
        _ = fields.next() orelse return null; // milliseconds writing
        _ = fields.next() orelse return null; // I/O currently in progress
        const io_ms = std.fmt.parseInt(u64, fields.next() orelse return null, 10) catch return null;
        return .{ .sectors_read = sectors_read, .sectors_written = sectors_written, .io_ms = io_ms };
    }
    return null;
}

fn dominantIoDirection(previous: DiskStats, current: DiskStats) IoDirection {
    if (current.sectors_read < previous.sectors_read or current.sectors_written < previous.sectors_written) return .none;
    const read_delta = current.sectors_read - previous.sectors_read;
    const write_delta = current.sectors_written - previous.sectors_written;
    if (read_delta > write_delta) return .read;
    if (write_delta > read_delta) return .write;
    return .none;
}

fn diskIoBytesPerSecond(previous: DiskStats, current: DiskStats, elapsed_ns: i96) ?f64 {
    if (elapsed_ns <= 0 or current.sectors_read < previous.sectors_read or current.sectors_written < previous.sectors_written) return null;
    const sectors = @as(f64, @floatFromInt(current.sectors_read - previous.sectors_read)) +
        @as(f64, @floatFromInt(current.sectors_written - previous.sectors_written));
    const elapsed_seconds = @as(f64, @floatFromInt(elapsed_ns)) / std.time.ns_per_s;
    // Linux diskstats sector counters use 512-byte sectors regardless of the
    // device's logical or physical block size.
    return sectors * 512.0 / elapsed_seconds;
}

fn readFile(io: std.Io, path: []const u8, buffer: []u8) ?[]const u8 {
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
    defer file.close(io);
    const length = file.readPositionalAll(io, buffer, 0) catch return null;
    if (length == buffer.len) return null;
    return buffer[0..length];
}

test "mount filtering is exact and decodes mountinfo escapes" {
    const data =
        "10 1 8:1 / / rw - ext4 /dev/sda1 rw\n" ++
        "11 1 8:2 / /boot rw - ext4 /dev/sda2 rw\n" ++
        "12 1 8:3 / /mnt/my\\040disk rw - ext4 /dev/sda3 rw\n";
    try std.testing.expectEqual(Device{ .major = 8, .minor = 1 }, findMount(data, "/").?.device);
    try std.testing.expectEqualStrings("/dev/sda2", findMount(data, "/boot").?.source);
    try std.testing.expect(findMount(data, "/mnt") == null);
    try std.testing.expect(findMount(data, "/mnt/my disk") != null);
}

test "diskstats extracts IO time and read-write counters" {
    const data = " 259 1 nvme0n1p1 2 0 8 1 3 0 16 2 0 37 40 0 0 0 0 0 0\n";
    const device: Device = .{ .major = 259, .minor = 1 };
    try std.testing.expectEqual(DiskStats{ .sectors_read = 8, .sectors_written = 16, .io_ms = 37 }, findDiskStats(data, device).?);
    try std.testing.expectEqual(device, findDeviceByName(data, "nvme0n1p1").?);
}

test "disk direction follows the dominant sector delta" {
    const previous: DiskStats = .{ .sectors_read = 100, .sectors_written = 200, .io_ms = 30 };
    try std.testing.expectEqual(IoDirection.read, dominantIoDirection(previous, .{ .sectors_read = 180, .sectors_written = 220, .io_ms = 40 }));
    try std.testing.expectEqual(IoDirection.write, dominantIoDirection(previous, .{ .sectors_read = 110, .sectors_written = 260, .io_ms = 40 }));
    try std.testing.expectEqual(IoDirection.none, dominantIoDirection(previous, .{ .sectors_read = 120, .sectors_written = 220, .io_ms = 40 }));
    try std.testing.expectEqual(IoDirection.none, dominantIoDirection(previous, .{ .sectors_read = 90, .sectors_written = 220, .io_ms = 40 }));
    try std.testing.expectEqual(@as(?f64, 25_600), diskIoBytesPerSecond(previous, .{ .sectors_read = 180, .sectors_written = 220, .io_ms = 40 }, 2 * std.time.ns_per_s));
    try std.testing.expectEqual(@as(?f64, null), diskIoBytesPerSecond(previous, .{ .sectors_read = 90, .sectors_written = 220, .io_ms = 40 }, std.time.ns_per_s));
}
