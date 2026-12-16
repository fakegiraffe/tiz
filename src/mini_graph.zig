const std = @import("std");

/// Mini graphs retain two chronological samples per terminal cell. The text
/// fallback maps them to the left and right Braille dot columns; pixel-capable
/// renderers can draw the same samples independently inside the cell.
pub const samples_per_cell = 2;

pub const Sample = struct {
    activity: f32 = 0,
    heat: f32 = 0,
};

/// Clamp collector data before it reaches glyph or color calculations. A
/// broken collector value should render as idle rather than producing an
/// invalid float-to-integer conversion.
pub fn sample(activity: f32, heat: f32) Sample {
    return .{
        .activity = normalized(activity),
        .heat = normalized(heat),
    };
}

/// Return one sample from a chronological, right-aligned view of a ring.
/// `head` is the next write position. Histories wider than the graph are
/// clipped on the left; graphs wider than the history are padded on the left.
pub fn visibleSample(history: anytype, head: usize, width: usize, column: usize) Sample {
    const value = visibleValue(history, head, width, column);
    return sample(value, value);
}

/// The raw counterpart is used when a parallel ring carries a physical value,
/// such as temperature, that must be normalized by its own scale.
pub fn visibleValue(history: anytype, head: usize, width: usize, column: usize) f32 {
    if (column >= width or history.len == 0) return 0;

    const shown = @min(history.len, width);
    const left_padding = width - shown;
    if (column < left_padding) return 0;

    const history_offset = history.len - shown + column - left_padding;
    return @floatCast(history[(head + history_offset) % history.len]);
}

/// Build one height-one Braille glyph from two independent time samples. Each
/// sample owns exactly one dot column. Both columns share the glyph's terminal
/// foreground color, which is why color selection happens after this step.
pub fn mask(left: Sample, right: Sample) u8 {
    return columnMask(left, .left) | columnMask(right, .right);
}

const Side = enum { left, right };

fn columnMask(value: Sample, side: Side) u8 {
    const bars = switch (side) {
        .left => [_]u8{ 0x40, 0x44, 0x46, 0x47 },
        .right => [_]u8{ 0x80, 0xa0, 0xb0, 0xb8 },
    };
    if (value.activity <= 0) return bars[0];
    const filled: usize = @intFromFloat(@ceil(value.activity * 4.0));
    return bars[@min(filled, bars.len) - 1];
}

fn normalized(value: f32) f32 {
    if (!std.math.isFinite(value) or value <= 0) return 0;
    return @min(value, 1);
}

test "mini graph keeps samples in independent Braille columns" {
    const idle = sample(0, 0);
    try std.testing.expectEqual(@as(u8, 0xc0), mask(idle, idle));
    try std.testing.expectEqual(@as(u8, 0xc0), mask(sample(0.01, 0.01), idle));
    try std.testing.expectEqual(@as(u8, 0xc4), mask(sample(0.251, 0.251), idle));
    try std.testing.expectEqual(@as(u8, 0xe0), mask(idle, sample(0.5, 0.5)));
    try std.testing.expectEqual(@as(u8, 0xf6), mask(sample(0.75, 0.75), sample(0.75, 0.75)));
    try std.testing.expectEqual(@as(u8, 0xff), mask(sample(1, 1), sample(1, 1)));
}

test "mini history is chronological and right aligned by sample position" {
    const history = [_]f32{ 0.75, 1.0, 0.25, 0.5 };
    try std.testing.expectEqual(@as(f32, 0), visibleSample(&history, 2, 6, 0).activity);
    try std.testing.expectEqual(@as(f32, 0), visibleSample(&history, 2, 6, 1).activity);
    try std.testing.expectEqual(@as(f32, 0.25), visibleSample(&history, 2, 6, 2).activity);
    try std.testing.expectEqual(@as(f32, 0.5), visibleSample(&history, 2, 6, 3).activity);
    try std.testing.expectEqual(@as(f32, 0.75), visibleSample(&history, 2, 6, 4).activity);
    try std.testing.expectEqual(@as(f32, 1.0), visibleSample(&history, 2, 6, 5).activity);
}

test "mini history keeps an impulse in one chronological sample column" {
    const history = [_]f32{ 1, 0, 0, 0 };
    const idle = sample(0, 0);
    try std.testing.expectEqual(@as(u8, 0xf8), mask(idle, visibleSample(&history, 1, 4, 3)));
    try std.testing.expectEqual(@as(u8, 0xc7), mask(visibleSample(&history, 2, 4, 2), idle));
    try std.testing.expectEqual(@as(u8, 0xc0), mask(idle, visibleSample(&history, 2, 4, 3)));
}

test "invalid samples safely become idle" {
    try std.testing.expectEqual(@as(f32, 0), sample(std.math.nan(f32), 0).activity);
    try std.testing.expectEqual(@as(f32, 0), sample(-1, -1).activity);
    try std.testing.expectEqual(@as(f32, 1), sample(2, 2).activity);
}
