const std = @import("std");
const config = @import("config.zig");
const darwin = @import("darwin.zig");

pub const history_len = 16; // The process table currently shows the newest eight samples.
const clock_ticks_per_second = 100; // Linux USER_HZ

pub const Entry = struct {
    pid: u32,
    name: []const u8,
    command: []const u8,
    user: []const u8,
    state: u8,
    elapsed_seconds: u64,
    rss_bytes: u64,
    cpu: f32,
    cpu_average: f32,
    history: []const f32,
    history_head: usize,
    previous_rank: usize,
};

pub const Sample = struct {
    entries: []const Entry,
    total: usize,
};

pub const IoStats = struct {
    read_bytes: u64,
    write_bytes: u64,
};

const UserName = struct {
    bytes: [24]u8 = @splat(0),
    len: u8 = 0,

    fn slice(self: *const UserName) []const u8 {
        return self.bytes[0..self.len];
    }
};

const State = struct {
    start_time: u64 = 0,
    previous_ticks: u64 = 0,
    rss_bytes: u64 = 0,
    cpu: f32 = 0,
    cpu_average: f32 = 0,
    seen: u64 = 0,
    rank: usize = std.math.maxInt(usize),
    name_buffer: [48]u8 = @splat(0),
    name_len: u8 = 0,
    command_buffer: [192]u8 = @splat(0),
    command_len: u16 = 0,
    user_buffer: [24]u8 = @splat(0),
    user_len: u8 = 0,
    state: u8 = '?',
    elapsed_seconds: u64 = 0,
    history: [history_len]f32 = @splat(0),
    history_head: usize = 0,

    fn name(self: *const State) []const u8 {
        return self.name_buffer[0..self.name_len];
    }

    fn command(self: *const State) []const u8 {
        return self.command_buffer[0..self.command_len];
    }

    fn user(self: *const State) []const u8 {
        return self.user_buffer[0..self.user_len];
    }
};

const Stat = struct {
    name: []const u8,
    state: u8,
    ticks: u64,
    start_time: u64,
    rss_pages: u64,
};

pub const Sampler = struct {
    allocator: std.mem.Allocator,
    states: std.AutoHashMap(u32, State),
    users: std.AutoHashMap(u32, UserName),
    entries: std.ArrayList(Entry) = .empty,
    dead: std.ArrayList(u32) = .empty,
    generation: u64 = 0,
    next_rank: usize = 0,
    page_size: u64,
    pids: std.ArrayList(c_int) = .empty,
    previous_time_ns: ?i96 = null,
    timebase_numerator: u32 = 1,
    timebase_denominator: u32 = 1,

    pub fn init(allocator: std.mem.Allocator, io: std.Io) !Sampler {
        var self: Sampler = .{
            .allocator = allocator,
            .states = std.AutoHashMap(u32, State).init(allocator),
            .users = std.AutoHashMap(u32, UserName).init(allocator),
            .page_size = std.heap.pageSize(),
        };
        errdefer self.deinit();
        if (darwin.enabled) {
            var timebase: darwin.c.mach_timebase_info_data_t = undefined;
            if (darwin.c.mach_timebase_info(&timebase) != darwin.c.KERN_SUCCESS or timebase.numer == 0 or timebase.denom == 0)
                return error.ProcessClockUnavailable;
            self.timebase_numerator = timebase.numer;
            self.timebase_denominator = timebase.denom;
        }
        try self.loadUsers(io);
        return self;
    }

    pub fn deinit(self: *Sampler) void {
        self.states.deinit();
        self.users.deinit();
        self.entries.deinit(self.allocator);
        self.dead.deinit(self.allocator);
        self.pids.deinit(self.allocator);
    }

    pub fn update(
        self: *Sampler,
        io: std.Io,
        uptime_seconds: u64,
        total_delta_ticks: u64,
        core_count: usize,
        per_core: bool,
        sort: config.ProcessSort,
    ) !Sample {
        if (darwin.enabled) return self.updateDarwin(io, core_count, per_core, sort);
        self.generation +%= 1;
        const uptime: f64 = @floatFromInt(uptime_seconds);
        var proc_dir = try std.Io.Dir.openDirAbsolute(io, "/proc", .{ .iterate = true });
        defer proc_dir.close(io);
        var iterator = proc_dir.iterateAssumeFirstIteration();

        while (try iterator.next(io)) |directory_entry| {
            const pid = std.fmt.parseInt(u32, directory_entry.name, 10) catch continue;
            var stat_buffer: [1024]u8 = undefined;
            const stat_data = readProcFile(io, pid, "stat", &stat_buffer) orelse continue;
            const stat = parseStat(stat_data) orelse continue;

            const result = try self.states.getOrPut(pid);
            const is_new = !result.found_existing or result.value_ptr.start_time != stat.start_time;
            if (is_new) {
                result.value_ptr.* = .{
                    .start_time = stat.start_time,
                    .previous_ticks = stat.ticks,
                    .rank = self.next_rank,
                };
                self.next_rank +|= 1;
                self.refreshIdentity(io, pid, result.value_ptr, stat.name);
            } else if (!std.mem.eql(u8, result.value_ptr.name(), stat.name)) {
                self.refreshIdentity(io, pid, result.value_ptr, stat.name);
            }

            const state = result.value_ptr;
            const tick_delta = if (!is_new and stat.ticks >= state.previous_ticks)
                stat.ticks - state.previous_ticks
            else
                0;
            const scale: f32 = if (per_core) @floatFromInt(@max(core_count, 1)) else 1;
            state.cpu = if (total_delta_ticks > 0)
                @as(f32, @floatFromInt(tick_delta)) / @as(f32, @floatFromInt(total_delta_ticks)) * scale
            else
                0;
            const lifetime_ticks = @max(
                @as(f64, 1),
                uptime * clock_ticks_per_second - @as(f64, @floatFromInt(stat.start_time)),
            );
            state.cpu_average = @as(f32, @floatCast(@as(f64, @floatFromInt(stat.ticks)) / lifetime_ticks));
            state.previous_ticks = stat.ticks;
            state.rss_bytes = std.math.mul(u64, stat.rss_pages, self.page_size) catch std.math.maxInt(u64);
            state.state = stat.state;
            const start_seconds = @as(f64, @floatFromInt(stat.start_time)) / clock_ticks_per_second;
            state.elapsed_seconds = if (uptime > start_seconds) @intFromFloat(uptime - start_seconds) else 0;
            state.seen = self.generation;
            state.history[state.history_head] = state.cpu;
            state.history_head = (state.history_head + 1) % history_len;
        }

        return self.publish(sort);
    }

    fn publish(self: *Sampler, sort: config.ProcessSort) !Sample {
        self.dead.clearRetainingCapacity();
        var states = self.states.iterator();
        while (states.next()) |item| {
            if (item.value_ptr.seen != self.generation) try self.dead.append(self.allocator, item.key_ptr.*);
        }
        for (self.dead.items) |pid| _ = self.states.remove(pid);

        self.entries.clearRetainingCapacity();
        states = self.states.iterator();
        while (states.next()) |item| {
            const state = item.value_ptr;
            try self.entries.append(self.allocator, .{
                .pid = item.key_ptr.*,
                .name = state.name(),
                .command = state.command(),
                .user = state.user(),
                .state = state.state,
                .elapsed_seconds = state.elapsed_seconds,
                .rss_bytes = state.rss_bytes,
                .cpu = state.cpu,
                .cpu_average = state.cpu_average,
                .history = &state.history,
                .history_head = state.history_head,
                .previous_rank = state.rank,
            });
        }

        sortEntries(self.entries.items, sort);
        for (self.entries.items, 0..) |entry, rank| {
            if (self.states.getPtr(entry.pid)) |state| state.rank = rank;
        }
        return .{ .entries = self.entries.items, .total = self.entries.items.len };
    }

    fn updateDarwin(self: *Sampler, io: std.Io, core_count: usize, per_core: bool, sort: config.ProcessSort) !Sample {
        const c = darwin.c;
        const now = std.Io.Clock.awake.now(io).nanoseconds;
        const elapsed = now - (self.previous_time_ns orelse now);
        var wall: c.struct_timeval = undefined;
        if (c.gettimeofday(&wall, null) != 0) return error.ProcessClockUnavailable;
        // proc_listpids returns bytes. Keep spare capacity and retry if processes
        // appeared between the size query and enumeration.
        var attempts: usize = 0;
        var pid_count: usize = 0;
        while (true) {
            const needed = c.proc_listpids(c.PROC_ALL_PIDS, 0, null, 0);
            if (needed <= 0) return error.ProcessListUnavailable;
            const capacity = @as(usize, @intCast(needed)) / @sizeOf(c_int) + 256;
            try self.pids.resize(self.allocator, @max(self.pids.items.len, capacity));
            const bytes = c.proc_listpids(c.PROC_ALL_PIDS, 0, self.pids.items.ptr, @intCast(self.pids.items.len * @sizeOf(c_int)));
            if (bytes < 0) return error.ProcessListUnavailable;
            pid_count = @as(usize, @intCast(bytes)) / @sizeOf(c_int);
            if (pid_count < self.pids.items.len) break;
            attempts += 1;
            if (attempts == 3) return error.ProcessListChanged;
            try self.pids.resize(self.allocator, self.pids.items.len * 2);
        }
        self.generation +%= 1;
        for (self.pids.items[0..pid_count]) |raw_pid| {
            if (raw_pid <= 0) continue;
            const pid: u32 = @intCast(raw_pid);
            var info: c.struct_proc_taskallinfo = undefined;
            if (c.proc_pidinfo(raw_pid, c.PROC_PIDTASKALLINFO, 0, &info, @sizeOf(@TypeOf(info))) != @sizeOf(@TypeOf(info))) continue;
            const start = info.pbsd.pbi_start_tvsec *| std.time.us_per_s +| info.pbsd.pbi_start_tvusec;
            const ticks = darwin.machNanoseconds(info.ptinfo.pti_total_user +| info.ptinfo.pti_total_system, self.timebase_numerator, self.timebase_denominator) orelse continue;
            const name = std.mem.sliceTo(if (info.pbsd.pbi_name[0] != 0) info.pbsd.pbi_name[0..] else info.pbsd.pbi_comm[0..], 0);
            const result = try self.states.getOrPut(pid);
            const is_new = !result.found_existing or result.value_ptr.start_time != start;
            if (is_new) {
                result.value_ptr.* = .{ .start_time = start, .previous_ticks = ticks, .rank = self.next_rank };
                self.next_rank +|= 1;
            }
            const state = result.value_ptr;
            if (is_new or !std.mem.eql(u8, state.name(), name)) {
                state.name_len = @intCast(copyText(&state.name_buffer, name, false));
                var command_buffer: [16 * 1024]u8 = undefined;
                const command = darwin.readProcessCommand(pid, &command_buffer) orelse name;
                state.command_len = @intCast(copyText(&state.command_buffer, command, true));
                const uid = info.pbsd.pbi_uid;
                if (!self.users.contains(uid)) {
                    if (c.getpwuid(uid)) |user| {
                        var cached: UserName = .{};
                        cached.len = @intCast(copyText(&cached.bytes, std.mem.span(user.*.pw_name), false));
                        try self.users.put(uid, cached);
                    }
                }
                if (self.users.getPtr(uid)) |user| {
                    state.user_len = @intCast(copyText(&state.user_buffer, user.slice(), false));
                } else {
                    const text = std.fmt.bufPrint(&state.user_buffer, "{d}", .{uid}) catch "?";
                    state.user_len = @intCast(text.len);
                }
            }
            state.cpu = if (is_new) 0 else darwin.processCpu(ticks, state.previous_ticks, elapsed, core_count, per_core);
            const age_us = (@as(u64, @intCast(@max(wall.tv_sec, 0))) *| std.time.us_per_s +| @as(u64, @intCast(@max(wall.tv_usec, 0)))) -| start;
            state.cpu_average = @floatCast(@as(f64, @floatFromInt(ticks)) / @as(f64, @floatFromInt(@max(age_us, 1))) / 1000.0);
            state.previous_ticks = ticks;
            state.elapsed_seconds = age_us / std.time.us_per_s;
            state.rss_bytes = info.ptinfo.pti_resident_size;
            state.state = switch (info.pbsd.pbi_status) {
                1 => 'I', 2 => 'R', 3 => 'S', 4 => 'T', 5 => 'Z', else => '?',
            };
            state.seen = self.generation;
            state.history[state.history_head] = state.cpu;
            state.history_head = (state.history_head + 1) % history_len;
        }
        self.previous_time_ns = now;
        return self.publish(sort);
    }

    fn loadUsers(self: *Sampler, io: std.Io) !void {
        const file = std.Io.Dir.openFileAbsolute(io, "/etc/passwd", .{}) catch return;
        defer file.close(io);
        var buffer: [64 * 1024]u8 = undefined;
        const length = file.readPositionalAll(io, &buffer, 0) catch return;
        var lines = std.mem.splitScalar(u8, buffer[0..length], '\n');
        while (lines.next()) |line| {
            var fields = std.mem.splitScalar(u8, line, ':');
            const name = fields.next() orelse continue;
            _ = fields.next() orelse continue;
            const uid = std.fmt.parseInt(u32, fields.next() orelse continue, 10) catch continue;
            var user: UserName = .{};
            user.len = @intCast(copyText(&user.bytes, name, false));
            try self.users.put(uid, user);
        }
    }

    fn refreshIdentity(self: *Sampler, io: std.Io, pid: u32, state: *State, name: []const u8) void {
        state.name_len = @intCast(copyText(&state.name_buffer, name, false));

        var command_buffer: [512]u8 = undefined;
        const command = readProcFile(io, pid, "cmdline", &command_buffer) orelse "";
        state.command_len = @intCast(copyText(&state.command_buffer, command, true));

        if (readUid(io, pid)) |uid| {
            if (self.users.getPtr(uid)) |user| {
                state.user_len = @intCast(copyText(&state.user_buffer, user.slice(), false));
            } else {
                const text = std.fmt.bufPrint(&state.user_buffer, "{d}", .{uid}) catch "?";
                state.user_len = @intCast(text.len);
            }
        } else {
            state.user_len = 0;
        }
    }
};

pub fn readIo(io: std.Io, pid: u32) ?IoStats {
    if (darwin.enabled) {
        var usage: darwin.c.struct_rusage_info_v2 = undefined;
        if (darwin.c.proc_pid_rusage(@intCast(pid), darwin.c.RUSAGE_INFO_V2, @ptrCast(&usage)) != 0) return null;
        return .{ .read_bytes = usage.ri_diskio_bytesread, .write_bytes = usage.ri_diskio_byteswritten };
    }
    var buffer: [4096]u8 = undefined;
    return parseIo(readProcFile(io, pid, "io", &buffer) orelse return null);
}

fn readProcFile(io: std.Io, pid: u32, filename: []const u8, buffer: []u8) ?[]const u8 {
    var path_buffer: [64]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "/proc/{d}/{s}", .{ pid, filename }) catch return null;
    const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
    defer file.close(io);
    const length = file.readPositionalAll(io, buffer, 0) catch return null;
    return buffer[0..length];
}

fn readUid(io: std.Io, pid: u32) ?u32 {
    var buffer: [4096]u8 = undefined;
    const status = readProcFile(io, pid, "status", &buffer) orelse return null;
    var lines = std.mem.splitScalar(u8, status, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "Uid:")) continue;
        var fields = std.mem.tokenizeAny(u8, line[4..], " \t");
        return std.fmt.parseInt(u32, fields.next() orelse return null, 10) catch null;
    }
    return null;
}

fn parseStat(data: []const u8) ?Stat {
    const open = std.mem.indexOfScalar(u8, data, '(') orelse return null;
    const close = std.mem.lastIndexOfScalar(u8, data, ')') orelse return null;
    if (close <= open) return null;
    const name = data[open + 1 .. close];
    var fields = std.mem.tokenizeAny(u8, data[close + 1 ..], " \t\r\n");
    var index: usize = 0;
    var user_ticks: u64 = 0;
    var system_ticks: u64 = 0;
    var start_time: u64 = 0;
    var rss_pages: u64 = 0;
    var state: u8 = '?';
    while (fields.next()) |field| : (index += 1) {
        switch (index) {
            0 => state = field[0],
            11 => user_ticks = std.fmt.parseInt(u64, field, 10) catch return null,
            12 => system_ticks = std.fmt.parseInt(u64, field, 10) catch return null,
            19 => start_time = std.fmt.parseInt(u64, field, 10) catch return null,
            21 => {
                const rss = std.fmt.parseInt(i64, field, 10) catch return null;
                rss_pages = if (rss > 0) @intCast(rss) else 0;
                break;
            },
            else => {},
        }
    }
    if (start_time == 0) return null;
    return .{ .name = name, .state = state, .ticks = user_ticks +| system_ticks, .start_time = start_time, .rss_pages = rss_pages };
}

fn parseIo(data: []const u8) ?IoStats {
    var read_bytes: ?u64 = null;
    var write_bytes: ?u64 = null;
    var lines = std.mem.splitScalar(u8, data, '\n');
    while (lines.next()) |line| {
        const separator = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const key = line[0..separator];
        const value = std.fmt.parseInt(u64, std.mem.trim(u8, line[separator + 1 ..], " \t\r"), 10) catch continue;
        if (std.mem.eql(u8, key, "read_bytes")) read_bytes = value else if (std.mem.eql(u8, key, "write_bytes")) write_bytes = value;
        if (read_bytes != null and write_bytes != null) break;
    }
    return .{ .read_bytes = read_bytes orelse return null, .write_bytes = write_bytes orelse return null };
}

fn copyText(destination: []u8, source: []const u8, nul_is_space: bool) usize {
    var length: usize = 0;
    for (source) |raw| {
        if (length == destination.len) break;
        var byte = raw;
        if (byte == 0 and nul_is_space) byte = ' ';
        if (byte < 0x20 or byte >= 0x7f) byte = if (byte == '\t') ' ' else '?';
        if (byte == ' ' and (length == 0 or destination[length - 1] == ' ')) continue;
        destination[length] = byte;
        length += 1;
    }
    while (length > 0 and destination[length - 1] == ' ') length -= 1;
    return length;
}

fn sortEntries(entries: []Entry, sort: config.ProcessSort) void {
    switch (sort) {
        .cpu_lazy => {
            std.sort.block(Entry, entries, {}, lessAverageCpu);
            btopLazyPromote(entries);
        },
        .cpu_direct => std.sort.block(Entry, entries, {}, lessCurrentCpu),
        .memory => std.sort.block(Entry, entries, {}, lessMemory),
        .pid => std.sort.block(Entry, entries, {}, lessPid),
        .name => std.sort.block(Entry, entries, {}, lessName),
    }
}

fn lessAverageCpu(_: void, a: Entry, b: Entry) bool {
    return if (a.cpu_average == b.cpu_average) a.previous_rank < b.previous_rank else a.cpu_average > b.cpu_average;
}

fn lessCurrentCpu(_: void, a: Entry, b: Entry) bool {
    return if (a.cpu == b.cpu) a.previous_rank < b.previous_rank else a.cpu > b.cpu;
}

fn lessMemory(_: void, a: Entry, b: Entry) bool {
    return if (a.rss_bytes == b.rss_bytes) a.previous_rank < b.previous_rank else a.rss_bytes > b.rss_bytes;
}

fn lessPid(_: void, a: Entry, b: Entry) bool {
    return a.pid > b.pid;
}

fn lessName(_: void, a: Entry, b: Entry) bool {
    const order = std.ascii.orderIgnoreCase(a.name, b.name);
    return if (order == .eq) a.pid < b.pid else order == .lt;
}

fn btopLazyPromote(entries: []Entry) void {
    var maximum: f32 = 10;
    var target: f32 = 30;
    var promoted: usize = 0;
    var offset: usize = 0;
    var index: usize = 0;
    while (index < entries.len) : (index += 1) {
        const cpu_percent = entries[index].cpu * 100;
        if (index <= 5 and cpu_percent > maximum) {
            maximum = cpu_percent;
        } else if (index == 6) {
            target = if (maximum > 30) maximum else 10;
        }
        if (index == offset and cpu_percent > 30) {
            offset += 1;
        } else if (cpu_percent > target) {
            const promoted_range = entries[offset .. index + 1];
            std.mem.rotate(Entry, promoted_range, promoted_range.len - 1);
            promoted += 1;
            if (promoted > 10) break;
        }
    }
}

fn testEntry(pid: u32, cpu: f32, average: f32, rank: usize) Entry {
    return .{
        .pid = pid,
        .name = "",
        .command = "",
        .user = "",
        .state = 'S',
        .elapsed_seconds = 0,
        .rss_bytes = 0,
        .cpu = cpu,
        .cpu_average = average,
        .history = &.{},
        .history_head = 0,
        .previous_rank = rank,
    };
}

test "parse process stat with spaces in name" {
    const stat = parseStat("42 (worker name) S 1 0 0 0 0 0 0 0 0 0 100 25 0 0 20 0 2 0 12345 0 17\n").?;
    try std.testing.expectEqualStrings("worker name", stat.name);
    try std.testing.expectEqual(@as(u8, 'S'), stat.state);
    try std.testing.expectEqual(@as(u64, 125), stat.ticks);
    try std.testing.expectEqual(@as(u64, 12345), stat.start_time);
    try std.testing.expectEqual(@as(u64, 17), stat.rss_pages);
}

test "btop lazy CPU promotes a hot process over lifetime order" {
    var entries = [_]Entry{
        testEntry(1, 0.20, 0.70, 0),
        testEntry(2, 0.15, 0.60, 1),
        testEntry(3, 0.10, 0.50, 2),
        testEntry(4, 0.05, 0.40, 3),
        testEntry(5, 0.04, 0.30, 4),
        testEntry(6, 0.03, 0.20, 5),
        testEntry(7, 0.35, 0.10, 6),
    };
    sortEntries(&entries, .cpu_lazy);
    try std.testing.expectEqual(@as(u32, 7), entries[0].pid);
    try std.testing.expectEqual(@as(u32, 1), entries[1].pid);
}

test "process name sort is case insensitive and PID stable" {
    var entries = [_]Entry{ testEntry(30, 0, 0, 0), testEntry(20, 0, 0, 1), testEntry(10, 0, 0, 2) };
    entries[0].name = "zellij";
    entries[1].name = "Brave";
    entries[2].name = "brave";

    sortEntries(&entries, .name);
    try std.testing.expectEqual(@as(u32, 10), entries[0].pid);
    try std.testing.expectEqual(@as(u32, 20), entries[1].pid);
    try std.testing.expectEqual(@as(u32, 30), entries[2].pid);
}

test "copy process command replaces separators without allocating" {
    var buffer: [32]u8 = undefined;
    const length = copyText(&buffer, "program\x00--flag\x00value", true);
    try std.testing.expectEqualStrings("program --flag value", buffer[0..length]);
}

test "parse selected process IO totals" {
    const io = parseIo(
        \\rchar: 99
        \\wchar: 88
        \\read_bytes: 1048576
        \\write_bytes: 524288
    ).?;
    try std.testing.expectEqual(@as(u64, 1048576), io.read_bytes);
    try std.testing.expectEqual(@as(u64, 524288), io.write_bytes);
}
