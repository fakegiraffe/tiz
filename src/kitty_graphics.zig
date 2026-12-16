const std = @import("std");
const config = @import("config.zig");

const payload_bytes = 3072; // Encodes to the protocol's 4096-byte base64 limit.
const Pixel = [4]u8;
const transparent_pixel: Pixel = .{ 0, 0, 0, 0 };
const z_ok: c_int = 0;
const z_best_speed: c_int = 1;

const Zlib = @import("zlib.zig").Library;

pub const CellSize = struct {
    width: usize,
    height: usize,
};

pub const FrameStrategy = enum {
    replace_before_delete,
    clear_before_replace,
};

/// Reusable, allocation-stable encoder for native-resolution graph canvases.
/// Text layout remains owned by render.zig; this module only rasterizes a graph
/// at the current cursor and emits the Kitty graphics protocol transport.
pub const Context = struct {
    allocator: std.mem.Allocator,
    cell: ?CellSize = null,
    cap: config.MiniGraphCap = .rounded,
    columns: usize = 0,
    rows: usize = 0,
    pixel_width: usize = 0,
    pixel_height: usize = 0,
    pixels: std.ArrayList(Pixel) = .empty,
    gradient_rows: std.ArrayList(config.Color) = .empty,
    gradient_ready: bool = false,
    compressed: std.ArrayList(u8) = .empty,
    frame_strategy: FrameStrategy = .replace_before_delete,
    frame_z_index: i32 = 1,
    previous_z_index: ?i32 = null,
    zlib: ?Zlib = null,

    pub fn init(allocator: std.mem.Allocator) Context {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Context) void {
        if (self.zlib) |*library| library.deinit();
        self.pixels.deinit(self.allocator);
        self.gradient_rows.deinit(self.allocator);
        self.compressed.deinit(self.allocator);
    }

    pub fn setCellSize(self: *Context, cell: ?CellSize) void {
        self.cell = cell;
    }

    pub fn setCap(self: *Context, cap: config.MiniGraphCap) void {
        self.cap = cap;
    }

    pub fn setFrameStrategy(self: *Context, strategy: FrameStrategy) void {
        self.frame_strategy = strategy;
        self.previous_z_index = null;
        self.frame_z_index = 1;
    }

    pub fn enabled(self: *const Context) bool {
        return self.cell != null;
    }

    /// Bracket text and graphics in synchronized output. Successive frames use
    /// different z-index banks so the previous graph remains visible until its
    /// complete replacement has been transmitted.
    pub fn beginFrame(self: *Context, writer: anytype) !void {
        if (!self.enabled()) return;
        if (self.frame_strategy == .clear_before_replace) {
            try writer.writeAll("\x1b[?2026h\x1b_Ga=d,d=A,q=2\x1b\\");
            return;
        }
        self.frame_z_index = if (self.previous_z_index == 1) 2 else 1;
        try writer.writeAll("\x1b[?2026h");
    }

    pub fn endFrame(self: *Context, writer: anytype) !void {
        if (!self.enabled()) return;
        if (self.frame_strategy == .replace_before_delete) {
            if (self.previous_z_index) |previous| {
                try writer.print("\x1b_Ga=d,d=Z,z={d},q=2\x1b\\", .{previous});
            }
            self.previous_z_index = self.frame_z_index;
        }
        try writer.writeAll("\x1b[?2026l");
    }

    pub fn beginGraph(self: *Context, columns: usize, rows: usize) !void {
        const cell = self.cell orelse return error.GraphicsDisabled;
        if (columns == 0 or rows == 0 or cell.width == 0 or cell.height == 0) return error.InvalidGraphSize;

        self.columns = columns;
        self.rows = rows;
        self.pixel_width = try std.math.mul(usize, columns, cell.width);
        self.pixel_height = try std.math.mul(usize, rows, cell.height);
        const pixel_count = try std.math.mul(usize, self.pixel_width, self.pixel_height);
        try self.pixels.resize(self.allocator, pixel_count);
        @memset(self.pixels.items, transparent_pixel);
        self.gradient_ready = false;
    }

    /// Draw one logical history sample. Sample boundaries are integer pixel
    /// boundaries derived from the complete graph width, so odd-width cells do
    /// not require resampling or fractional coordinates.
    pub fn drawBar(
        self: *Context,
        sample_index: usize,
        sample_count: usize,
        activity: f32,
        idle: config.Color,
        active: config.Color,
    ) void {
        _ = self.cell orelse return;
        if (sample_count == 0 or sample_index >= sample_count or self.pixel_width == 0) return;

        const left = sample_index * self.pixel_width / sample_count;
        const right = (sample_index + 1) * self.pixel_width / sample_count;
        if (right <= left) return;

        const normalized = if (std.math.isFinite(activity)) std.math.clamp(activity, 0, 1) else 0;
        const bar_height = pixelBarHeight(normalized, self.pixel_height);
        const top = self.pixel_height - bar_height;
        const color = if (normalized <= 0) idle else active;

        var y = top;
        while (y < self.pixel_height) : (y += 1) {
            const round_top = self.cap == .rounded and normalized > 0 and bar_height > 1 and right - left > 2 and y == top;
            const rounded_inset: usize = @intFromBool(round_top);
            self.fillSpan(y, left + rounded_inset, right - rounded_inset, color);
        }
    }

    /// Draw one sample in a tall history graph. Colors follow the graph's
    /// vertical scale, and mirrored graphs grow downward from their top edge.
    pub fn drawGradientBar(
        self: *Context,
        sample_index: usize,
        sample_count: usize,
        activity: f32,
        mirrored: bool,
        idle: config.Color,
        start: config.Color,
        middle: config.Color,
        end: config.Color,
    ) !void {
        _ = self.cell orelse return;
        if (sample_count == 0 or sample_index >= sample_count or self.pixel_width == 0 or self.pixel_height == 0) return;

        const left = sample_index * self.pixel_width / sample_count;
        const right = (sample_index + 1) * self.pixel_width / sample_count;
        if (right <= left) return;

        const normalized = normalizedActivity(activity);
        if (normalized > 0) try self.prepareGradientRows(mirrored, start, middle, end);
        const bar_height = pixelBarHeight(normalized, self.pixel_height);
        const first_y = if (mirrored) @as(usize, 0) else self.pixel_height - bar_height;
        const last_y = if (mirrored) bar_height else self.pixel_height;
        var y = first_y;
        while (y < last_y) : (y += 1) {
            const cap_y = if (mirrored) y + 1 == last_y else y == first_y;
            const round_cap = self.cap == .rounded and normalized > 0 and bar_height > 1 and right - left > 2 and cap_y;
            const inset: usize = @intFromBool(round_cap);
            const color = if (normalized <= 0)
                idle
            else
                self.gradient_rows.items[y];
            self.fillSpan(y, left + inset, right - inset, color);
        }
    }

    pub fn finishGraph(self: *Context, writer: anytype) !void {
        _ = self.cell orelse return error.GraphicsDisabled;
        if (self.columns == 0 or self.rows == 0 or self.pixels.items.len == 0) return error.InvalidGraphSize;

        const bytes = try self.compressPixels();
        var offset: usize = 0;
        var first = true;
        while (offset < bytes.len) {
            const end = @min(offset + payload_bytes, bytes.len);
            const more = end < bytes.len;
            if (first) {
                try writer.print(
                    "\x1b_Ga=T,f=32,s={d},v={d},c={d},r={d},C=1,z={d},o=z,N=1,q=2,m={d};",
                    .{ self.pixel_width, self.pixel_height, self.columns, self.rows, self.frame_z_index, @intFromBool(more) },
                );
                first = false;
            } else {
                try writer.print("\x1b_Gm={d},q=2;", .{@intFromBool(more)});
            }
            try std.base64.standard.Encoder.encodeWriter(writer, bytes[offset..end]);
            try writer.writeAll("\x1b\\");
            offset = end;
        }

        try writeSpaces(writer, self.columns);
    }

    fn compressPixels(self: *Context) ![]const u8 {
        if (self.zlib == null) self.zlib = try Zlib.init();
        const zlib = &self.zlib.?;
        const pixel_bytes = std.mem.sliceAsBytes(self.pixels.items);
        const maximum_size: usize = @intCast(zlib.bound(@intCast(pixel_bytes.len)));
        try self.compressed.resize(self.allocator, maximum_size);
        var compressed_size: c_ulong = @intCast(maximum_size);
        if (zlib.compress(
            self.compressed.items.ptr,
            &compressed_size,
            pixel_bytes.ptr,
            @intCast(pixel_bytes.len),
            z_best_speed,
        ) != z_ok) return error.CompressionFailed;
        self.compressed.shrinkRetainingCapacity(@intCast(compressed_size));
        return self.compressed.items;
    }

    fn fillSpan(self: *Context, y: usize, left: usize, right: usize, color: config.Color) void {
        const row = y * self.pixel_width;
        @memset(self.pixels.items[row + left .. row + right], rgba(color));
    }

    fn prepareGradientRows(
        self: *Context,
        mirrored: bool,
        start: config.Color,
        middle: config.Color,
        end: config.Color,
    ) !void {
        if (self.gradient_ready) return;
        try self.gradient_rows.resize(self.allocator, self.pixel_height);
        for (self.gradient_rows.items, 0..) |*color, y| {
            color.* = gradientColor(verticalLevel(y, self.pixel_height, mirrored), start, middle, end);
        }
        self.gradient_ready = true;
    }

    fn writeSpaces(writer: anytype, count: usize) !void {
        const spaces = "                                                                ";
        var remaining = count;
        while (remaining > 0) {
            const length = @min(remaining, spaces.len);
            try writer.writeAll(spaces[0..length]);
            remaining -= length;
        }
    }
};

fn rgba(color: config.Color) Pixel {
    return .{ color.r, color.g, color.b, 0xff };
}

fn normalizedActivity(value: f32) f32 {
    return if (std.math.isFinite(value)) std.math.clamp(value, 0, 1) else 0;
}

fn pixelBarHeight(activity: f32, height: usize) usize {
    if (height == 0) return 0;
    if (activity <= 0) return 1;
    return @min(height, @max(@as(usize, 1), @as(usize, @intFromFloat(@ceil(activity * @as(f32, @floatFromInt(height)))))));
}

fn verticalLevel(y: usize, height: usize, mirrored: bool) f32 {
    if (height == 0) return 0;
    const numerator = if (mirrored) y + 1 else height - y;
    return @as(f32, @floatFromInt(numerator)) / @as(f32, @floatFromInt(height));
}

fn gradientColor(level: f32, start: config.Color, middle: config.Color, end: config.Color) config.Color {
    const heat = smoothstep(std.math.clamp(level, 0, 1));
    if (heat < 0.5) return lerp(start, middle, smoothstep(heat * 2));
    return lerp(middle, end, smoothstep((heat - 0.5) * 2));
}

fn lerp(from: config.Color, to: config.Color, amount: f32) config.Color {
    const value = std.math.clamp(amount, 0, 1);
    return .{
        .r = @intFromFloat(@round(@as(f32, @floatFromInt(from.r)) + (@as(f32, @floatFromInt(to.r)) - @as(f32, @floatFromInt(from.r))) * value)),
        .g = @intFromFloat(@round(@as(f32, @floatFromInt(from.g)) + (@as(f32, @floatFromInt(to.g)) - @as(f32, @floatFromInt(from.g))) * value)),
        .b = @intFromFloat(@round(@as(f32, @floatFromInt(from.b)) + (@as(f32, @floatFromInt(to.b)) - @as(f32, @floatFromInt(from.b))) * value)),
    };
}

fn smoothstep(value: f32) f32 {
    const clamped = std.math.clamp(value, 0, 1);
    return clamped * clamped * (3.0 - 2.0 * clamped);
}

test "kitty graph uses native cell pixels and rounded opaque bars by default" {
    var context = Context.init(std.testing.allocator);
    defer context.deinit();
    context.setCellSize(.{ .width = 7, .height = 10 });
    try context.beginGraph(2, 1);
    context.drawBar(0, 4, 0, .{ .r = 1, .g = 2, .b = 3 }, .{ .r = 4, .g = 5, .b = 6 });
    context.drawBar(1, 4, 0.5, .{ .r = 1, .g = 2, .b = 3 }, .{ .r = 4, .g = 5, .b = 6 });

    try std.testing.expectEqual(@as(usize, 14 * 10), context.pixels.items.len);
    const baseline = 9 * 14;
    try std.testing.expectEqual(@as(Pixel, .{ 1, 2, 3, 255 }), context.pixels.items[baseline]);
    const rounded_corner = 5 * 14 + 3;
    try std.testing.expectEqual(transparent_pixel, context.pixels.items[rounded_corner]);
    const rounded_top = 5 * 14 + 4;
    try std.testing.expectEqual(@as(Pixel, .{ 4, 5, 6, 255 }), context.pixels.items[rounded_top]);
    const active_body = 6 * 14 + 3;
    try std.testing.expectEqual(@as(Pixel, .{ 4, 5, 6, 255 }), context.pixels.items[active_body]);
    const transparent = 4 * 14 + 3;
    try std.testing.expectEqual(transparent_pixel, context.pixels.items[transparent]);

    context.setCap(.block);
    try context.beginGraph(2, 1);
    context.drawBar(1, 4, 0.5, .{ .r = 1, .g = 2, .b = 3 }, .{ .r = 4, .g = 5, .b = 6 });
    const block_corner = 5 * 14 + 3;
    try std.testing.expectEqual(@as(Pixel, .{ 4, 5, 6, 255 }), context.pixels.items[block_corner]);
}

test "kitty graph emits compressed native-size placement without moving cursor" {
    var context = Context.init(std.testing.allocator);
    defer context.deinit();
    context.setCellSize(.{ .width = 8, .height = 16 });
    try context.beginGraph(3, 1);
    for (0..6) |sample_index| {
        context.drawBar(sample_index, 6, 0.5, .{ .r = 1, .g = 2, .b = 3 }, .{ .r = 4, .g = 5, .b = 6 });
    }

    const raw_pixels = std.mem.sliceAsBytes(context.pixels.items);
    const compressed = try context.compressPixels();
    var restored: [3 * 8 * 16 * 4]u8 = undefined;
    var restored_size: c_ulong = restored.len;
    try std.testing.expectEqual(z_ok, context.zlib.?.decompress(
        &restored,
        &restored_size,
        compressed.ptr,
        @intCast(compressed.len),
    ));
    try std.testing.expectEqualSlices(u8, raw_pixels, restored[0..@intCast(restored_size)]);

    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try context.finishGraph(&output.writer);

    try std.testing.expect(std.mem.startsWith(u8, output.written(), "\x1b_Ga=T,f=32,s=24,v=16,c=3,r=1,C=1,z=1,o=z"));
    try std.testing.expect(std.mem.endsWith(u8, output.written(), "\x1b\\   "));
}

test "kitty frame replaces graphs before deleting the previous z-index bank" {
    var context = Context.init(std.testing.allocator);
    defer context.deinit();
    context.setCellSize(.{ .width = 2, .height = 2 });

    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();

    try context.beginFrame(&output.writer);
    try context.beginGraph(1, 1);
    context.drawBar(0, 2, 0.5, .{ .r = 1, .g = 2, .b = 3 }, .{ .r = 4, .g = 5, .b = 6 });
    try context.finishGraph(&output.writer);
    try context.endFrame(&output.writer);
    try std.testing.expect(std.mem.startsWith(u8, output.written(), "\x1b[?2026h\x1b_Ga=T"));
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "z=1") != null);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "a=d") == null);
    try std.testing.expect(std.mem.endsWith(u8, output.written(), "\x1b[?2026l"));

    output.clearRetainingCapacity();
    try context.beginFrame(&output.writer);
    try context.beginGraph(1, 1);
    context.drawBar(0, 2, 0.75, .{ .r = 1, .g = 2, .b = 3 }, .{ .r = 4, .g = 5, .b = 6 });
    try context.finishGraph(&output.writer);
    try context.endFrame(&output.writer);

    const replacement = std.mem.indexOf(u8, output.written(), "a=T") orelse return error.TestExpectedEqual;
    const retirement = std.mem.indexOf(u8, output.written(), "a=d,d=Z,z=1") orelse return error.TestExpectedEqual;
    try std.testing.expect(replacement < retirement);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "C=1,z=2") != null);
    try std.testing.expect(std.mem.endsWith(u8, output.written(), "\x1b_Ga=d,d=Z,z=1,q=2\x1b\\\x1b[?2026l"));

    output.clearRetainingCapacity();
    try context.beginFrame(&output.writer);
    try context.beginGraph(1, 1);
    context.drawBar(0, 2, 1, .{ .r = 1, .g = 2, .b = 3 }, .{ .r = 4, .g = 5, .b = 6 });
    try context.finishGraph(&output.writer);
    try context.endFrame(&output.writer);
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "C=1,z=1") != null);
    try std.testing.expect(std.mem.endsWith(u8, output.written(), "\x1b_Ga=d,d=Z,z=2,q=2\x1b\\\x1b[?2026l"));
}

test "kitty frame retains clear-first compatibility for multiplexers" {
    var context = Context.init(std.testing.allocator);
    defer context.deinit();
    context.setCellSize(.{ .width = 2, .height = 2 });
    context.setFrameStrategy(.clear_before_replace);

    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try context.beginFrame(&output.writer);
    try context.beginGraph(1, 1);
    context.drawBar(0, 2, 1, .{ .r = 1, .g = 2, .b = 3 }, .{ .r = 4, .g = 5, .b = 6 });
    try context.finishGraph(&output.writer);
    try context.endFrame(&output.writer);

    try std.testing.expect(std.mem.startsWith(
        u8,
        output.written(),
        "\x1b[?2026h\x1b_Ga=d,d=A,q=2\x1b\\\x1b_Ga=T",
    ));
    try std.testing.expect(std.mem.indexOf(u8, output.written(), "d=Z") == null);
    try std.testing.expect(std.mem.endsWith(u8, output.written(), "\x1b[?2026l"));
}

test "kitty tall graph rasterizes the full cell canvas and mirrored cap" {
    var context = Context.init(std.testing.allocator);
    defer context.deinit();
    context.setCellSize(.{ .width = 6, .height = 8 });
    try context.beginGraph(2, 2);
    try context.drawGradientBar(
        0,
        4,
        0.5,
        true,
        .{ .r = 1, .g = 2, .b = 3 },
        .{ .r = 10, .g = 20, .b = 30 },
        .{ .r = 40, .g = 50, .b = 60 },
        .{ .r = 70, .g = 80, .b = 90 },
    );

    try std.testing.expectEqual(@as(usize, 12 * 16), context.pixels.items.len);
    const body = 0 * 12 + 0;
    try std.testing.expectEqual(@as(u8, 0xff), context.pixels.items[body][3]);
    const cap_corner = 7 * 12 + 0;
    try std.testing.expectEqual(transparent_pixel, context.pixels.items[cap_corner]);
    const beyond = 8 * 12 + 1;
    try std.testing.expectEqual(transparent_pixel, context.pixels.items[beyond]);
}

test "typical tall graph transport stays bounded after compression" {
    var context = Context.init(std.testing.allocator);
    defer context.deinit();
    context.setCellSize(.{ .width = 8, .height = 16 });
    try context.beginGraph(160, 20);
    for (0..320) |sample_index| {
        const activity = @as(f32, @floatFromInt((sample_index * 37) % 101)) / 100.0;
        try context.drawGradientBar(
            sample_index,
            320,
            activity,
            false,
            .{ .r = 0x33, .g = 0x33, .b = 0x33 },
            .{ .r = 0x23, .g = 0x8f, .b = 0xff },
            .{ .r = 0x10, .g = 0xee, .b = 0x9c },
            .{ .r = 0xff, .g = 0x00, .b = 0x80 },
        );
    }

    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try context.finishGraph(&output.writer);
    try std.testing.expect(output.written().len < 256 * 1024);
}
