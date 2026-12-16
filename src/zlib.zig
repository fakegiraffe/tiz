//! macOS ships libz in its dyld cache. Loading it by path also permits cross
//! linking with Zig's bundled libSystem stubs, without an external macOS SDK.
const std = @import("std");
const macos = @import("builtin").os.tag == .macos;
extern fn compressBound(c_ulong) c_ulong;
extern fn compress2([*]u8, *c_ulong, [*]const u8, c_ulong, c_int) c_int;
extern fn uncompress([*]u8, *c_ulong, [*]const u8, c_ulong) c_int;

pub const Library = struct {
    library: ?std.DynLib,
    bound: *const fn (c_ulong) callconv(.c) c_ulong,
    compress: *const fn ([*]u8, *c_ulong, [*]const u8, c_ulong, c_int) callconv(.c) c_int,
    decompress: *const fn ([*]u8, *c_ulong, [*]const u8, c_ulong) callconv(.c) c_int,

    pub fn init() !Library {
        if (!macos) return .{ .library = null, .bound = &compressBound, .compress = &compress2, .decompress = &uncompress };
        var library = try std.DynLib.open("/usr/lib/libz.1.dylib");
        errdefer library.close();
        return .{
            .bound = library.lookup(@FieldType(Library, "bound"), "compressBound") orelse return error.ZlibUnavailable,
            .compress = library.lookup(@FieldType(Library, "compress"), "compress2") orelse return error.ZlibUnavailable,
            .decompress = library.lookup(@FieldType(Library, "decompress"), "uncompress") orelse return error.ZlibUnavailable,
            .library = library,
        };
    }

    pub fn deinit(self: *Library) void {
        if (self.library) |*library| library.close();
    }
};
