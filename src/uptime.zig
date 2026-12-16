const std = @import("std");

pub fn readSeconds(io: std.Io) ?u64 {
    if (@import("darwin.zig").enabled) return @import("darwin.zig").uptimeSeconds();
    const file = std.Io.Dir.openFileAbsolute(io, "/proc/uptime", .{}) catch return null;
    defer file.close(io);
    var buffer: [64]u8 = undefined;
    const length = file.readPositionalAll(io, &buffer, 0) catch return null;
    if (length == buffer.len) return null;
    return parseSeconds(buffer[0..length]);
}

fn parseSeconds(data: []const u8) ?u64 {
    var fields = std.mem.tokenizeAny(u8, data, " \t\r\n");
    const value = std.fmt.parseFloat(f64, fields.next() orelse return null) catch return null;
    if (!std.math.isFinite(value) or value < 0 or value > @as(f64, @floatFromInt(std.math.maxInt(u64)))) return null;
    return @intFromFloat(@floor(value));
}

test "uptime parses the active seconds field" {
    try std.testing.expectEqual(@as(?u64, 12345), parseSeconds("12345.67 98765.43\n"));
    try std.testing.expectEqual(@as(?u64, 0), parseSeconds("0.25 1.0"));
    try std.testing.expectEqual(@as(?u64, null), parseSeconds("invalid"));
    try std.testing.expectEqual(@as(?u64, null), parseSeconds("-1.0 0.0"));
}
