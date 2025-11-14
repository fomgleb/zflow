const std = @import("std");
const builtin = @import("builtin");
const Statement = @import("Statement.zig").Statement;
const StoppableThread = @import("zig_kit").StoppableThread;
const Interpreter = @import("Interpreter.zig");
const Report = @import("Report.zig");
const Env = @import("Env.zig");
const Value = @import("Value.zig").Value;
const IntervalTask = @This();

interval: u64,

pub fn worker(
    self: *IntervalTask,
    allocator: std.mem.Allocator,
    thread: *StoppableThread,
    parent_env: *Env,
    src: [:0]const u8,
    report: *Report,
    statements: []const Statement,
) !void {
    const stdout_buf: []u8 = try allocator.alloc(u8, 256);
    defer allocator.free(stdout_buf);

    var interpreter: Interpreter = try .init(allocator, src, stdout_buf, report);
    defer interpreter.deinit();

    var timer: std.time.Timer = try .start();
    var overdue_time: u64 = 0;
    while (!thread.shouldStop()) {
        const remaining_time: i65 = @as(i65, self.interval) - @as(i65, timer.read()) - overdue_time;
        if (remaining_time > 0) {
            const sleep_time: u64 = if (builtin.mode == .Debug) std.time.ns_per_s else @intCast(remaining_time);
            if (remaining_time > std.time.ns_per_ms) std.Thread.sleep(sleep_time);
            continue;
        }

        var env: Env = .init(allocator, .{ .parent = parent_env });
        defer env.deinit();

        try interpreter.interpret(&env, statements);

        overdue_time = @intCast(-(@as(i65, self.interval) - @as(i65, timer.lap()) - overdue_time));
    }
}

pub fn task(self: *IntervalTask, statements: []const Statement) Value.Task {
    return Value.Task.init(self, statements);
}
