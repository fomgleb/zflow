const std = @import("std");
const Interpreter = @import("Interpreter.zig");
const Env = @import("Env.zig");
const Loc = @import("Loc.zig");
const Statement = @import("Statement.zig").Statement;
const StoppableThread = @import("zig_kit").StoppableThread;
const Report = @import("Report.zig");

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
        ctx: *anyopaque,
        statements: []const Statement,
        workerFn: *const fn (
            self: *anyopaque,
            allocator: std.mem.Allocator,
            thread: *StoppableThread,
            parent_env: *Env,
            src: [:0]const u8,
            report: *Report,
            stmts: []const Statement,
        ) anyerror!void,

        pub fn init(ctx: anytype, statements: []const Statement) Task {
            return .{
                .ctx = ctx,
                .statements = statements,
                .workerFn = struct {
                    pub fn worker(
                        self: *anyopaque,
                        allocator: std.mem.Allocator,
                        thread: *StoppableThread,
                        parent_env: *Env,
                        src: [:0]const u8,
                        report: *Report,
                        stmts: []const Statement,
                    ) anyerror!void {
                        return @typeInfo(@TypeOf(ctx)).pointer.child.worker(
                            @ptrCast(@alignCast(self)),
                            allocator,
                            thread,
                            parent_env,
                            src,
                            report,
                            stmts,
                        );
                    }
                }.worker,
            };
        }

        pub fn worker(
            self: Task,
            allocator: std.mem.Allocator,
            thread: *StoppableThread,
            parent_env: *Env,
            src: [:0]const u8,
            report: *Report,
        ) !void {
            return self.workerFn(self.ctx, allocator, thread, parent_env, src, report, self.statements);
        }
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
