//! Darwin disk activity: resolve mounted volumes through Disk Arbitration and
//! walk their real IOService ancestry. Never infer physical disks from BSD IDs.
const std = @import("std");
const config = @import("config.zig");
const core = @import("macos_iokit.zig");
const darwin = @import("darwin.zig");
const Ref = core.Ref;
pub const history_len = 1024;
const max_devices = 8;
const scale_floor: f64 = 1024 * 1024;

pub const Counters = struct { read: u64, written: u64 };

pub const Tracker = struct {
    previous: ?Counters = null,
    previous_ns: ?i96 = null,
    bytes_per_second: ?f64 = null,
    direction: enum { none, read, write } = .none,
    scale: f64 = scale_floor,
    history: [history_len]f32 = @splat(0),
    head: usize = 0,

    pub fn record(self: *Tracker, counters: Counters, now_ns: i96) void {
        self.bytes_per_second = null;
        self.direction = .none;
        if (self.previous) |previous| {
            const elapsed = now_ns - (self.previous_ns orelse now_ns);
            if (counters.read < previous.read or counters.written < previous.written) {
                self.* = .{};
            } else if (elapsed > 0) {
                const read = counters.read - previous.read;
                const written = counters.written - previous.written;
                const seconds = @as(f64, @floatFromInt(elapsed)) / std.time.ns_per_s;
                const rate = (@as(f64, @floatFromInt(read)) + @as(f64, @floatFromInt(written))) / seconds;
                self.bytes_per_second = rate;
                self.direction = if (read > written) .read else if (written > read) .write else .none;
                self.scale = @max(scale_floor, rate * 1.05, self.scale * (1 - @min(seconds * 0.05, 0.5)));
            }
        }
        self.history[self.head] = @floatCast(std.math.clamp((self.bytes_per_second orelse 0) / self.scale, 0, 1));
        self.head = (self.head + 1) % history_len;
        self.previous = counters;
        self.previous_ns = now_ns;
    }
};

const Device = struct { service: u32 = 0, registry_id: u64 = 0 };
const State = struct {
    source: [128]u8 = @splat(0),
    source_len: usize = 0,
    devices: [max_devices]Device = @splat(.{}),
    count: usize = 0,
    physical: bool = false,
    retry_ns: i96 = 0,
    tracker: Tracker = .{},
};

pub const Activity = struct {
    tracker: *const Tracker,
    physical: bool,
};

const Key = enum { statistics, read, written, volume_read, volume_written, volume_source };
const key_names = [_][:0]const u8{
    "Statistics",                   "Bytes (Read)",                  "Bytes (Write)",
    "Bytes read from block device", "Bytes written to block device", "VolGroupMntFromName",
};

pub const Sampler = struct {
    foundation: core.Foundation,
    library: std.DynLib,
    arbitration: std.DynLib,
    session: Ref = null,
    keys: [key_names.len]Ref = @splat(null),
    states: [config.max_disk_mounts]State = @splat(.{}),
    matching: *const fn ([*:0]const u8) callconv(.c) Ref,
    bsd_matching: *const fn (u32, u32, [*:0]const u8) callconv(.c) Ref,
    service: *const fn (u32, Ref) callconv(.c) u32,
    services: *const fn (u32, Ref, *u32) callconv(.c) c_int,
    next: *const fn (u32) callconv(.c) u32,
    retain: *const fn (u32) callconv(.c) c_int,
    release: *const fn (u32) callconv(.c) c_int,
    conforms: *const fn (u32, [*:0]const u8) callconv(.c) u32,
    ancestors: *const fn (u32, [*:0]const u8, u32, *u32) callconv(.c) c_int,
    registry_id: *const fn (u32, *u64) callconv(.c) c_int,
    property: *const fn (u32, Ref, Ref, u32) callconv(.c) Ref,
    file_url: *const fn (Ref, [*]const u8, c_long, u8) callconv(.c) Ref,
    create_session: *const fn (Ref) callconv(.c) Ref,
    volume_disk: *const fn (Ref, Ref, Ref) callconv(.c) Ref,
    disk_media: *const fn (Ref) callconv(.c) u32,

    pub fn init() !Sampler {
        var foundation = try core.Foundation.init();
        errdefer foundation.library.close();
        var library = try std.DynLib.open("/System/Library/Frameworks/IOKit.framework/IOKit");
        errdefer library.close();
        var arbitration = try std.DynLib.open("/System/Library/Frameworks/DiskArbitration.framework/DiskArbitration");
        errdefer arbitration.close();
        var result: Sampler = .{
            .foundation = foundation,
            .library = library,
            .arbitration = arbitration,
            .matching = try symbol(&library, @FieldType(Sampler, "matching"), "IOServiceMatching"),
            .bsd_matching = try symbol(&library, @FieldType(Sampler, "bsd_matching"), "IOBSDNameMatching"),
            .service = try symbol(&library, @FieldType(Sampler, "service"), "IOServiceGetMatchingService"),
            .services = try symbol(&library, @FieldType(Sampler, "services"), "IOServiceGetMatchingServices"),
            .next = try symbol(&library, @FieldType(Sampler, "next"), "IOIteratorNext"),
            .retain = try symbol(&library, @FieldType(Sampler, "retain"), "IOObjectRetain"),
            .release = try symbol(&library, @FieldType(Sampler, "release"), "IOObjectRelease"),
            .conforms = try symbol(&library, @FieldType(Sampler, "conforms"), "IOObjectConformsTo"),
            .ancestors = try symbol(&library, @FieldType(Sampler, "ancestors"), "IORegistryEntryCreateIterator"),
            .registry_id = try symbol(&library, @FieldType(Sampler, "registry_id"), "IORegistryEntryGetRegistryEntryID"),
            .property = try symbol(&library, @FieldType(Sampler, "property"), "IORegistryEntryCreateCFProperty"),
            .file_url = try symbol(&foundation.library, @FieldType(Sampler, "file_url"), "CFURLCreateFromFileSystemRepresentation"),
            .create_session = try symbol(&arbitration, @FieldType(Sampler, "create_session"), "DASessionCreate"),
            .volume_disk = try symbol(&arbitration, @FieldType(Sampler, "volume_disk"), "DADiskCreateFromVolumePath"),
            .disk_media = try symbol(&arbitration, @FieldType(Sampler, "disk_media"), "DADiskCopyIOMedia"),
        };
        errdefer result.releaseResources();
        for (key_names, 0..) |name, index|
            result.keys[index] = foundation.string(null, name, 0x08000100) orelse return error.DiskPropertyUnavailable;
        result.session = result.create_session(null) orelse return error.DiskSessionUnavailable;
        return result;
    }

    pub fn clear(self: *Sampler, slot: usize) void {
        const state = &self.states[slot];
        for (state.devices[0..state.count]) |device| _ = self.release(device.service);
        state.* = .{};
    }

    fn releaseResources(self: *Sampler) void {
        for (0..self.states.len) |slot| self.clear(slot);
        if (self.session) |session| self.foundation.release(session);
        for (self.keys) |key| if (key != null) self.foundation.release(key);
    }

    pub fn deinit(self: *Sampler) void {
        self.releaseResources();
        self.arbitration.close();
        self.library.close();
        self.foundation.library.close();
    }

    pub fn update(self: *Sampler, slot: usize, mount: []const u8, source: []const u8, now_ns: i96) ?Activity {
        if (!std.mem.startsWith(u8, source, "/dev/") or source.len >= 128) return null;
        var state = &self.states[slot];
        if (!std.mem.eql(u8, state.source[0..state.source_len], source)) {
            self.clear(slot);
            @memcpy(state.source[0..source.len], source);
            state.source_len = source.len;
        }
        if (state.count == 0) {
            if (now_ns < state.retry_ns) return null;
            state.retry_ns = now_ns + 5 * std.time.ns_per_s;
            if (!self.resolve(state, mount, source)) return null;
        }
        var totals: Counters = .{ .read = 0, .written = 0 };
        for (state.devices[0..state.count]) |device| {
            const counters = self.readCounters(device.service, state.physical) orelse {
                self.clear(slot);
                return null;
            };
            totals.read +|= counters.read;
            totals.written +|= counters.written;
        }
        state.tracker.record(totals, now_ns);
        return .{ .tracker = &state.tracker, .physical = state.physical };
    }

    /// Dedicated root-filesystem activity for the macOS Pressure estimate.
    /// This uses slot zero in its own sampler, independently of Disk visibility.
    pub fn updateRoot(self: *Sampler, now_ns: i96) ?Activity {
        var filesystem: darwin.c.struct_statfs = undefined;
        if (darwin.c.statfs("/", &filesystem) != 0) {
            self.clear(0);
            return null;
        }
        const source = std.mem.sliceTo(&filesystem.f_mntfromname, 0);
        return self.update(0, "/", source, now_ns) orelse {
            self.clear(0);
            return null;
        };
    }

    fn number(self: *const Sampler, dictionary: Ref, key: Key) ?u64 {
        const value = self.foundation.numberValue(self.foundation.dictionary_get(dictionary, self.keys[@backingInt(key)])) orelse return null;
        return if (value >= 0) @intCast(value) else null;
    }

    fn readCounters(self: *const Sampler, entry: u32, physical: bool) ?Counters {
        const statistics = self.property(entry, self.keys[@backingInt(Key.statistics)], null, 0) orelse return null;
        defer self.foundation.release(statistics);
        if (self.foundation.type_id(statistics) != self.foundation.dictionary_type()) return null;
        return .{
            .read = self.number(statistics, if (physical) .read else .volume_read) orelse return null,
            .written = self.number(statistics, if (physical) .written else .volume_written) orelse return null,
        };
    }

    fn mediaForMount(self: *const Sampler, mount: []const u8, source: []const u8) u32 {
        if (self.file_url(null, mount.ptr, @intCast(mount.len), 1)) |url| {
            defer self.foundation.release(url);
            if (self.volume_disk(null, self.session, url)) |volume| {
                defer self.foundation.release(volume);
                const media = self.disk_media(volume);
                if (media != 0) return media;
            }
        }
        var bsd: [128]u8 = @splat(0);
        @memcpy(bsd[0 .. source.len - 5], source[5..]);
        if (self.bsd_matching(0, 0, @ptrCast(&bsd))) |matching| {
            const media = self.service(0, matching); // consumes matching
            if (media != 0) return media;
        }
        // Sealed root snapshots may be named by VolGroupMntFromName on the
        // base volume instead of owning an IOMedia with the snapshot BSD name.
        const matching = self.matching("IOMedia") orelse return 0;
        var iterator: u32 = 0;
        if (self.services(0, matching, &iterator) != 0) return 0;
        defer _ = self.release(iterator);
        var visited: usize = 0;
        while (visited < 512) : (visited += 1) {
            const media = self.next(iterator);
            if (media == 0) break;
            var keep = false;
            defer if (!keep) {
                _ = self.release(media);
            };
            const raw = self.property(media, self.keys[@backingInt(Key.volume_source)], null, 0) orelse continue;
            defer self.foundation.release(raw);
            if (self.foundation.type_id(raw) != self.foundation.string_type()) continue;
            var buffer: [256]u8 = undefined;
            if (self.foundation.get_string(raw, &buffer, buffer.len, 0x08000100) == 0) continue;
            if (std.mem.eql(u8, std.mem.sliceTo(&buffer, 0), source)) {
                keep = true;
                return media;
            }
        }
        return 0;
    }

    fn resolve(self: *Sampler, state: *State, mount: []const u8, source: []const u8) bool {
        const media = self.mediaForMount(mount, source);
        if (media == 0) return false;
        defer _ = self.release(media);
        var fallback: u32 = 0;
        defer if (fallback != 0) {
            _ = self.release(fallback);
        };
        if (self.readCounters(media, false) != null and self.retain(media) == 0) fallback = media;

        var iterator: u32 = 0;
        // kIORegistryIterateRecursively | kIORegistryIterateParents.
        var complete = false;
        if (self.ancestors(media, "IOService", 3, &iterator) == 0) {
            defer _ = self.release(iterator);
            var visited: usize = 0;
            while (visited < 512) : (visited += 1) {
                const parent = self.next(iterator);
                if (parent == 0) {
                    complete = true;
                    break;
                }
                var keep = false;
                defer if (!keep) {
                    _ = self.release(parent);
                };
                if (fallback == 0 and self.readCounters(parent, false) != null and self.retain(parent) == 0) fallback = parent;
                if (self.conforms(parent, "IOBlockStorageDriver") == 0) continue;
                if (self.readCounters(parent, true) == null) break;
                var id: u64 = 0;
                if (self.registry_id(parent, &id) != 0) break;
                var duplicate = false;
                for (state.devices[0..state.count]) |device| if (device.registry_id == id) {
                    duplicate = true;
                };
                if (duplicate) continue;
                if (state.count == state.devices.len) {
                    for (state.devices[0..state.count]) |device| _ = self.release(device.service);
                    state.count = 0;
                    return false; // never show a partial backing-store total
                }
                state.devices[state.count] = .{ .service = parent, .registry_id = id };
                state.count += 1;
                keep = true;
            }
        }
        if (!complete) {
            for (state.devices[0..state.count]) |device| _ = self.release(device.service);
            state.count = 0;
        }
        if (state.count > 0) {
            state.physical = true;
            return true;
        }
        if (fallback != 0) {
            state.devices[0] = .{ .service = fallback };
            state.count = 1;
            state.physical = false;
            fallback = 0;
            return true;
        }
        return false;
    }
};

fn symbol(library: *std.DynLib, comptime T: type, name: [:0]const u8) !T {
    return library.lookup(T, name) orelse error.DiskFrameworkSymbolUnavailable;
}

test "macOS disk rates use actual elapsed time and preserve captured history" {
    var tracker: Tracker = .{};
    tracker.record(.{ .read = 100, .written = 200 }, 0);
    try std.testing.expect(tracker.bytes_per_second == null);
    tracker.record(.{ .read = 100 + 2 * 1024 * 1024, .written = 200 }, 2 * std.time.ns_per_s);
    try std.testing.expectApproxEqAbs(@as(f64, 1024 * 1024), tracker.bytes_per_second.?, 0.001);
    try std.testing.expect(tracker.direction == .read);
    const old_height = tracker.history[1];
    tracker.record(.{ .read = 100 + 2 * 1024 * 1024, .written = 200 + 20 * 1024 * 1024 }, 3 * std.time.ns_per_s);
    try std.testing.expect(tracker.direction == .write);
    try std.testing.expectEqual(old_height, tracker.history[1]);
}

test "macOS disk counter reset and non-advancing clocks cannot create spikes" {
    var tracker: Tracker = .{};
    tracker.record(.{ .read = 100, .written = 200 }, 0);
    tracker.record(.{ .read = 101, .written = 201 }, 0);
    try std.testing.expect(tracker.bytes_per_second == null);
    tracker.record(.{ .read = 1, .written = 1 }, std.time.ns_per_s);
    try std.testing.expect(tracker.bytes_per_second == null);
    try std.testing.expectEqual(@as(usize, 1), tracker.head);
    tracker.record(.{ .read = 1, .written = 1 }, 2 * std.time.ns_per_s);
    try std.testing.expectEqual(@as(?f64, 0), tracker.bytes_per_second);
    try std.testing.expect(tracker.direction == .none);
}
