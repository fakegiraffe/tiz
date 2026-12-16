const std = @import("std");

pub const Sensor = struct {
    path: [160]u8 = undefined,
    path_len: usize = 0,
    macos_sampler: if (@import("darwin.zig").enabled) ?@import("macos_temperature.zig").Sampler else void = if (@import("darwin.zig").enabled) null else {},

    pub fn discover(io: std.Io) ?Sensor {
        if (@import("darwin.zig").enabled) return .{ .macos_sampler = @import("macos_temperature.zig").Sampler.init() catch return null };
        return discoverAt(io, "/sys/class/hwmon", "/sys/class/thermal");
    }

    fn discoverAt(io: std.Io, hwmon_root: []const u8, thermal_root: []const u8) ?Sensor {
        var best: ?Sensor = null;
        var best_score: u8 = 0;
        var hwmon: usize = 0;
        while (hwmon < 256) : (hwmon += 1) {
            var root_buffer: [96]u8 = undefined;
            const root = std.fmt.bufPrint(&root_buffer, "{s}/hwmon{d}", .{ hwmon_root, hwmon }) catch continue;
            var path_buffer: [160]u8 = undefined;
            const name_path = std.fmt.bufPrint(&path_buffer, "{s}/name", .{root}) catch continue;
            var text_buffer: [80]u8 = undefined;
            const name = readText(io, name_path, &text_buffer) orelse continue;
            const device_score = cpuDeviceScore(name);
            if (device_score == 0) continue;

            var input: usize = 1;
            while (input <= 64) : (input += 1) {
                const input_path = std.fmt.bufPrint(&path_buffer, "{s}/temp{d}_input", .{ root, input }) catch continue;
                if (readTemperature(io, input_path) == null) continue;

                var label_path_buffer: [160]u8 = undefined;
                const label_path = std.fmt.bufPrint(&label_path_buffer, "{s}/temp{d}_label", .{ root, input }) catch continue;
                var label_buffer: [80]u8 = undefined;
                const label = readText(io, label_path, &label_buffer) orelse "";
                const score = device_score * 16 + temperatureLabelScore(label);
                if (score > best_score) {
                    best = fromPath(input_path);
                    best_score = score;
                }
            }
        }
        return best orelse discoverThermalZone(io, thermal_root);
    }

    pub fn read(self: *const Sensor, io: std.Io) ?f32 {
        if (@import("darwin.zig").enabled) {
            if (self.macos_sampler) |*sampler| return sampler.read();
        }
        return readTemperature(io, self.path[0..self.path_len]);
    }

    pub fn deinit(self: *Sensor) void {
        if (@import("darwin.zig").enabled) {
            if (self.macos_sampler) |*sampler| sampler.deinit();
        }
    }

    fn fromPath(path: []const u8) Sensor {
        var result: Sensor = .{};
        result.path_len = path.len;
        @memcpy(result.path[0..path.len], path);
        return result;
    }
};

fn discoverThermalZone(io: std.Io, root: []const u8) ?Sensor {
    var zone: usize = 0;
    while (zone < 256) : (zone += 1) {
        var path_buffer: [160]u8 = undefined;
        const type_path = std.fmt.bufPrint(&path_buffer, "{s}/thermal_zone{d}/type", .{ root, zone }) catch continue;
        var type_buffer: [80]u8 = undefined;
        const kind = readText(io, type_path, &type_buffer) orelse continue;
        if (!isCpuThermalZone(kind)) continue;
        const temp_path = std.fmt.bufPrint(&path_buffer, "{s}/thermal_zone{d}/temp", .{ root, zone }) catch continue;
        if (readTemperature(io, temp_path) != null) return Sensor.fromPath(temp_path);
    }
    return null;
}

fn readTemperature(io: std.Io, path: []const u8) ?f32 {
    var buffer: [48]u8 = undefined;
    const text = readText(io, path, &buffer) orelse return null;
    // Both hwmon and thermal-zone temperature inputs use millidegrees Celsius.
    const value = (std.fmt.parseFloat(f32, text) catch return null) / 1000.0;
    if (!std.math.isFinite(value) or value < -50 or value > 200) return null;
    return value;
}

fn readText(io: std.Io, path: []const u8, buffer: []u8) ?[]const u8 {
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
    defer file.close(io);
    const length = file.readPositionalAll(io, buffer, 0) catch return null;
    if (length == buffer.len) return null;
    return std.mem.trim(u8, buffer[0..length], " \t\r\n");
}

fn cpuDeviceScore(name: []const u8) u8 {
    const names = [_][]const u8{ "coretemp", "k10temp", "zenpower", "cpu_thermal", "x86_pkg_temp" };
    for (names) |candidate| {
        if (std.mem.eql(u8, name, candidate)) return 8;
    }
    if (isCpuThermalZone(name)) return 8;
    return 0;
}

fn temperatureLabelScore(label: []const u8) u8 {
    if (std.mem.startsWith(u8, label, "Package")) return 8;
    if (std.mem.eql(u8, label, "Tctl")) return 8;
    if (std.mem.eql(u8, label, "Tdie")) return 7;
    if (std.mem.startsWith(u8, label, "CPU")) return 6;
    if (std.mem.startsWith(u8, label, "Core 0")) return 5;
    return 1;
}

fn isCpuThermalZone(name: []const u8) bool {
    // Thermal hwmon replaces '-' with '_'; Rock64 exposes soc-thermal as a
    // thermal zone and soc_thermal through hwmon.
    const names = [_][]const u8{ "x86_pkg_temp", "cpu-thermal", "cpu_thermal", "soc-thermal", "soc_thermal" };
    for (names) |candidate| {
        if (std.mem.eql(u8, name, candidate)) return true;
    }
    return false;
}

test "CPU temperature sensor discovery" {
    var sensor = Sensor.discover(std.testing.io) orelse return;
    defer sensor.deinit();
    const value = sensor.read(std.testing.io) orelse return error.SensorDisappeared;
    try std.testing.expect(value > -50 and value < 200);
}

test "Rock64 temperature discovery accepts hwmon and thermal zone names" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    try tmp.dir.createDirPath(io, "hwmon/hwmon0");
    try tmp.dir.createDirPath(io, "thermal/thermal_zone0");
    try tmp.dir.writeFile(io, .{ .sub_path = "hwmon/hwmon0/name", .data = "soc_thermal\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "hwmon/hwmon0/temp1_input", .data = "42500\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "thermal/thermal_zone0/type", .data = "soc-thermal\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "thermal/thermal_zone0/temp", .data = "43750\n" });

    var root_buffer: [128]u8 = undefined;
    const root = root_buffer[0..try tmp.dir.realPath(io, &root_buffer)];
    var hwmon_buffer: [160]u8 = undefined;
    const hwmon_root = try std.fmt.bufPrint(&hwmon_buffer, "{s}/hwmon", .{root});
    var thermal_buffer: [160]u8 = undefined;
    const thermal_root = try std.fmt.bufPrint(&thermal_buffer, "{s}/thermal", .{root});

    const hwmon_sensor = Sensor.discoverAt(io, hwmon_root, thermal_root).?;
    try std.testing.expect(std.mem.endsWith(u8, hwmon_sensor.path[0..hwmon_sensor.path_len], "/temp1_input"));
    try std.testing.expectApproxEqAbs(@as(f32, 42.5), hwmon_sensor.read(io).?, 0.001);

    // A missing/unreadable hwmon input must still allow the thermal fallback.
    try tmp.dir.deleteFile(io, "hwmon/hwmon0/temp1_input");
    const thermal_sensor = Sensor.discoverAt(io, hwmon_root, thermal_root).?;
    try std.testing.expect(std.mem.endsWith(u8, thermal_sensor.path[0..thermal_sensor.path_len], "/temp"));
    try std.testing.expectApproxEqAbs(@as(f32, 43.75), thermal_sensor.read(io).?, 0.001);

    try tmp.dir.writeFile(io, .{ .sub_path = "thermal/thermal_zone0/type", .data = "gpu-thermal\n" });
    try std.testing.expect(Sensor.discoverAt(io, hwmon_root, thermal_root) == null);
}

test "sysfs temperatures use millidegrees even near zero and reject invalid values" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    var path_buffer: [160]u8 = undefined;
    try tmp.dir.writeFile(io, .{ .sub_path = "temp", .data = "500\n" });
    const path = path_buffer[0..try tmp.dir.realPathFile(io, "temp", &path_buffer)];
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), readTemperature(io, path).?, 0.001);
    try tmp.dir.writeFile(io, .{ .sub_path = "temp", .data = "-1000\n" });
    try std.testing.expectApproxEqAbs(@as(f32, -1), readTemperature(io, path).?, 0.001);
    for ([_][]const u8{ "nan\n", "inf\n", "201000\n", "invalid\n" }) |value| {
        try tmp.dir.writeFile(io, .{ .sub_path = "temp", .data = value });
        try std.testing.expect(readTemperature(io, path) == null);
    }
}
