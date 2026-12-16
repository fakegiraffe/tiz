const std = @import("std");
const darwin = @import("darwin.zig");

pub const history_len = 1024;
const scale_floor: f64 = 10 * 1024;
const scale_headroom: f64 = 1.05;

pub const Direction = struct {
    speed: f64 = 0,
    top: f64 = 0,
    total: u64 = 0,
    history: []const f32 = &.{},
};

pub const Sample = struct {
    interface: []const u8 = &.{},
    address: []const u8 = &.{},
    available: bool = false,
    scale: f64 = scale_floor,
    download: Direction = .{},
    upload: Direction = .{},
    history_head: usize = 0,
};

pub const Sampler = struct {
    interface_bytes: [16]u8 = @splat(0),
    interface_len: u8 = 0,
    address_bytes: [32]u8 = @splat(0),
    address_len: u8 = 0,
    previous_rx: ?u64 = null,
    previous_tx: ?u64 = null,
    previous_time_ns: ?i96 = null,
    download_speed: f64 = 0,
    upload_speed: f64 = 0,
    download_top: f64 = 0,
    upload_top: f64 = 0,
    download_total: u64 = 0,
    upload_total: u64 = 0,
    scale: f64 = scale_floor,
    download_history: [history_len]f32 = @splat(0),
    upload_history: [history_len]f32 = @splat(0),
    history_head: usize = 0,

    pub fn update(self: *Sampler, io: std.Io, now_ns: i96, interface_name: []const u8) Sample {
        if (!std.mem.eql(u8, self.interface(), interface_name)) self.selectInterface(io, interface_name);
        const counters = if (darwin.enabled) darwinCounters(interface_name) else null;
        const rx = if (darwin.enabled)
            (counters orelse {
                self.resetRates();
                return self.current(false);
            }).rx
        else
            readInterfaceCounter(io, interface_name, "rx_bytes") orelse return self.current(false);
        const tx = if (darwin.enabled) counters.?.tx else readInterfaceCounter(io, interface_name, "tx_bytes") orelse return self.current(false);

        self.download_speed = counterRate(rx, self.previous_rx, now_ns, self.previous_time_ns);
        self.upload_speed = counterRate(tx, self.previous_tx, now_ns, self.previous_time_ns);
        self.download_top = @max(self.download_top, self.download_speed);
        self.upload_top = @max(self.upload_top, self.upload_speed);
        self.download_total = rx;
        self.upload_total = tx;

        if (self.previous_time_ns) |previous_time| {
            if (now_ns > previous_time) {
                const seconds = @as(f64, @floatFromInt(now_ns - previous_time)) / std.time.ns_per_s;
                self.scale = adaptedScale(self.scale, self.download_speed, self.upload_speed, seconds);
            }
        }

        self.download_history[self.history_head] = normalized(self.download_speed, self.scale);
        self.upload_history[self.history_head] = normalized(self.upload_speed, self.scale);
        self.history_head = (self.history_head + 1) % history_len;
        self.previous_rx = rx;
        self.previous_tx = tx;
        self.previous_time_ns = now_ns;
        return self.current(true);
    }

    pub fn resetRates(self: *Sampler) void {
        self.previous_rx = null;
        self.previous_tx = null;
        self.previous_time_ns = null;
        self.download_speed = 0;
        self.upload_speed = 0;
    }

    fn selectInterface(self: *Sampler, io: std.Io, interface_name: []const u8) void {
        self.* = .{};
        @memcpy(self.interface_bytes[0..interface_name.len], interface_name);
        self.interface_len = @intCast(interface_name.len);
        if (darwin.enabled) {
            self.address_len = @intCast(darwinAddress(interface_name, &self.address_bytes));
            return;
        }
        var buffer: [32]u8 = undefined;
        if (readInterfaceText(io, interface_name, "address", &buffer)) |address_text| {
            @memcpy(self.address_bytes[0..address_text.len], address_text);
            self.address_len = @intCast(address_text.len);
        }
    }

    fn interface(self: *const Sampler) []const u8 {
        return self.interface_bytes[0..self.interface_len];
    }

    fn address(self: *const Sampler) []const u8 {
        return self.address_bytes[0..self.address_len];
    }

    fn current(self: *const Sampler, available: bool) Sample {
        return .{
            .interface = self.interface(),
            .address = self.address(),
            .available = available,
            .scale = self.scale,
            .download = .{
                .speed = self.download_speed,
                .top = self.download_top,
                .total = self.download_total,
                .history = self.download_history[0..],
            },
            .upload = .{
                .speed = self.upload_speed,
                .top = self.upload_top,
                .total = self.upload_total,
                .history = self.upload_history[0..],
            },
            .history_head = self.history_head,
        };
    }
};

const Counters = struct { rx: u64, tx: u64 };

fn darwinCounters(interface_name: []const u8) ?Counters {
    const c = darwin.c;
    var name: [16]u8 = @splat(0);
    if (interface_name.len >= name.len) return null;
    @memcpy(name[0..interface_name.len], interface_name);
    const index = c.if_nametoindex(@ptrCast(&name));
    if (index == 0) return null;
    var mib = [_]c_int{ c.CTL_NET, c.PF_ROUTE, 0, 0, c.NET_RT_IFLIST2, @intCast(index) };
    var buffer: [64 * 1024]u8 = undefined;
    var length = buffer.len;
    if (c.sysctl(&mib, mib.len, &buffer, &length, null, 0) != 0 or length > buffer.len) return null;
    var offset: usize = 0;
    while (offset + 4 <= length) {
        const message_len = std.mem.readInt(u16, buffer[offset..][0..2], .little);
        if (message_len < 4 or message_len > length - offset) return null;
        if (buffer[offset + 3] == c.RTM_IFINFO2 and message_len >= @sizeOf(c.struct_if_msghdr2)) {
            const header = std.mem.bytesToValue(c.struct_if_msghdr2, buffer[offset..][0..@sizeOf(c.struct_if_msghdr2)]);
            if (header.ifm_index == index) return .{ .rx = header.ifm_data.ifi_ibytes, .tx = header.ifm_data.ifi_obytes };
        }
        offset += message_len;
    }
    return null;
}

fn darwinAddress(interface_name: []const u8, buffer: []u8) usize {
    const c = darwin.c;
    var addresses: [*c]c.struct_ifaddrs = null;
    if (c.getifaddrs(&addresses) != 0) return 0;
    defer c.freeifaddrs(addresses);
    var address = addresses;
    while (address != null) : (address = address.*.ifa_next) {
        if (address.*.ifa_addr == null or address.*.ifa_addr.*.sa_family != c.AF_LINK or
            !std.mem.eql(u8, std.mem.span(address.*.ifa_name), interface_name)) continue;
        const link: *const c.struct_sockaddr_dl = @ptrCast(@alignCast(address.*.ifa_addr));
        const start: usize = @offsetOf(c.struct_sockaddr_dl, "sdl_data") + link.sdl_nlen;
        if (link.sdl_alen != 6 or start + 6 > link.sdl_len) return 0;
        const bytes: [*]const u8 = @ptrCast(link);
        const mac = bytes[start..][0..6];
        const text = std.fmt.bufPrint(buffer, "{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}", .{ mac[0], mac[1], mac[2], mac[3], mac[4], mac[5] }) catch return 0;
        return text.len;
    }
    return 0;
}

fn readInterfaceCounter(io: std.Io, interface: []const u8, name: []const u8) ?u64 {
    var buffer: [32]u8 = undefined;
    const text = readInterfaceText(io, interface, name, &buffer) orelse return null;
    return std.fmt.parseInt(u64, text, 10) catch null;
}

fn readInterfaceText(io: std.Io, interface: []const u8, name: []const u8, buffer: []u8) ?[]const u8 {
    var path_buffer: [128]u8 = undefined;
    const section = if (std.mem.eql(u8, name, "address")) "" else "statistics/";
    const path = std.fmt.bufPrint(&path_buffer, "/sys/class/net/{s}/{s}{s}", .{ interface, section, name }) catch return null;
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
    defer file.close(io);
    const length = file.readPositionalAll(io, buffer, 0) catch return null;
    if (length == buffer.len) return null;
    return std.mem.trim(u8, buffer[0..length], " \t\r\n");
}

fn counterRate(current: u64, previous: ?u64, now_ns: i96, previous_time_ns: ?i96) f64 {
    const old = previous orelse return 0;
    const old_time = previous_time_ns orelse return 0;
    if (current < old or now_ns <= old_time) return 0;
    const seconds = @as(f64, @floatFromInt(now_ns - old_time)) / std.time.ns_per_s;
    return @as(f64, @floatFromInt(current - old)) / seconds;
}

fn adaptedScale(current: f64, download: f64, upload: f64, seconds: f64) f64 {
    const decay = 1.0 - @min(seconds * 0.05, 0.5);
    const peak = @max(download, upload) * scale_headroom;
    return @max(scale_floor, peak, current * decay);
}

fn normalized(value: f64, scale: f64) f32 {
    if (scale <= 0) return 0;
    return @floatCast(std.math.clamp(value / scale, 0, 1));
}

test "network rates and normalized history are stable" {
    try std.testing.expectEqual(@as(f64, 0), counterRate(200, null, std.time.ns_per_s, null));
    try std.testing.expectApproxEqAbs(
        @as(f64, 100),
        counterRate(200, 100, 2 * std.time.ns_per_s, std.time.ns_per_s),
        0.001,
    );
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), normalized(5 * 1024, 10 * 1024), 0.001);
}

test "network scale keeps only slight headroom above a new peak" {
    const peak: f64 = 100 * 1024;
    const scale = adaptedScale(scale_floor, peak, 0, 1);
    try std.testing.expectApproxEqAbs(peak * 1.05, scale, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0 / 1.05), normalized(peak, scale), 0.001);
}
