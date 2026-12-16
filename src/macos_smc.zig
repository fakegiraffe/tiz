//! Read-only AppleSMC temperature fallback. Only key-info (9) and read (5)
//! commands are issued; no SMC setting, fan, or power-limit writes exist here.
const std = @import("std");
const darwin = @import("darwin.zig");
const Ref = @import("macos_iokit.zig").Ref;

const Version = extern struct { major: u8, minor: u8, build: u8, reserved: u8, release: u16 };
const Limits = extern struct { version: u16, length: u16, cpu: u32, gpu: u32, memory: u32 };
const KeyInfo = extern struct { size: u32, kind: u32, attributes: u8 };
const Data = extern struct {
    key: u32,
    version: Version,
    limits: Limits,
    info: KeyInfo,
    result: u8,
    status: u8,
    command: u8,
    data32: u32,
    bytes: [32]u8,
};
const Key = struct { code: u32, info: KeyInfo };

// CPU die/core sensors on M1-family hardware. Probe once and cache readable
// keys; GPU (Tg), battery (TB), and enclosure sensors are intentionally absent.
const cpu_keys = [_]*const [4]u8{
    "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X", "Tp0b",
    "Tp0C", "Tp0G", "Tp0K", "Tp0O", "Tp0W", "Tp0a", "Tp1h", "Tp1t", "Tp1p", "Tp1l",
    "Tp2a", "Tp2b", "Tp2x", "Tp2z", "Tp3a", "Tp3b", "Tp3x", "Tp3z", "Tp4a", "Tp4b",
    "Tp4x", "Tp4z", "Tp5a", "Tp5b", "Tp5x", "Tp5z", "Tp7a", "Tp7b", "Tp7x", "Tp7z",
};
const cpu_power_keys = [_]*const [4]u8{ "PCPC", "PCPR" };
const gpu_keys = [_]*const [4]u8{
    "Tg04", "Tg05", "Tg0C", "Tg0D", "Tg0K", "Tg0L", "Tg0S", "Tg0T",
    "Tg0a", "Tg0b", "Tg0i", "Tg0j", "Tg0q", "Tg0r", "Tg0y", "Tg0z",
};
const Kind = enum { cpu_temperature, gpu_temperature, cpu_power };

pub const Sampler = struct {
    library: std.DynLib,
    connection: u32 = 0,
    close: *const fn (u32) callconv(.c) c_int,
    call: *const fn (u32, u32, *const Data, usize, *Data, *usize) callconv(.c) c_int,
    keys: [cpu_keys.len]Key = undefined,
    count: usize = 0,

    pub fn init() !Sampler {
        return initFor(.cpu_temperature);
    }

    pub fn initGpu() !Sampler {
        return initFor(.gpu_temperature);
    }

    pub fn initPower() !Sampler {
        return initFor(.cpu_power);
    }

    fn initFor(kind: Kind) !Sampler {
        const temperature = kind != .cpu_power;
        var library = try std.DynLib.open("/System/Library/Frameworks/IOKit.framework/IOKit");
        errdefer library.close();
        const matching = try symbol(&library, *const fn ([*:0]const u8) callconv(.c) Ref, "IOServiceMatching");
        const service = try symbol(&library, *const fn (u32, Ref) callconv(.c) u32, "IOServiceGetMatchingService");
        const release = try symbol(&library, *const fn (u32) callconv(.c) c_int, "IOObjectRelease");
        const open = try symbol(&library, *const fn (u32, u32, u32, *u32) callconv(.c) c_int, "IOServiceOpen");
        var result: Sampler = .{
            .library = library,
            .close = try symbol(&library, @FieldType(Sampler, "close"), "IOServiceClose"),
            .call = try symbol(&library, @FieldType(Sampler, "call"), "IOConnectCallStructMethod"),
        };
        errdefer if (result.connection != 0) {
            _ = result.close(result.connection);
        };
        for ([_][:0]const u8{ "AppleSMC", "AppleSMCKeysEndpoint" }) |class| {
            const dictionary = matching(class) orelse continue;
            const device = service(0, dictionary); // consumes the dictionary
            if (device == 0) continue;
            defer _ = release(device);
            if (open(device, darwin.c.mach_task_self_, 0, &result.connection) != 0) {
                result.connection = 0;
                continue;
            }
            const candidates: []const *const [4]u8 = switch (kind) {
                .cpu_temperature => &cpu_keys,
                .gpu_temperature => &gpu_keys,
                .cpu_power => &cpu_power_keys,
            };
            for (candidates) |name| {
                var input = std.mem.zeroes(Data);
                input.key = fourCC(name);
                input.command = 9;
                const output = result.exchange(input) orelse continue;
                const key: Key = .{ .code = input.key, .info = output.info };
                if (temperature) {
                    if (result.readKey(key) == null) continue;
                } else if (result.readPowerKey(key) == null) continue;
                result.keys[result.count] = key;
                result.count += 1;
            }
            if (result.count > 0) return result;
            _ = result.close(result.connection);
            result.connection = 0;
        }
        return switch (kind) {
            .cpu_temperature => error.CpuSmcTemperatureUnavailable,
            .gpu_temperature => error.GpuSmcTemperatureUnavailable,
            .cpu_power => error.CpuSmcPowerUnavailable,
        };
    }

    pub fn deinit(self: *Sampler) void {
        _ = self.close(self.connection);
        self.library.close();
    }

    fn exchange(self: *const Sampler, input: Data) ?Data {
        var output = std.mem.zeroes(Data);
        var size: usize = @sizeOf(Data);
        if (self.call(self.connection, 2, &input, @sizeOf(Data), &output, &size) != 0 or
            size != @sizeOf(Data) or output.result != 0) return null;
        return output;
    }

    fn readNumber(self: *const Sampler, key: Key) ?f32 {
        if (key.info.size != 2 and key.info.size != 4) return null;
        var input = std.mem.zeroes(Data);
        input.key = key.code;
        input.info.size = key.info.size;
        input.command = 5;
        const output = self.exchange(input) orelse return null;
        return decodeNumber(key.info.kind, output.bytes[0..key.info.size]);
    }

    fn readKey(self: *const Sampler, key: Key) ?f32 {
        const value = self.readNumber(key) orelse return null;
        return if (value > 0 and value < 150) value else null;
    }

    fn readPowerKey(self: *const Sampler, key: Key) ?f32 {
        const value = self.readNumber(key) orelse return null;
        return if (value > 0 and value < 5000) value else null;
    }

    pub fn readPower(self: *const Sampler) ?f32 {
        // PCPC and PCPR overlap. Prefer the first readable package counter;
        // never add them and never substitute the PSTR total-board sensor.
        for (self.keys[0..self.count]) |key| if (self.readPowerKey(key)) |watts| return watts;
        return null;
    }

    pub fn read(self: *const Sampler) ?f32 {
        var hottest: ?f32 = null;
        for (self.keys[0..self.count]) |key| {
            const value = self.readKey(key) orelse continue;
            hottest = @max(hottest orelse value, value);
        }
        return hottest;
    }
};

fn symbol(library: *std.DynLib, comptime T: type, name: [:0]const u8) !T {
    return library.lookup(T, name) orelse error.SmcSymbolUnavailable;
}

fn fourCC(text: *const [4]u8) u32 {
    return std.mem.readInt(u32, text, .big);
}

fn decodeTemperature(kind: u32, bytes: []const u8) ?f32 {
    const value = decodeNumber(kind, bytes) orelse return null;
    return if (value > 0 and value < 150) value else null;
}

fn decodeNumber(kind: u32, bytes: []const u8) ?f32 {
    const value: f32 = if (kind == fourCC("flt ") and bytes.len == 4)
        @bitCast(std.mem.readInt(u32, bytes[0..4], .little))
    else if (kind == fourCC("sp78") and bytes.len == 2)
        @as(f32, @floatFromInt(std.mem.readInt(i16, bytes[0..2], .big))) / 256.0
    else if (kind == fourCC("fpe2") and bytes.len == 2)
        @as(f32, @floatFromInt(std.mem.readInt(u16, bytes[0..2], .big))) / 4.0
    else
        return null;
    if (!std.math.isFinite(value)) return null;
    return value;
}

test "AppleSMC read protocol layout matches the native 80-byte ABI" {
    try std.testing.expectEqual(@as(usize, 80), @sizeOf(Data));
    try std.testing.expectEqual(@as(usize, 28), @offsetOf(Data, "info"));
    try std.testing.expectEqual(@as(usize, 42), @offsetOf(Data, "command"));
    try std.testing.expectEqual(@as(usize, 48), @offsetOf(Data, "bytes"));
}

test "AppleSMC temperatures decode float and fixed-point without inventing values" {
    try std.testing.expectApproxEqAbs(@as(f32, 42.5), decodeTemperature(fourCC("flt "), &.{ 0, 0, 0x2a, 0x42 }).?, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 42.5), decodeTemperature(fourCC("sp78"), &.{ 0x2a, 0x80 }).?, 0.001);
    try std.testing.expect(decodeTemperature(fourCC("flt "), &.{ 0, 0, 0, 0 }) == null);
    try std.testing.expect(decodeTemperature(fourCC("flt "), &.{ 0, 0, 0x80, 0x7f }) == null);
    try std.testing.expect(decodeTemperature(fourCC("ui32"), &.{ 0, 0, 0, 42 }) == null);
}

test "AppleSMC CPU power numeric formats preserve fractional watts" {
    try std.testing.expectApproxEqAbs(@as(f32, 42.5), decodeNumber(fourCC("fpe2"), &.{ 0, 170 }).?, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 42.5), decodeNumber(fourCC("flt "), &.{ 0, 0, 0x2a, 0x42 }).?, 0.001);
}
