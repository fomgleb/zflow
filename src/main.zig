const std = @import("std");
const log = std.log;

pub fn main() !void {
    var arg_iterator: std.process.ArgIterator = std.process.args();
    _ = arg_iterator.skip(); // Skip the first argument because it's program name.
    const file_path: []const u8 = arg_iterator.next() orelse {
        log.err("Path to zflow script is not provided", .{});
        return; // TODO: Should an error be returned from here?
    };

    const file: std.fs.File = try std.fs.cwd().openFile(file_path, .{ .mode = .read_only });
    var file_reader = file.readerStreaming(&.{});

    var stdout_writer = std.fs.File.stdout().writerStreaming(&.{});

    _ = try file_reader.interface.streamRemaining(&stdout_writer.interface);
}
