const std = @import("std");
const log = std.log;
const Tokeziner = @import("Tokenizer.zig");
const Parser = @import("Parser.zig");
const Expression = @import("Expression.zig").Expression;
const print = @import("print.zig");
const Interpreter = @import("Interpreter.zig");
const Any = @import("Any.zig").Any;
const Statement = @import("Statement.zig").Statement;
const Report = @import("Report.zig");

const max_keyword_len = 20;

pub fn main() !void {
    var da_state: std.heap.DebugAllocator(.{}) = .init;
    defer if (da_state.deinit() == .leak) @panic("Memory leak detected");
    const allocator: std.mem.Allocator = da_state.allocator();

    var stdout_buf: [1024]u8 = undefined;
    var stdout_writer: std.fs.File.Writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout: *std.Io.Writer = &stdout_writer.interface;
    defer stdout.flush() catch {};

    var stderr_buf: [1024]u8 = undefined;
    var stderr_writer: std.fs.File.Writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr: *std.Io.Writer = &stderr_writer.interface;
    defer stderr.flush() catch {};

    var arg_iterator: std.process.ArgIterator = std.process.args();
    if (arg_iterator.inner.count > 2) {
        try stdout.print("Usage: zflow [script]", .{});
        return;
    }
    _ = arg_iterator.skip(); // Skip the first argument because it's program name.
    const file_path: []const u8 = arg_iterator.next() orelse {
        // TODO: Implement
        log.err("Interactive mode is not implemented yet", .{});
        return;
    };

    const file_content: [:0]const u8 = blk: {
        const file: std.fs.File = try std.fs.cwd().openFile(file_path, .{ .mode = .read_only });
        var file_reader_buf: [1024]u8 = undefined;
        var file_reader: std.fs.File.Reader = file.reader(&file_reader_buf);

        var buffer: std.ArrayList(u8) = .empty;
        defer buffer.deinit(allocator);
        try file_reader.interface.appendRemaining(allocator, &buffer, .unlimited);
        break :blk try buffer.toOwnedSliceSentinel(allocator, 0);
    };
    defer allocator.free(file_content);

    var report: Report = .{ .src_name = file_path, .src = file_content, .stderr = stderr };

    var tokens: std.ArrayList(Tokeziner.Token) = .empty;
    defer tokens.deinit(allocator);
    var tokenizer: Tokeziner = .init(file_content, &report);
    var token: Tokeziner.Token = try tokenizer.next();
    while (token.tag != .eof) : (token = try tokenizer.next())
        try tokens.append(allocator, token);
    if (tokenizer.was_invalid_token)
        return;

    for (tokens.items) |t| {
        log.debug("Token: Tag: {}; Value: '{s}'", .{ t.tag, file_content[t.loc.start..t.loc.end] });
    }

    var parser: Parser = .init(allocator, file_content, tokens.items, stderr);
    defer parser.deinit();
    const statements: []const Statement = try parser.parse();

    var interpreter: Interpreter = .init(allocator, stdout);
    defer interpreter.deinit();
    try interpreter.interpret(statements);
}
