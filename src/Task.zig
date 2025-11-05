const StoppableThread = @import("zig_kit").StoppableThread;
const Statement = @import("Statement.zig").Statement;

name: []const u8,
thread: *StoppableThread,
statements: []const Statement,
