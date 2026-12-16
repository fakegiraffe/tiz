const std = @import("std");
const builtin = @import("builtin");

const success: c_int = 0;
const name_buffer_size = 64;
const max_path_length = 256;
const max_intel_gts = 8;
const max_intel_memory_regions = 8;
const intel_xe_frequency_attribute = "cur_freq";
const drm_command_base = 0x40;
const drm_xe_device_query_memory_regions = 1;
const drm_xe_memory_class_system: u16 = 0;
const cap_sys_admin = 21;
const cap_perfmon = 38;
const graphics_clock: c_int = 0;
const memory_clock: c_int = 2;
const gpu_temperature: c_int = 0;

const Device = ?*anyopaque;
const Utilization = extern struct { gpu: c_uint, memory: c_uint };
const Memory = extern struct { total: c_ulonglong, free: c_ulonglong, used: c_ulonglong };

const InitFn = *const fn () callconv(.c) c_int;
const ShutdownFn = *const fn () callconv(.c) c_int;
const CountFn = *const fn (*c_uint) callconv(.c) c_int;
const HandleFn = *const fn (c_uint, *Device) callconv(.c) c_int;
const NameFn = *const fn (Device, [*]u8, c_uint) callconv(.c) c_int;
const UtilizationFn = *const fn (Device, *Utilization) callconv(.c) c_int;
const MemoryFn = *const fn (Device, *Memory) callconv(.c) c_int;
const UintFn = *const fn (Device, *c_uint) callconv(.c) c_int;
const TypedUintFn = *const fn (Device, c_int, *c_uint) callconv(.c) c_int;

pub const Stats = struct {
    usage: f32,
    memory_usage: ?f32 = null,
    memory_used: ?u64 = null,
    memory_total: ?u64 = null,
    temperature_celsius: ?f32 = null,
    temperature_limit_celsius: ?f32 = null,
    graphics_clock_mhz: ?u32 = null,
    memory_clock_mhz: ?u32 = null,
    power_watts: ?f32 = null,
    power_limit_watts: ?f32 = null,
};

pub const Kind = enum {
    nvidia,
    intel_xe,
    apple_silicon,
};

pub const Sampler = union(enum) {
    nvml: NvmlSampler,
    intel_xe: IntelXeSampler,
    apple_silicon: @import("macos_gpu.zig").Sampler,

    pub fn discover(io: std.Io) ?Sampler {
        if (@import("darwin.zig").enabled) {
            if (@import("macos_gpu.zig").Sampler.discover()) |sampler| return .{ .apple_silicon = sampler };
            return null;
        }
        if (NvmlSampler.discover()) |sampler| return .{ .nvml = sampler };
        if (IntelXeSampler.discover(io)) |sampler| return .{ .intel_xe = sampler };
        return null;
    }

    pub fn deinit(self: *Sampler, io: std.Io) void {
        switch (self.*) {
            .nvml => |*sampler| sampler.deinit(),
            .intel_xe => |*sampler| sampler.deinit(io),
            .apple_silicon => |*sampler| sampler.deinit(),
        }
    }

    pub fn name(self: *const Sampler) []const u8 {
        return switch (self.*) {
            .nvml => |*sampler| sampler.name(),
            .intel_xe => |*sampler| sampler.name(),
            .apple_silicon => |*sampler| sampler.name(),
        };
    }

    pub fn kind(self: *const Sampler) Kind {
        return switch (self.*) {
            .nvml => .nvidia,
            .intel_xe => .intel_xe,
            .apple_silicon => .apple_silicon,
        };
    }

    pub fn update(self: *Sampler, io: std.Io) ?Stats {
        return switch (self.*) {
            .nvml => |*sampler| sampler.update(),
            .intel_xe => |*sampler| sampler.update(io),
            .apple_silicon => |*sampler| sampler.update(io),
        };
    }
};

/// A small NVML backend following btop's Linux collector: load once, retain the
/// device handle, and call the supported counters directly on each refresh.
const NvmlSampler = struct {
    library: std.DynLib,
    shutdown: ShutdownFn,
    device: Device,
    name_buffer: [name_buffer_size]u8,
    name_length: usize,
    utilization: UtilizationFn,
    memory: ?MemoryFn,
    temperature: ?TypedUintFn,
    temperature_limit: ?TypedUintFn,
    graphics_frequency: ?TypedUintFn,
    power: ?UintFn,
    power_limit: ?UintFn,
    cached_temperature_limit: ?f32 = null,
    cached_power_limit: ?f32 = null,

    fn discover() ?NvmlSampler {
        var library = openNvml() orelse return null;
        const init = library.lookup(InitFn, "nvmlInit") orelse {
            library.close();
            return null;
        };
        const shutdown = library.lookup(ShutdownFn, "nvmlShutdown") orelse {
            library.close();
            return null;
        };
        const get_count = library.lookup(CountFn, "nvmlDeviceGetCount") orelse {
            library.close();
            return null;
        };
        const get_handle = library.lookup(HandleFn, "nvmlDeviceGetHandleByIndex") orelse {
            library.close();
            return null;
        };
        const get_name = library.lookup(NameFn, "nvmlDeviceGetName") orelse {
            library.close();
            return null;
        };
        const utilization = library.lookup(UtilizationFn, "nvmlDeviceGetUtilizationRates") orelse {
            library.close();
            return null;
        };

        if (init() != success) {
            library.close();
            return null;
        }

        var count: c_uint = 0;
        var device: Device = null;
        var name_buffer: [name_buffer_size]u8 = @splat(0);
        if (get_count(&count) != success or count == 0 or
            get_handle(0, &device) != success or device == null or
            get_name(device, &name_buffer, name_buffer.len) != success)
        {
            _ = shutdown();
            library.close();
            return null;
        }

        const raw_length = std.mem.indexOfScalar(u8, &name_buffer, 0) orelse name_buffer.len;
        const raw_name = name_buffer[0..raw_length];
        const clean_name = stripNvidiaBrand(raw_name);
        if (clean_name.ptr != raw_name.ptr) std.mem.copyForwards(u8, name_buffer[0..clean_name.len], clean_name);

        var sampler: NvmlSampler = .{
            .library = library,
            .shutdown = shutdown,
            .device = device,
            .name_buffer = name_buffer,
            .name_length = clean_name.len,
            .utilization = utilization,
            .memory = library.lookup(MemoryFn, "nvmlDeviceGetMemoryInfo"),
            .temperature = library.lookup(TypedUintFn, "nvmlDeviceGetTemperature"),
            .temperature_limit = library.lookup(TypedUintFn, "nvmlDeviceGetTemperatureThreshold"),
            .graphics_frequency = library.lookup(TypedUintFn, "nvmlDeviceGetClockInfo"),
            .power = library.lookup(UintFn, "nvmlDeviceGetPowerUsage"),
            .power_limit = library.lookup(UintFn, "nvmlDeviceGetPowerManagementLimit"),
        };
        sampler.cacheLimits();
        return sampler;
    }

    fn deinit(self: *NvmlSampler) void {
        _ = self.shutdown();
        self.library.close();
    }

    fn name(self: *const NvmlSampler) []const u8 {
        return self.name_buffer[0..self.name_length];
    }

    fn update(self: *NvmlSampler) ?Stats {
        var utilization: Utilization = undefined;
        if (self.utilization(self.device, &utilization) != success) return null;

        var stats: Stats = .{
            .usage = percent(utilization.gpu),
            .memory_usage = percent(utilization.memory),
            .temperature_limit_celsius = self.cached_temperature_limit,
            .power_limit_watts = self.cached_power_limit,
        };
        if (self.memory) |read| {
            var memory: Memory = undefined;
            if (read(self.device, &memory) == success) {
                stats.memory_used = @intCast(memory.used);
                stats.memory_total = @intCast(memory.total);
            }
        }
        if (self.temperature) |read| {
            var value: c_uint = 0;
            if (read(self.device, gpu_temperature, &value) == success)
                stats.temperature_celsius = @floatFromInt(value);
        }
        if (self.graphics_frequency) |read| {
            var value: c_uint = 0;
            if (read(self.device, graphics_clock, &value) == success)
                stats.graphics_clock_mhz = value;
            value = 0;
            if (read(self.device, memory_clock, &value) == success)
                stats.memory_clock_mhz = value;
        }
        if (self.power) |read| {
            var value: c_uint = 0;
            if (read(self.device, &value) == success)
                stats.power_watts = @as(f32, @floatFromInt(value)) / 1000.0;
        }
        return stats;
    }

    fn cacheLimits(self: *NvmlSampler) void {
        if (self.temperature_limit) |read| {
            var value: c_uint = 0;
            if (read(self.device, 0, &value) == success)
                self.cached_temperature_limit = @floatFromInt(value);
        }
        if (self.power_limit) |read| {
            var value: c_uint = 0;
            if (read(self.device, &value) == success)
                self.cached_power_limit = @as(f32, @floatFromInt(value)) / 1000.0;
        }
    }
};

const Path = struct {
    bytes: [max_path_length]u8 = undefined,
    len: usize = 0,

    fn init(value: []const u8) ?Path {
        if (value.len > max_path_length) return null;
        var result: Path = .{};
        result.len = value.len;
        @memcpy(result.bytes[0..value.len], value);
        return result;
    }

    fn slice(self: *const Path) []const u8 {
        return self.bytes[0..self.len];
    }
};

const IntelGt = struct {
    idle_residency_ms: Path,
    previous_idle_ms: u64,
    previous_ns: i96,
};

// Minimal copy of the stable Linux Xe query ABI. Keeping the small structures
// here avoids adding a runtime libdrm dependency; compile-time layout tests pin
// them to the documented UAPI sizes.
const XeDeviceQuery = extern struct {
    extensions: u64 = 0,
    query: u32 = drm_xe_device_query_memory_regions,
    size: u32 = 0,
    data: u64 = 0,
    reserved: [2]u64 = .{ 0, 0 },
};

const XeMemoryRegion = extern struct {
    mem_class: u16,
    instance: u16,
    min_page_size: u32,
    total_size: u64,
    used: u64,
    cpu_visible_size: u64,
    cpu_visible_used: u64,
    reserved: [6]u64,
};

const XeMemoryRegionsBuffer = extern struct {
    num_mem_regions: u32,
    pad: u32,
    regions: [max_intel_memory_regions]XeMemoryRegion,
};

const IntelSharedMemory = struct {
    used: ?u64,
    total: u64,
};

const xe_device_query_ioctl: u32 = if (builtin.os.tag == .linux)
    std.os.linux.IOCTL.IOWR('d', drm_command_base, XeDeviceQuery)
else
    0;

/// Intel's Xe driver exposes cumulative GT idle residency without requiring a
/// privileged perf event. The active fraction is the complement of the idle
/// delta over the same wall-clock interval. Multiple GTs are sampled and the
/// busiest one represents the device, keeping the public usage value bounded.
const IntelXeSampler = struct {
    gts: [max_intel_gts]IntelGt = undefined,
    gt_count: usize = 0,
    frequency: ?Path = null,
    device: ?std.Io.File = null,
    memory_accounting_allowed: bool = false,
    name_buffer: [name_buffer_size]u8 = undefined,
    name_length: usize = 0,

    fn discover(io: std.Io) ?IntelXeSampler {
        var directory = std.Io.Dir.openDirAbsolute(io, "/sys/class/drm", .{ .iterate = true }) catch return null;
        defer directory.close(io);
        var iterator = directory.iterateAssumeFirstIteration();

        while (iterator.next(io) catch return null) |entry| {
            if (!isCardName(entry.name)) continue;

            var root_buffer: [max_path_length]u8 = undefined;
            const root = std.fmt.bufPrint(&root_buffer, "/sys/class/drm/{s}/device", .{entry.name}) catch continue;
            var path_buffer: [max_path_length]u8 = undefined;
            const vendor_path = std.fmt.bufPrint(&path_buffer, "{s}/vendor", .{root}) catch continue;
            var value_buffer: [96]u8 = undefined;
            const vendor = readText(io, vendor_path, &value_buffer) orelse continue;
            if (!std.ascii.eqlIgnoreCase(vendor, "0x8086")) continue;

            const uevent_path = std.fmt.bufPrint(&path_buffer, "{s}/uevent", .{root}) catch continue;
            var uevent_buffer: [2048]u8 = undefined;
            const uevent = readText(io, uevent_path, &uevent_buffer) orelse continue;
            if (!hasUeventValue(uevent, "DRIVER", "xe")) continue;

            if (discoverIntelXeDevice(io, root, entry.name)) |sampler| return sampler;
        }
        return null;
    }

    fn deinit(self: *IntelXeSampler, io: std.Io) void {
        if (self.device) |device| device.close(io);
        self.device = null;
    }

    fn name(self: *const IntelXeSampler) []const u8 {
        return self.name_buffer[0..self.name_length];
    }

    fn update(self: *IntelXeSampler, io: std.Io) ?Stats {
        const now_ns = std.Io.Clock.awake.now(io).nanoseconds;
        var busiest: ?f32 = null;
        var readable = false;

        for (self.gts[0..self.gt_count]) |*gt| {
            const idle_ms = readInteger(io, gt.idle_residency_ms.slice()) orelse continue;
            readable = true;
            if (idle_ms >= gt.previous_idle_ms and now_ns > gt.previous_ns) {
                const usage = activeFraction(idle_ms - gt.previous_idle_ms, now_ns - gt.previous_ns);
                busiest = @max(busiest orelse 0, usage);
            }
            gt.previous_idle_ms = idle_ms;
            gt.previous_ns = now_ns;
        }
        if (!readable) return null;

        var stats: Stats = .{ .usage = busiest orelse 0 };
        if (self.frequency) |*path| {
            if (readInteger(io, path.slice())) |mhz|
                stats.graphics_clock_mhz = @intCast(@min(mhz, std.math.maxInt(u32)));
        }
        if (self.device) |device| {
            if (queryIntelSharedMemory(device, self.memory_accounting_allowed)) |memory| {
                stats.memory_used = memory.used;
                stats.memory_total = memory.total;
            }
        }
        return stats;
    }
};

fn discoverIntelXeDevice(io: std.Io, root: []const u8, card_name: []const u8) ?IntelXeSampler {
    var sampler: IntelXeSampler = .{};
    const now_ns = std.Io.Clock.awake.now(io).nanoseconds;
    var path_buffer: [max_path_length]u8 = undefined;

    var tile: usize = 0;
    while (tile < 4 and sampler.gt_count < sampler.gts.len) : (tile += 1) {
        var gt: usize = 0;
        while (gt < 8 and sampler.gt_count < sampler.gts.len) : (gt += 1) {
            const idle_path = std.fmt.bufPrint(
                &path_buffer,
                "{s}/tile{d}/gt{d}/gtidle/idle_residency_ms",
                .{ root, tile, gt },
            ) catch continue;
            const idle_ms = readInteger(io, idle_path) orelse continue;
            sampler.gts[sampler.gt_count] = .{
                .idle_residency_ms = Path.init(idle_path) orelse continue,
                .previous_idle_ms = idle_ms,
                .previous_ns = now_ns,
            };
            sampler.gt_count += 1;

            if (sampler.frequency == null) {
                const frequency_path = std.fmt.bufPrint(
                    &path_buffer,
                    "{s}/tile{d}/gt{d}/freq0/{s}",
                    .{ root, tile, gt, intel_xe_frequency_attribute },
                ) catch continue;
                if (readInteger(io, frequency_path) != null)
                    sampler.frequency = Path.init(frequency_path);
            }
        }
    }
    if (sampler.gt_count == 0) return null;

    const device_path = std.fmt.bufPrint(&path_buffer, "{s}/device", .{root}) catch "";
    var device_buffer: [32]u8 = undefined;
    const device_text = readText(io, device_path, &device_buffer) orelse "";
    const device_id = parseHexId(device_text);
    const name = intelDeviceName(device_id);
    sampler.name_length = name.len;
    @memcpy(sampler.name_buffer[0..name.len], name);

    const node_path = std.fmt.bufPrint(&path_buffer, "/dev/dri/{s}", .{card_name}) catch "";
    sampler.device = std.Io.Dir.openFileAbsolute(io, node_path, .{ .mode = .write_only }) catch null;
    sampler.memory_accounting_allowed = hasIntelMemoryAccountingPermission(io);
    return sampler;
}

fn queryIntelSharedMemory(device: std.Io.File, accounting_allowed: bool) ?IntelSharedMemory {
    if (comptime builtin.os.tag != .linux) return null;

    var query: XeDeviceQuery = .{};
    if (!xeDeviceQuery(device, &query)) return null;
    if (query.size < 8 or query.size > @sizeOf(XeMemoryRegionsBuffer)) return null;

    var response: XeMemoryRegionsBuffer = std.mem.zeroes(XeMemoryRegionsBuffer);
    query.data = @intFromPtr(&response);
    if (!xeDeviceQuery(device, &query)) return null;

    const count: usize = @min(@as(usize, response.num_mem_regions), response.regions.len);
    const required_size: usize = 8 + count * @sizeOf(XeMemoryRegion);
    if (required_size > @as(usize, query.size)) return null;
    return selectIntelSharedMemory(response.regions[0..count], accounting_allowed);
}

fn xeDeviceQuery(device: std.Io.File, query: *XeDeviceQuery) bool {
    if (comptime builtin.os.tag != .linux) return false;
    const rc = std.os.linux.ioctl(device.handle, xe_device_query_ioctl, @intFromPtr(query));
    return std.posix.errno(rc) == .SUCCESS;
}

fn selectIntelSharedMemory(regions: []const XeMemoryRegion, accounting_allowed: bool) ?IntelSharedMemory {
    for (regions) |region| {
        if (region.mem_class != drm_xe_memory_class_system or region.total_size == 0) continue;
        return .{
            .used = if (accounting_allowed or region.used > 0) region.used else null,
            .total = region.total_size,
        };
    }
    return null;
}

fn hasIntelMemoryAccountingPermission(io: std.Io) bool {
    var status_buffer: [4096]u8 = undefined;
    const status = readText(io, "/proc/self/status", &status_buffer) orelse return false;
    return statusHasIntelMemoryAccountingPermission(status);
}

fn statusHasIntelMemoryAccountingPermission(status: []const u8) bool {
    var lines = std.mem.splitScalar(u8, status, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "CapEff:")) continue;
        const value = std.fmt.parseInt(u64, std.mem.trim(u8, line[7..], " \t"), 16) catch return false;
        const sys_admin = (@as(u64, 1) << cap_sys_admin);
        const perfmon = (@as(u64, 1) << cap_perfmon);
        return value & (sys_admin | perfmon) != 0;
    }
    return false;
}

fn activeFraction(idle_delta_ms: u64, elapsed_ns: i96) f32 {
    if (elapsed_ns <= 0) return 0;
    const idle_ns = @as(f64, @floatFromInt(idle_delta_ms)) * std.time.ns_per_ms;
    const elapsed: f64 = @floatFromInt(elapsed_ns);
    return @floatCast(std.math.clamp(1.0 - idle_ns / elapsed, 0.0, 1.0));
}

fn isCardName(name: []const u8) bool {
    if (!std.mem.startsWith(u8, name, "card") or name.len == 4) return false;
    for (name[4..]) |byte| if (!std.ascii.isDigit(byte)) return false;
    return true;
}

fn hasUeventValue(uevent: []const u8, key: []const u8, expected: []const u8) bool {
    var lines = std.mem.splitScalar(u8, uevent, '\n');
    while (lines.next()) |line| {
        const separator = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (std.mem.eql(u8, line[0..separator], key) and
            std.mem.eql(u8, line[separator + 1 ..], expected)) return true;
    }
    return false;
}

fn parseHexId(text: []const u8) ?u16 {
    const digits = if (std.mem.startsWith(u8, text, "0x")) text[2..] else text;
    return std.fmt.parseInt(u16, digits, 16) catch null;
}

fn intelDeviceName(device_id: ?u16) []const u8 {
    return switch (device_id orelse 0) {
        0x64a0 => "Arc Graphics 130V/140V",
        else => "Intel Xe Graphics",
    };
}

fn readInteger(io: std.Io, path: []const u8) ?u64 {
    var buffer: [48]u8 = undefined;
    const text = readText(io, path, &buffer) orelse return null;
    return std.fmt.parseInt(u64, text, 10) catch null;
}

fn readText(io: std.Io, path: []const u8, buffer: []u8) ?[]const u8 {
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
    defer file.close(io);
    const length = file.readPositionalAll(io, buffer, 0) catch return null;
    if (length == buffer.len) return null;
    return std.mem.trim(u8, buffer[0..length], " \t\r\n");
}

fn openNvml() ?std.DynLib {
    return std.DynLib.open("libnvidia-ml.so") catch
        std.DynLib.open("libnvidia-ml.so.1") catch null;
}

fn percent(value: c_uint) f32 {
    return std.math.clamp(@as(f32, @floatFromInt(value)) / 100.0, 0, 1);
}

fn stripNvidiaBrand(name: []const u8) []const u8 {
    for ([_][]const u8{ "NVIDIA ", "Nvidia " }) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return std.mem.trim(u8, name[prefix.len..], " ");
    }
    return std.mem.trim(u8, name, " ");
}

test "NVML values use tiz fractions and concise GPU names" {
    try std.testing.expectApproxEqAbs(@as(f32, 0.37), percent(37), 0.0001);
    try std.testing.expectEqualStrings("GeForce RTX 3070", stripNvidiaBrand("NVIDIA GeForce RTX 3070"));
}

test "Intel Xe idle residency converts to bounded utilization" {
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), activeFraction(250, std.time.ns_per_s), 0.0001);
    try std.testing.expectEqual(@as(f32, 0), activeFraction(1500, std.time.ns_per_s));
    try std.testing.expectEqual(@as(f32, 1), activeFraction(0, std.time.ns_per_s));
}

test "Intel Xe discovery helpers reject connector entries and parse uevents" {
    try std.testing.expect(isCardName("card0"));
    try std.testing.expect(isCardName("card12"));
    try std.testing.expect(!isCardName("card0-eDP-1"));
    try std.testing.expect(hasUeventValue("PCI_ID=8086:64A0\nDRIVER=xe\n", "DRIVER", "xe"));
    try std.testing.expect(!hasUeventValue("DRIVER=i915\n", "DRIVER", "xe"));
    try std.testing.expectEqualStrings("Arc Graphics 130V/140V", intelDeviceName(parseHexId("0x64a0")));
}

test "Intel Xe uses the current clock attribute exposed by nvtop" {
    try std.testing.expectEqualStrings("cur_freq", intel_xe_frequency_attribute);
}

test "Intel Xe shared-memory query ABI and system-region selection" {
    if (builtin.os.tag == .linux)
        try std.testing.expectEqual(@as(u32, 0xc0286440), xe_device_query_ioctl);
    try std.testing.expectEqual(@as(usize, 40), @sizeOf(XeDeviceQuery));
    try std.testing.expectEqual(@as(usize, 88), @sizeOf(XeMemoryRegion));

    const gib = 1024 * 1024 * 1024;
    const mib = 1024 * 1024;
    const regions = [_]XeMemoryRegion{
        xeMemoryRegion(1, 8 * gib, 2 * gib),
        xeMemoryRegion(drm_xe_memory_class_system, 32 * gib, 768 * mib),
    };
    const shared = selectIntelSharedMemory(&regions, true).?;
    try std.testing.expectEqual(@as(u64, 32 * gib), shared.total);
    try std.testing.expectEqual(@as(?u64, 768 * mib), shared.used);

    const unprivileged = [_]XeMemoryRegion{xeMemoryRegion(drm_xe_memory_class_system, 32 * gib, 0)};
    try std.testing.expectEqual(@as(?u64, null), selectIntelSharedMemory(&unprivileged, false).?.used);
    try std.testing.expectEqual(@as(?u64, 0), selectIntelSharedMemory(&unprivileged, true).?.used);
}

test "Intel Xe shared-memory permission recognizes effective capabilities" {
    try std.testing.expect(statusHasIntelMemoryAccountingPermission("CapEff:\t0000004000000000\n"));
    try std.testing.expect(statusHasIntelMemoryAccountingPermission("CapEff:\t0000000000200000\n"));
    try std.testing.expect(!statusHasIntelMemoryAccountingPermission("CapEff:\t0000000000000000\n"));
}

fn xeMemoryRegion(mem_class: u16, total: u64, used: u64) XeMemoryRegion {
    return .{
        .mem_class = mem_class,
        .instance = 0,
        .min_page_size = 4096,
        .total_size = total,
        .used = used,
        .cpu_visible_size = 0,
        .cpu_visible_used = 0,
        .reserved = .{ 0, 0, 0, 0, 0, 0 },
    };
}
