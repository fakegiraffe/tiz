const std = @import("std");

const stdin_fd = std.posix.STDIN_FILENO;
var stop_requested = std.atomic.Value(bool).init(false);

pub const Size = struct {
    rows: usize,
    cols: usize,
    pixel_width: usize = 0,
    pixel_height: usize = 0,
};

pub const CellSize = struct {
    width: usize,
    height: usize,
};

pub const Key = union(enum) {
    character: u8,
    escape,
    backspace,
    up,
    down,
    left,
    right,
    enter,
};

pub const KeyDecoder = struct {
    // ESC also begins CSI and SS3 sequences. Give a split arrow time to
    // arrive, without making a lone Escape wait for the next sample.
    const escape_delay = 40 * std.time.ns_per_ms;
    escape_deadline: ?i96 = null,
    in_sequence: bool = false,

    pub fn next(self: *KeyDecoder, input: *[]const u8, now: i96) ?Key {
        while (true) {
            if (self.escape_deadline) |deadline| {
                if (input.len == 0 and now < deadline) return null;
                self.escape_deadline = null;
                // Leave any unrelated byte for the next call.
                if (input.len == 0 or (input.*[0] != '[' and input.*[0] != 'O')) return .escape;
                input.* = input.*[1..];
                self.in_sequence = true;
            }
            if (input.len == 0) return null;
            const byte = input.*[0];
            input.* = input.*[1..];
            if (byte == 0x1b) {
                self.in_sequence = false;
                self.escape_deadline = now + escape_delay;
                continue;
            }
            if (self.in_sequence) {
                if (byte >= 0x20 and byte <= 0x3f) continue;
                self.in_sequence = false;
                return switch (byte) {
                    'A' => .up,
                    'B' => .down,
                    'C' => .right,
                    'D' => .left,
                    else => continue,
                };
            }
            return switch (byte) {
                '\r', '\n' => .enter,
                0x08, 0x7f => .backspace,
                ' '...'~' => .{ .character = byte },
                else => continue,
            };
        }
    }
};

pub const Session = struct {
    original: std.posix.termios,
    io: std.Io,

    pub fn start(io: std.Io) !Session {
        const original = try std.posix.tcgetattr(stdin_fd);
        var raw = original;
        raw.lflag.ICANON = false;
        raw.lflag.ECHO = false;
        raw.cc[@backingInt(std.posix.V.MIN)] = 0;
        raw.cc[@backingInt(std.posix.V.TIME)] = 0;
        try std.posix.tcsetattr(stdin_fd, .NOW, raw);
        installSignalHandlers();

        var session = Session{ .original = original, .io = io };
        errdefer session.stop();
        try writeControl(io, "\x1b[?1049h\x1b[?25l\x1b[2J");
        return session;
    }

    pub fn stop(self: *Session) void {
        std.posix.tcsetattr(stdin_fd, .NOW, self.original) catch {};
        writeControl(self.io, "\x1b[?2026l\x1b[0m\x1b[?25h\x1b[?1049l") catch {};
    }
};

pub fn stopRequested() bool {
    return stop_requested.load(.acquire);
}

pub fn getSize() Size {
    var value: std.posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
    const rc = if (@import("builtin").os.tag == .macos)
        std.c.ioctl(std.posix.STDOUT_FILENO, std.posix.T.IOCGWINSZ, &value)
    else
        std.posix.system.ioctl(std.posix.STDOUT_FILENO, std.posix.T.IOCGWINSZ, @intFromPtr(&value));
    if (std.posix.errno(rc) == .SUCCESS and value.row > 0 and value.col > 0) {
        return .{
            .rows = value.row,
            .cols = value.col,
            .pixel_width = value.xpixel,
            .pixel_height = value.ypixel,
        };
    }
    return .{ .rows = 24, .cols = 80 };
}

/// A native-resolution image must match whole terminal cells exactly. If the
/// PTY does not expose usable pixel dimensions, callers can query the terminal
/// for its exact cell pitch rather than resample a guessed bitmap.
pub fn exactCellSize(size: Size) ?CellSize {
    if (size.rows == 0 or size.cols == 0 or size.pixel_width == 0 or size.pixel_height == 0) return null;
    if (size.pixel_width % size.cols != 0 or size.pixel_height % size.rows != 0) return null;
    const width = size.pixel_width / size.cols;
    const height = size.pixel_height / size.rows;
    if (width == 0 or height == 0) return null;
    return .{ .width = width, .height = height };
}

/// Prefer exact PTY geometry, then ask the terminal for its authoritative
/// character-cell pixel size. Ghostty can report a padded surface through
/// TIOCGWINSZ whose totals are not evenly divisible by the cell grid even
/// though the cells themselves have exact integer dimensions.
pub fn detectCellSize(io: std.Io, size: Size) ?CellSize {
    return exactCellSize(size) orelse queryCellSize(io);
}

/// Fast-path direct terminals without a startup query. Multiplexers are never
/// accepted from inherited outer-terminal variables alone; they must prove
/// that the protocol reaches the pane with the query in detectKittyGraphics.
pub fn supportsKittyGraphics(environ: anytype) bool {
    return supportsKittyGraphicsEnvironment(
        environ.get("TERM") orelse "",
        environ.get("KITTY_WINDOW_ID") != null,
        environ.get("GHOSTTY_RESOURCES_DIR") != null or
            std.mem.eql(u8, environ.get("TERM_PROGRAM") orelse "", "ghostty"),
        environ.get("ZELLIJ") != null,
        environ.get("TMUX") != null,
    );
}

pub fn insideMultiplexer(environ: anytype) bool {
    return isMultiplexerEnvironment(
        environ.get("TERM") orelse "",
        environ.get("ZELLIJ") != null,
        environ.get("TMUX") != null,
    );
}

/// Query the protocol when environment variables cannot establish support.
/// This allows compatible terminals beyond Kitty/Ghostty and newer
/// multiplexers such as Zellij to advertise what actually reaches the pane.
pub fn detectKittyGraphics(io: std.Io, environ: anytype) bool {
    if (supportsKittyGraphics(environ)) return true;
    return probeKittyGraphics(io);
}

fn probeKittyGraphics(io: std.Io) bool {
    const query = "\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\\x1b[c";
    writeControl(io, query) catch return false;

    var matcher: GraphicsReplyMatcher = .{};
    var attempts: usize = 0;
    while (attempts < 4) : (attempts += 1) {
        var descriptors = [_]std.posix.pollfd{.{
            .fd = stdin_fd,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        const ready = std.posix.poll(&descriptors, 25) catch return false;
        if (ready <= 0 or (descriptors[0].revents & std.posix.POLL.IN) == 0) continue;

        var response: [512]u8 = undefined;
        const count = std.posix.read(stdin_fd, &response) catch return false;
        for (response[0..count]) |byte| if (matcher.feed(byte)) return true;
    }
    return false;
}

fn queryCellSize(io: std.Io) ?CellSize {
    writeControl(io, "\x1b[16t") catch return null;

    var matcher: CellSizeReplyMatcher = .{};
    var attempts: usize = 0;
    while (attempts < 4) : (attempts += 1) {
        var descriptors = [_]std.posix.pollfd{.{
            .fd = stdin_fd,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        const ready = std.posix.poll(&descriptors, 25) catch return null;
        if (ready <= 0 or (descriptors[0].revents & std.posix.POLL.IN) == 0) continue;

        var response: [512]u8 = undefined;
        const count = std.posix.read(stdin_fd, &response) catch return null;
        for (response[0..count]) |byte| if (matcher.feed(byte)) |cell| return cell;
    }
    return null;
}

const GraphicsReplyMatcher = struct {
    matched: usize = 0,

    fn feed(self: *GraphicsReplyMatcher, byte: u8) bool {
        const prefix = "\x1b_Gi=31;";
        if (byte == prefix[self.matched]) {
            self.matched += 1;
            if (self.matched == prefix.len) return true;
        } else {
            self.matched = @intFromBool(byte == prefix[0]);
        }
        return false;
    }
};

const CellSizeReplyMatcher = struct {
    state: enum { ground, escape, kind, first_separator, height, width } = .ground,
    height: usize = 0,
    width: usize = 0,
    digits: bool = false,

    fn feed(self: *CellSizeReplyMatcher, byte: u8) ?CellSize {
        switch (self.state) {
            .ground => self.startIfControl(byte),
            .escape => if (byte == '[') {
                self.state = .kind;
            } else {
                self.resetAt(byte);
            },
            .kind => if (byte == '6') {
                self.state = .first_separator;
            } else {
                self.resetAt(byte);
            },
            .first_separator => if (byte == ';') {
                self.state = .height;
                self.digits = false;
            } else {
                self.resetAt(byte);
            },
            .height => if (std.ascii.isDigit(byte)) {
                if (!self.appendDigit(&self.height, byte)) self.resetAt(byte);
            } else if (byte == ';' and self.digits and self.height > 0) {
                self.state = .width;
                self.digits = false;
            } else {
                self.resetAt(byte);
            },
            .width => if (std.ascii.isDigit(byte)) {
                if (!self.appendDigit(&self.width, byte)) self.resetAt(byte);
            } else if (byte == 't' and self.digits and self.width > 0) {
                const result: CellSize = .{ .width = self.width, .height = self.height };
                self.* = .{};
                return result;
            } else {
                self.resetAt(byte);
            },
        }
        return null;
    }

    fn appendDigit(self: *CellSizeReplyMatcher, target: *usize, byte: u8) bool {
        const digit: usize = byte - '0';
        if (target.* > (4096 - digit) / 10) return false;
        target.* = target.* * 10 + digit;
        self.digits = true;
        return true;
    }

    fn startIfControl(self: *CellSizeReplyMatcher, byte: u8) void {
        if (byte == 0x1b) {
            self.state = .escape;
        } else if (byte == 0x9b) {
            self.state = .kind;
        }
    }

    fn resetAt(self: *CellSizeReplyMatcher, byte: u8) void {
        self.* = .{};
        self.startIfControl(byte);
    }
};

fn supportsKittyGraphicsEnvironment(term: []const u8, kitty: bool, ghostty: bool, zellij: bool, tmux: bool) bool {
    if (isMultiplexerEnvironment(term, zellij, tmux)) return false;
    return kitty or ghostty or
        std.mem.eql(u8, term, "xterm-kitty") or
        std.mem.eql(u8, term, "xterm-ghostty");
}

fn isMultiplexerEnvironment(term: []const u8, zellij: bool, tmux: bool) bool {
    return zellij or tmux or std.mem.startsWith(u8, term, "screen") or std.mem.startsWith(u8, term, "tmux");
}

fn writeControl(io: std.Io, bytes: []const u8) !void {
    var buffer: [64]u8 = undefined;
    var writer = std.Io.File.stdout().writer(io, &buffer);
    try writer.interface.writeAll(bytes);
    try writer.interface.flush();
}

fn installSignalHandlers() void {
    const action: std.posix.Sigaction = .{
        .handler = .{ .handler = handleSignal },
        .mask = std.mem.zeroes(std.posix.sigset_t),
        .flags = 0,
    };
    std.posix.sigaction(.INT, &action, null);
    std.posix.sigaction(.TERM, &action, null);
}

fn handleSignal(_: std.posix.SIG) callconv(.c) void {
    stop_requested.store(true, .release);
}

test "key decoder handles fragmented and alternate arrow sequences" {
    var decoder: KeyDecoder = .{};
    var input: []const u8 = "\x1b";
    try std.testing.expect(decoder.next(&input, 0) == null);
    input = "[";
    try std.testing.expect(decoder.next(&input, 1) == null);
    try std.testing.expect(decoder.escape_deadline == null);
    input = "A\x1bO";
    try std.testing.expect(decoder.next(&input, 2).? == .up);
    try std.testing.expect(decoder.next(&input, 2) == null);
    input = "B\x1b[1;2A\x1b[C\x1bOD";
    try std.testing.expect(decoder.next(&input, 3).? == .down);
    try std.testing.expect(decoder.next(&input, 3).? == .up);
    try std.testing.expect(decoder.next(&input, 3).? == .right);
    try std.testing.expect(decoder.next(&input, 3).? == .left);
    try std.testing.expect(decoder.next(&input, 3) == null);
}

test "a standalone Escape times out or leaves the next key intact" {
    var decoder: KeyDecoder = .{};
    var input: []const u8 = "\x1b";
    try std.testing.expect(decoder.next(&input, 0) == null);
    const deadline = decoder.escape_deadline.?;
    try std.testing.expect(decoder.next(&input, deadline - 1) == null);
    try std.testing.expect(decoder.next(&input, deadline).? == .escape);
    try std.testing.expect(decoder.next(&input, deadline) == null);

    input = "\x1b/qQ 1234567\x08\x7f\r";
    try std.testing.expect(decoder.next(&input, deadline).? == .escape);
    for ("/qQ 1234567") |byte| try std.testing.expectEqual(byte, decoder.next(&input, deadline).?.character);
    try std.testing.expect(decoder.next(&input, deadline).? == .backspace);
    try std.testing.expect(decoder.next(&input, deadline).? == .backspace);
    try std.testing.expect(decoder.next(&input, deadline).? == .enter);
    try std.testing.expect(decoder.next(&input, deadline) == null);
}

test "exact cell size rejects dimensions that would require resampling" {
    try std.testing.expectEqual(CellSize{ .width = 10, .height = 20 }, exactCellSize(.{
        .rows = 50,
        .cols = 120,
        .pixel_width = 1200,
        .pixel_height = 1000,
    }).?);
    try std.testing.expectEqual(@as(?CellSize, null), exactCellSize(.{
        .rows = 50,
        .cols = 120,
        .pixel_width = 1201,
        .pixel_height = 1000,
    }));
    try std.testing.expectEqual(@as(?CellSize, null), exactCellSize(.{ .rows = 50, .cols = 120 }));
}

test "kitty graphics auto detection prefers direct target terminals" {
    try std.testing.expect(supportsKittyGraphicsEnvironment("xterm-kitty", false, false, false, false));
    try std.testing.expect(supportsKittyGraphicsEnvironment("xterm-ghostty", false, false, false, false));
    try std.testing.expect(supportsKittyGraphicsEnvironment("xterm-256color", false, true, false, false));
    try std.testing.expect(!supportsKittyGraphicsEnvironment("screen-256color", true, false, true, false));
    try std.testing.expect(!supportsKittyGraphicsEnvironment("screen-256color", true, false, false, true));
    try std.testing.expect(!supportsKittyGraphicsEnvironment("screen-256color", true, false, false, false));
    try std.testing.expect(!supportsKittyGraphicsEnvironment("xterm-256color", false, false, false, false));
}

test "cell size reply matcher accepts fragmented Ghostty response" {
    var matcher: CellSizeReplyMatcher = .{};
    for ("noise\x1b[?1;2c\x1b[6;18;9") |byte| try std.testing.expect(matcher.feed(byte) == null);
    try std.testing.expectEqual(CellSize{ .width = 9, .height = 18 }, matcher.feed('t').?);

    for ("\x9b6;20;10") |byte| try std.testing.expect(matcher.feed(byte) == null);
    try std.testing.expectEqual(CellSize{ .width = 10, .height = 20 }, matcher.feed('t').?);
}

test "kitty graphics reply matcher accepts fragmented protocol response" {
    var matcher: GraphicsReplyMatcher = .{};
    for ("\x1b[?1;2cnoise\x1b_Gi=31") |byte| try std.testing.expect(!matcher.feed(byte));
    try std.testing.expect(matcher.feed(';'));
}
