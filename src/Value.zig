const std = @import("std");
const Interpreter = @import("Interpreter.zig");
const Env = @import("Env.zig");
const Loc = @import("Loc.zig");
const Statement = @import("Statement.zig").Statement;
const StoppableThread = @import("zig_kit").StoppableThread;

pub const Value = union(enum) {
    number: f64,
    string: []const u8,
    bool: bool,
    timespan: u64,
    func: *const Func,
    task: *const Task,
    null,

    pub const Func = struct {
        params: []const Loc,
        body: []const Statement,
        call: *const fn (interpreter: *Interpreter, fn_env: *Env, body: []const Statement) CallError!Value,

        pub const CallError = Interpreter.Error || error{RuntimeError};
    };

    pub const Task = struct {
        thread: *StoppableThread,
        statements: []const Statement,
    };

    pub fn format(self: Value, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try switch (self) {
            .number => |n| writer.print("{}\n", .{n}),
            .string => |s| writer.print("{s}\n", .{s}),
            .bool => |b| writer.print("{s}\n", .{if (b) "true" else "false"}),
            .timespan => |t| writer.print("{D}\n", .{t}),
            .func => writer.print("TODO: Show an error when trying to print strange thing\n", .{}),
            .task => unreachable,
            .null => writer.print("null\n", .{}),
        };
    }
};
