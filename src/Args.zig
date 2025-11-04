const std = @import("std");
const Args = @This();

tui_mode: bool,
file_path: []const u8,

pub fn parse(stderr: *std.Io.Writer) !?Args {
    var arg_iter: std.process.ArgIterator = std.process.args();
    if (arg_iter.inner.count <= 1 or arg_iter.inner.count > 3) {
        try printUsage(stderr);
        return null;
    }
    _ = arg_iter.skip(); // Skip the first argument because it's program name.
    const tui_or_filename: []const u8 = arg_iter.next() orelse {
        try printUsage(stderr);
        return null;
    };

    const tui_mode: bool = std.mem.eql(u8, tui_or_filename, "tui");

    const file_path: []const u8 = if (tui_mode) arg_iter.next() orelse {
        try printUsage(stderr);
        return null;
    } else tui_or_filename;

    return .{
        .tui_mode = tui_mode,
        .file_path = file_path,        
    };
}

fn printUsage(stderr: *std.Io.Writer) !void {
    try stderr.print("Usage: zflow [tui] <file>", .{});
}
