const std = @import("std");

/// Return a chronological sample from a ring whose head is the next write
/// position. When the visible window is wider than the history, zero samples
/// are added on the left so the newest sample remains at the right edge.
pub fn visibleSample(history: anytype, head: usize, visible_count: usize, position: usize) f32 {
    if (position >= visible_count or history.len == 0) return 0;

    const shown = @min(history.len, visible_count);
    const left_padding = visible_count - shown;
    if (position < left_padding) return 0;

    const history_start = history.len - shown;
    const offset = history_start + position - left_padding;
    return @floatCast(history[(head + offset) % history.len]);
}

/// Build one Braille cell from two independent time samples. The same helper
/// is used by full-height and one-row graphs; height=1 is the minified form.
pub fn brailleMask(left: f32, right: f32, height: usize, row: usize) u8 {
    if (height == 0 or row >= height) return 0;
    const dot_height = height * 4;
    const left_filled = filledDots(left, dot_height);
    const right_filled = filledDots(right, dot_height);
    const left_bits = [_]u8{ 0x01, 0x02, 0x04, 0x40 };
    const right_bits = [_]u8{ 0x08, 0x10, 0x20, 0x80 };

    var mask: u8 = 0;
    var dot: usize = 0;
    while (dot < 4) : (dot += 1) {
        const y = row * 4 + dot;
        if (y >= dot_height - left_filled) mask |= left_bits[dot];
        if (y >= dot_height - right_filled) mask |= right_bits[dot];
    }
    return mask;
}

pub fn brailleMaskMirrored(left: f32, right: f32, height: usize, row: usize) u8 {
    if (height == 0 or row >= height) return 0;
    const dot_height = height * 4;
    const left_filled = filledDots(left, dot_height);
    const right_filled = filledDots(right, dot_height);
    const left_bits = [_]u8{ 0x01, 0x02, 0x04, 0x40 };
    const right_bits = [_]u8{ 0x08, 0x10, 0x20, 0x80 };

    var mask: u8 = 0;
    var dot: usize = 0;
    while (dot < 4) : (dot += 1) {
        const y = row * 4 + dot;
        if (y < left_filled) mask |= left_bits[dot];
        if (y < right_filled) mask |= right_bits[dot];
    }
    return mask;
}

fn filledDots(value: f32, height: usize) usize {
    const clamped = std.math.clamp(value, 0, 1);
    return @intFromFloat(@round(clamped * @as(f32, @floatFromInt(height))));
}

test "height-one graph is the minified tall graph" {
    try std.testing.expectEqual(@as(u8, 0x00), brailleMask(0, 0, 1, 0));
    try std.testing.expectEqual(@as(u8, 0x47), brailleMask(1, 0, 1, 0));
    try std.testing.expectEqual(@as(u8, 0xb8), brailleMask(0, 1, 1, 0));
    try std.testing.expectEqual(@as(u8, 0xff), brailleMask(1, 1, 1, 0));
    try std.testing.expectEqual(@as(u8, 0xe4), brailleMask(0.5, 0.5, 1, 0));
}

test "visible history is chronological and right aligned" {
    const history = [_]f32{ 0.75, 1.0, 0.25, 0.5 };
    try std.testing.expectEqual(@as(f32, 0), visibleSample(&history, 2, 6, 0));
    try std.testing.expectEqual(@as(f32, 0), visibleSample(&history, 2, 6, 1));
    try std.testing.expectEqual(@as(f32, 0.25), visibleSample(&history, 2, 6, 2));
    try std.testing.expectEqual(@as(f32, 0.5), visibleSample(&history, 2, 6, 3));
    try std.testing.expectEqual(@as(f32, 0.75), visibleSample(&history, 2, 6, 4));
    try std.testing.expectEqual(@as(f32, 1.0), visibleSample(&history, 2, 6, 5));
}
