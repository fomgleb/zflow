const std = @import("std");
const builtin = @import("builtin");
const Statement = @import("Statement.zig").Statement;
const StoppableThread = @import("zig_kit").StoppableThread;
const Interpreter = @import("Interpreter.zig");
const Report = @import("Report.zig");

pub fn run(
    /// Thread-safe allocator.
    allocator: std.mem.Allocator,
    src: [:0]const u8,
    report: *Report,
    statements: []const Statement,
    interval: u64,
) !*StoppableThread {
    const thread: *StoppableThread = try allocator.create(StoppableThread);
    thread.* = .{};
    try thread.start(worker, .{ allocator, src, report, statements, interval, thread });
    return thread;
}

fn worker(
    allocator: std.mem.Allocator,
    src: [:0]const u8,
    report: *Report,
    statements: []const Statement,
    interval: u64,
    thread: *StoppableThread,
) !void {
    defer allocator.destroy(thread);

    const stdout_buf: []u8 = try allocator.alloc(u8, 256);
    defer allocator.free(stdout_buf);
    var interpreter: Interpreter = try .init(allocator, src, stdout_buf, report);

    var timer: std.time.Timer = try .start();
    var overdue_time: u64 = 0;
    while (!thread.shouldStop()) {
        const remaining_time: i65 = @as(i65, interval) - @as(i65, timer.read()) - overdue_time;
        if (remaining_time > 0) {
            const sleep_time: u64 = if (builtin.mode == .Debug) std.time.ns_per_s else @intCast(remaining_time);
            if (remaining_time > std.time.ns_per_ms) std.Thread.sleep(sleep_time);
            continue;
        }

        try interpreter.interpret(statements, null);

        overdue_time = @intCast(-(@as(i65, interval) - @as(i65, timer.lap()) - overdue_time));
    }
}
