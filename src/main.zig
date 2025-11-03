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
const StoppableThread = @import("zig_kit").StoppableThread;

const max_keyword_len = 20;

var interrupted_signal: bool = false;

pub fn main() !u8 {
    if (std.os.linux.sigaction(std.os.linux.SIG.INT, &.{
        .handler = .{ .handler = onInterruptSignal },
        .mask = std.os.linux.sigfillset(),
        .flags = 0,
    }, null) != 0) return error.SigactionFailed;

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
        return 1;
    }
    _ = arg_iterator.skip(); // Skip the first argument because it's program name.
    const file_path: []const u8 = arg_iterator.next() orelse {
        // TODO: Implement
        log.err("Interactive mode is not implemented yet", .{});
        return 1;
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

    var tokenizer: Tokeziner = .init(file_content, &report);
    const tokens: []const Tokeziner.Token = try tokenizer.getTokens(allocator);
    defer allocator.free(tokens);
    if (tokenizer.was_invalid_token) return 1;

    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena_allocator: std.mem.Allocator = arena_state.allocator();

    var parser: Parser = .init(arena_allocator, file_content, tokens, &report);
    const statements: []const Statement = try parser.parseLeaky();
    if (parser.had_error) return 1;

    const tasks_count: usize = blk: {
        var count: usize = 0;
        for (tokens) |token| if (token.tag == .keyword_task) {
            count += 1;
        };
        break :blk count;
    };
    var tasks_storage: std.ArrayList(*StoppableThread) = try .initCapacity(allocator, tasks_count);
    defer tasks_storage.deinit(allocator);
    defer for (tasks_storage.items) |*task| task.*.stop();

    var interpreter: Interpreter = try .init(arena_allocator, file_content, &stdout_buf, &report);
    try interpreter.interpret(statements, &tasks_storage);
    defer interpreter.deinit();
    while (tasks_storage.items.len != 0 and !interrupted_signal) std.Thread.sleep(std.time.ns_per_s);

    return 0;
}

fn onInterruptSignal(_: i32) callconv(.c) void {
    interrupted_signal = true;
}
