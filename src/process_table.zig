//! UI state over the sampler's sorted entries. Only table rows are filtered.
//! The detail graph always follows a PID in the full sample.
const std = @import("std");
const Entry = @import("process.zig").Entry;
const Table = @This();

entries: []const Entry = &.{},
selected_pid: ?u32 = null,
selected_index: usize = 0,
cursor_pid: ?u32 = null,
cursor_row: usize = 0,
searching: bool = false,
query: [192]u8 = undefined,
query_len: usize = 0,
matches: std.ArrayList(usize) = .empty,

pub fn deinit(self: *Table, allocator: std.mem.Allocator) void {
    self.matches.deinit(allocator);
}

pub fn update(self: *Table, allocator: std.mem.Allocator, entries: []const Entry) !void {
    self.entries = entries;
    if (entries.len == 0) {
        self.selected_index = 0;
        self.selected_pid = null;
    } else {
        // If the focused process exited, use the nearest remaining row.
        self.selected_index = @min(self.selected_index, entries.len - 1);
        for (entries, 0..) |entry, index| {
            if (entry.pid == self.selected_pid) {
                self.selected_index = index;
                break;
            }
        }
        self.selected_pid = entries[self.selected_index].pid;
    }
    try self.filter(allocator);
}

pub fn rowCount(self: *const Table) usize {
    return if (self.query_len == 0) self.entries.len else self.matches.items.len;
}

fn entryIndex(self: *const Table, row: usize) usize {
    return if (self.query_len == 0) row else self.matches.items[row];
}

pub fn entryAt(self: *const Table, row: usize) Entry {
    return self.entries[self.entryIndex(row)];
}

pub fn startSearch(self: *Table) void {
    self.searching = true;
    self.setCursor(0);
}

pub fn edit(self: *Table, allocator: std.mem.Allocator, character: ?u8) !void {
    if (character) |byte| {
        if (self.query_len == self.query.len) return;
        self.query[self.query_len] = byte;
        self.query_len += 1;
    } else {
        if (self.query_len == 0) return;
        self.query_len -= 1;
    }
    // Each edit starts at the first match. Ordinary samples keep the cursor PID.
    self.cursor_pid = null;
    self.cursor_row = 0;
    try self.filter(allocator);
}

fn filter(self: *Table, allocator: std.mem.Allocator) !void {
    self.matches.clearRetainingCapacity();
    if (self.query_len != 0) {
        const text = self.query[0..self.query_len];
        for (self.entries, 0..) |entry, index| {
            if (matchesQuery(entry, text)) try self.matches.append(allocator, index);
        }
    }
    if (self.cursor_pid) |pid| {
        for (0..self.rowCount()) |row| {
            if (self.entryAt(row).pid == pid) {
                self.cursor_row = row;
                return;
            }
        }
    }
    if (self.searching or self.cursor_pid != null) self.setCursor(self.cursor_row);
}

fn matchesQuery(entry: Entry, text: []const u8) bool {
    if (std.ascii.findIgnoreCase(entry.name, text) != null or
        std.ascii.findIgnoreCase(entry.command, text) != null or
        std.ascii.findIgnoreCase(entry.user, text) != null) return true;
    if (!std.ascii.isDigit(text[0])) return false;
    var buffer: [10]u8 = undefined;
    const pid = std.fmt.bufPrint(&buffer, "{d}", .{entry.pid}) catch unreachable;
    return std.mem.indexOf(u8, pid, text) != null;
}

fn setCursor(self: *Table, row: usize) void {
    const count = self.rowCount();
    self.cursor_row = @min(row, count -| 1);
    self.cursor_pid = if (count != 0) self.entryAt(self.cursor_row).pid else null;
}

pub fn move(self: *Table, down: bool) void {
    self.setCursor(if (down) self.cursor_row + 1 else self.cursor_row -| 1);
}

pub fn commit(self: *Table) bool {
    self.selected_pid = self.cursor_pid orelse return false;
    self.selected_index = self.entryIndex(self.cursor_row);
    self.cancel();
    return true;
}

pub fn cancel(self: *Table) void {
    self.cursor_pid = null;
    self.cursor_row = 0;
    self.searching = false;
    self.query_len = 0;
    self.matches.clearRetainingCapacity();
}

fn selectionTestEntry(pid: u32) Entry {
    return .{
        .pid = pid,
        .name = "test",
        .command = "test",
        .user = "test",
        .state = 'S',
        .elapsed_seconds = 0,
        .rss_bytes = 0,
        .cpu = 0,
        .cpu_average = 0,
        .history = &.{},
        .history_head = 0,
        .previous_rank = 0,
    };
}

test "process selection follows PID across sorting and moves by row" {
    const a = std.testing.allocator;
    var table: Table = .{};
    defer table.deinit(a);
    const one = selectionTestEntry(10);
    const two = selectionTestEntry(20);
    const three = selectionTestEntry(30);
    try table.update(a, &.{ one, two, three });
    table.move(true);
    try std.testing.expectEqual(@as(?u32, 20), table.cursor_pid);
    try table.update(a, &.{ two, one, three });
    try std.testing.expectEqual(@as(usize, 1), table.selected_index);
    try std.testing.expectEqual(@as(usize, 0), table.cursor_row);
    table.move(true);
    try std.testing.expectEqual(@as(?u32, 10), table.cursor_pid);
    table.move(false);
    try std.testing.expectEqual(@as(?u32, 20), table.cursor_pid);
}

test "process cursor cancels without committing and Enter commits its PID" {
    const a = std.testing.allocator;
    var table: Table = .{};
    defer table.deinit(a);
    try table.update(a, &.{ selectionTestEntry(10), selectionTestEntry(20), selectionTestEntry(30) });
    table.move(true);
    table.cancel();
    try std.testing.expect(table.cursor_pid == null);
    try std.testing.expect(!table.commit());
    try std.testing.expectEqual(@as(?u32, 10), table.selected_pid);
    table.move(true);
    table.move(true);
    try std.testing.expect(table.commit());
    try std.testing.expect(table.cursor_pid == null);
    table.move(true);
    try std.testing.expectEqual(@as(?u32, 20), table.cursor_pid);
    try std.testing.expectEqual(@as(?u32, 30), table.selected_pid);
}

test "process search matches literal name, command, user and decimal PID substrings" {
    var entry = selectionTestEntry(4294967295);
    entry.name = "Postgres";
    entry.command = "/bin/server --query=a.b";
    entry.user = "SysAdmin";
    for ([_][]const u8{ "GrEs", "SERVER --Q", "/bin", "a.b", "ADMIN", "4294967295", "9496" }) |text|
        try std.testing.expect(matchesQuery(entry, text));
    try std.testing.expect(!matchesQuery(entry, "a*b"));
}

test "search rechecks sorted samples while details follow an excluded PID" {
    const a = std.testing.allocator;
    var table: Table = .{};
    defer table.deinit(a);
    const focused = selectionTestEntry(10);
    var first = selectionTestEntry(20);
    first.name = "Worker";
    var second = selectionTestEntry(30);
    second.command = "/opt/worker";
    try table.update(a, &.{ focused, first, second });
    table.startSearch();
    for ("worK") |byte| try table.edit(a, byte);
    try std.testing.expectEqual(@as(usize, 2), table.rowCount());
    try std.testing.expectEqual(@as(?u32, 20), table.cursor_pid);
    table.move(true);
    try std.testing.expectEqual(@as(?u32, 30), table.cursor_pid);
    try table.update(a, &.{ focused, second, first });
    try std.testing.expectEqual(@as(usize, 0), table.cursor_row);
    try std.testing.expectEqual(@as(?u32, 30), table.cursor_pid);
    try std.testing.expectEqual(@as(?u32, 10), table.selected_pid);
    try std.testing.expect(table.commit());
    try std.testing.expectEqual(@as(?u32, 30), table.selected_pid);
    try std.testing.expectEqual(@as(usize, 1), table.selected_index);
    try std.testing.expectEqual(@as(usize, 3), table.rowCount());
    try std.testing.expect(!table.searching and table.cursor_pid == null);
}

test "empty matches, backspace, refresh and cancellation preserve focus" {
    const a = std.testing.allocator;
    var table: Table = .{};
    defer table.deinit(a);
    const focused = selectionTestEntry(10);
    const other = selectionTestEntry(27);
    try table.update(a, &.{ focused, other });
    table.startSearch();
    try table.edit(a, null);
    try table.edit(a, '2');
    try table.edit(a, 'q');
    table.move(true);
    try std.testing.expectEqual(@as(usize, 0), table.rowCount());
    try std.testing.expect(!table.commit() and table.searching);
    try table.edit(a, null);
    try std.testing.expectEqual(@as(?u32, 27), table.cursor_pid);
    try table.update(a, &.{focused});
    try std.testing.expect(table.cursor_pid == null);
    try table.update(a, &.{ other, focused });
    try std.testing.expectEqual(@as(?u32, 27), table.cursor_pid);
    table.cancel();
    try std.testing.expect(!table.searching and table.cursor_pid == null);
    try std.testing.expectEqual(@as(usize, 2), table.rowCount());
    try std.testing.expectEqual(@as(?u32, 10), table.selected_pid);
    try table.update(a, &.{});
    try std.testing.expect(table.selected_pid == null);
}
