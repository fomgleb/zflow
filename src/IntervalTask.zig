const std = @import("std");
const builtin = @import("builtin");
const Statement = @import("Statement.zig").Statement;
const StoppableThread = @import("zig_kit").StoppableThread;
const Interpreter = @import("Interpreter.zig");
const Report = @import("Report.zig");
const IntervalTask = @This();

allocator: std.mem.Allocator,
src: [:0]const u8,
report: *Report,
statements: []const Statement,
interval: u64,
thread: *StoppableThread,

pub fn run(
    allocator: std.mem.Allocator,
    src: [:0]const u8,
    report: *Report,
    statements: []const Statement,
    interval: u64,
) !*StoppableThread {
    const thread: *StoppableThread = try allocator.create(StoppableThread);
    thread.* = .{};
    const self: IntervalTask = .{
        .allocator = allocator,
        .src = src,
        .report = report,
        .statements = statements,
        .interval = interval,
        .thread = thread,
    };
    try thread.start(worker, .{self});

    return thread;
}

fn worker(self: IntervalTask) !void {
    defer self.allocator.destroy(self.thread);

    const stdout_buf: []u8 = try self.allocator.alloc(u8, 256);
    defer self.allocator.free(stdout_buf);
    var interpreter: Interpreter = try .init(self.allocator, self.src, stdout_buf, self.report);

    var timer: std.time.Timer = try .start();
    var overdue_time: u64 = 0;
    while (!self.thread.shouldStop()) {
        const remaining_time: i65 = @as(i65, self.interval) - @as(i65, timer.read()) - overdue_time;
        if (remaining_time > 0) {
            const sleep_time: u64 = if (builtin.mode == .Debug) std.time.ns_per_s else @intCast(remaining_time);
            if (remaining_time > std.time.ns_per_ms) std.Thread.sleep(sleep_time);
            continue;
        }

        try interpreter.interpret(self.statements, null);

        overdue_time = @intCast(-(@as(i65, self.interval) - @as(i65, timer.lap()) - overdue_time));
    }
}
