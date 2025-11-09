const std = @import("std");
const Expression = @import("Expression.zig").Expression;
const Value = @import("Value.zig").Value;
const Statement = @import("Statement.zig").Statement;
const Environment = @import("Environment.zig");
const Report = @import("Report.zig");
const Loc = @import("Loc.zig");
const IntervalTask = @import("IntervalTask.zig");
const StoppableThread = @import("zig_kit").StoppableThread;
const Task = @import("Task.zig");
const Interpreter = @This();

allocator: std.mem.Allocator,
allocated_strs: std.ArrayList([]const u8) = .empty,
src: [:0]const u8,
stdout: std.fs.File.Writer,
report: *Report,

const InterpretError = error{
    StdoutWriteFailed,
    StderrWriteFailed,
    OutOfMemory,
} || StoppableThread.StartError || std.process.Child.SpawnError;

pub fn init(
    allocator: std.mem.Allocator,
    src: [:0]const u8,
    stdout_buf: []u8,
    report: *Report,
) error{OutOfMemory}!Interpreter {
    return .{
        .allocator = allocator,
        .src = src,
        .stdout = std.fs.File.stdout().writer(stdout_buf),
        .report = report,
    };
}

pub fn deinit(self: *Interpreter) void {
    for (self.allocated_strs.items) |str|
        self.allocator.free(str);
    self.allocated_strs.deinit(self.allocator);
}

pub fn interpret(
    self: *Interpreter,
    statements: []const Statement,
    tasks_storage: ?*std.ArrayList(Task),
) InterpretError!void {
    var environment: Environment = .init(self.allocator, null);
    defer environment.deinit();

    environment.define("clock", .{ .func = .{ .args_cnt = 0, .call = struct {
        fn f(_: Interpreter, _: std.ArrayList(Value)) Value {
            return .{ .number = @floatFromInt(std.time.milliTimestamp()) };
        }
    }.f } }) catch |err| switch (err) {
        error.NameAlreadyDefined => unreachable,
        else => |e| return e,
    };

    for (statements) |statement|
        self.execute(&environment, statement, tasks_storage) catch |err| switch (err) {
            error.RuntimeError => return,
            else => |e| return e,
        };
}

fn execute(
    self: *Interpreter,
    environment: *Environment,
    statement: Statement,
    tasks_storage: ?*std.ArrayList(Task),
) !void {
    switch (statement.kind) {
        .expression => |e| _ = try self.evaluate(environment, e),
        .print => |p| {
            self.stdout.interface.print("{f}", .{try self.evaluate(environment, p)}) catch return error.StdoutWriteFailed;
            self.stdout.interface.flush() catch return error.StdoutWriteFailed;
        },
        .variable => |v| {
            const variable_value: ?Value = if (v.value) |val| try self.evaluate(environment, val) else null;
            environment.define(v.name, variable_value) catch |err| switch (err) {
                error.NameAlreadyDefined => return self.runtimeErr("variable with name '{s}' is already defined", .{v.name}, statement.loc),
                else => |e| return e,
            };
        },
        .block => |stmts| {
            var block_environment: Environment = .init(self.allocator, environment);
            defer block_environment.deinit();
            for (stmts.items) |stmt|
                try self.execute(&block_environment, stmt, null);
        },
        .if_else => |stmt| {
            if (try self.evaluateCondition(environment, stmt.condition))
                try self.execute(environment, stmt.true_branch.*, null)
            else if (stmt.false_branch) |f|
                try self.execute(environment, f.*, null);
        },
        .interval_task => |i| {
            const interval: u64 = if (i.interval) |non_opt_interval|
                switch (try self.evaluate(environment, non_opt_interval)) {
                    .timespan => |t| t,
                    else => |e| return self.expectedErr("'timestamp'", e, non_opt_interval.loc),
                }
            else
                std.time.ns_per_day * 360 * 100;
            const interval_task_ptr: *Task = tasks_storage.?.addOneAssumeCapacity();
            interval_task_ptr.* = .{
                .name = i.name[1 .. i.name.len - 1],
                .thread = try IntervalTask.run(self.allocator, self.src, self.report, i.block.items, interval),
                .statements = i.block.items,
            };
        },
        .while_loop => |w| {
            while (try self.evaluateCondition(environment, w.condition))
                try self.execute(environment, w.body.*, null);
        },
        .terminal => |t| {
            const command: []const u8 = switch (try self.evaluate(environment, t.command)) {
                .string => |s| try std.mem.concat(
                    self.allocator,
                    u8,
                    &.{ s, "; echo '\nPress Enter to close...'; read" },
                ),
                else => |e| return self.expectedErr("'string'", e, t.command.loc),
            };
            defer self.allocator.free(command);

            var process: std.process.Child = .init(&.{ "gnome-terminal", "--", "bash", "-c", command }, self.allocator);
            _ = try process.spawnAndWait();
        },
    }
}

fn evaluate(self: *Interpreter, environment: *Environment, expression: Expression) !Value {
    switch (expression.kind) {
        .binary => |b| return self.evaluateBinary(environment, b, expression),
        .grouping => |g| return self.evaluate(environment, g.*),
        .literal => |l| return l,
        .unary => |u| {
            const r: Value = try self.evaluate(environment, u.right.*);
            return switch (u.operator) {
                .negation => if (r == .number) .{ .number = -r.number } else self.expectedErr("'number'", r, u.right.loc),
                .logical_not => if (r == .bool) .{ .bool = !r.bool } else self.expectedErr("'bool'", r, u.right.loc),
            };
        },
        .variable_name => |n| {
            const var_name: []const u8 = self.src[n.start..n.end];
            const var_opt_val: ?Value = environment.get(var_name) catch |err| switch (err) {
                error.NameNotDefined => return self.runtimeErr("variable with name '{s}' is not defined", .{var_name}, expression.loc),
            };
            return var_opt_val orelse return self.runtimeErr("variable with name '{s}' is defined but has no value", .{var_name}, expression.loc);
        },
        .assignment => |a| {
            const var_name: []const u8 = self.src[a.name.start..a.name.end];
            const var_new_val: Value = try self.evaluate(environment, a.value.*);
            environment.assign(var_name, var_new_val) catch |err| switch (err) {
                error.NameNotDefined => return self.runtimeErr("variable with name '{s}' is not defined", .{var_name}, a.name),
            };
            return var_new_val;
        },
        .call => |c| {
            const fn_call_loc: Loc = .init(c.callee.loc.end, c.callee.loc.end + 1);

            const callee: Value.Func = switch (try self.evaluate(environment, c.callee.*)) {
                .func => |f| f,
                else => return self.runtimeErr("only functions can be called", .{}, fn_call_loc),
            };

            if (callee.args_cnt != c.args.items.len)
                return self.runtimeErr("expected {} arguments, found {}", .{ callee.args_cnt, c.args.items.len }, fn_call_loc);

            var args: std.ArrayList(Value) = try .initCapacity(self.allocator, c.args.items.len);
            for (c.args.items) |arg|
                args.appendAssumeCapacity(try self.evaluate(environment, arg));

            return callee.call(self.*, args);
        },
    }
}

fn evaluateBinary(
    self: *Interpreter,
    environment: *Environment,
    binary: Expression.Kind.Binary,
    expression: Expression,
) (InterpretError || error{RuntimeError})!Value {
    const left = try self.evaluate(environment, binary.left.*);
    switch (binary.operator) {
        .not_equal,
        .equal,
        .greater,
        .greater_or_equal,
        .less,
        .less_or_equal,
        .minus,
        .plus,
        .divide,
        .multiply,
        .concat_strings,
        => {
            const right = try self.evaluate(environment, binary.right.*);
            switch (binary.operator) {
                .not_equal => return .{ .bool = !(try self.isEqual(left, right, expression.loc)) },
                .equal => return .{ .bool = try self.isEqual(left, right, expression.loc) },
                .greater, .greater_or_equal, .less, .less_or_equal, .minus, .plus, .divide, .multiply => |op| {
                    return switch (left) {
                        .number => |l| switch (right) {
                            .number => |r| compareNumbers(l, op, r, false),
                            else => self.incompatibleTypesErr(left, right, expression.loc),
                        },
                        .timespan => |l| switch (right) {
                            .timespan => |r| compareNumbers(l, op, r, true),
                            else => self.incompatibleTypesErr(left, right, expression.loc),
                        },
                        else => self.expectedErr("'number' or 'timespan'", left, binary.left.loc),
                    };
                },
                .concat_strings => {
                    const l: []const u8 = if (left == .string) left.string else return self.expectedErr("'string'", left, binary.left.loc);
                    const r: []const u8 = if (right == .string) right.string else return self.expectedErr("'string'", right, binary.right.loc);

                    const str: []u8 = try self.allocStr(l.len + r.len);
                    var str_writer: std.Io.Writer = .fixed(str);
                    str_writer.writeAll(l) catch unreachable;
                    str_writer.writeAll(r) catch unreachable;
                    return .{ .string = str };
                },
                .logic_and, .logic_or => unreachable,
            }
        },
        .logic_and, .logic_or => |logic| {
            const l: bool = if (left == .bool) left.bool else return self.expectedErr("'bool'", left, binary.left.loc);
            if (l == if (logic == .logic_and) false else if (logic == .logic_or) true else unreachable)
                return .{ .bool = l };
            const right = try self.evaluate(environment, binary.right.*);
            const r: bool = if (right == .bool) right.bool else return self.expectedErr("'bool'", right, binary.right.loc);
            return .{ .bool = r };
        },
    }
}

fn evaluateCondition(self: *Interpreter, environment: *Environment, condition: Expression) !bool {
    return switch (try self.evaluate(environment, condition)) {
        .bool => |b| b,
        else => |e| self.expectedErr("'bool' in condition", e, condition.loc),
    };
}

fn allocStr(self: *Interpreter, len: usize) ![]u8 {
    const str: []u8 = try self.allocator.alloc(u8, len);
    try self.allocated_strs.append(self.allocator, str);
    return str;
}

fn isEqual(self: *Interpreter, left: Value, right: Value, expr_loc: Loc) error{ RuntimeError, StderrWriteFailed }!bool {
    return switch (left) {
        .number => |l| switch (right) {
            .number => |r| l == r,
            else => self.incompatibleTypesErr(left, right, expr_loc),
        },
        .string => |l| switch (right) {
            .string => |r| std.mem.eql(u8, l, r),
            else => self.incompatibleTypesErr(left, right, expr_loc),
        },
        .bool => |l| switch (right) {
            .bool => |r| l == r,
            else => self.incompatibleTypesErr(left, right, expr_loc),
        },
        .timespan => |t| switch (right) {
            .timespan => |r| t == r,
            else => self.incompatibleTypesErr(left, right, expr_loc),
        },
        .func => |f| switch (right) {
            .func => |r| f.call == r.call,
            else => self.incompatibleTypesErr(left, right, expr_loc),
        },
        .null => switch (right) {
            .null => true,
            else => self.incompatibleTypesErr(left, right, expr_loc),
        },
    };
}

fn compareNumbers(left: anytype, op: Expression.Kind.Binary.Operator, right: anytype, comptime is_timespan: bool) Value {
    return switch (op) {
        .greater => .{ .bool = left > right },
        .greater_or_equal => .{ .bool = left >= right },
        .less => .{ .bool = left < right },
        .less_or_equal => .{ .bool = left <= right },
        .minus => if (is_timespan) .{ .timespan = left - right } else .{ .number = left - right },
        .plus => if (is_timespan) .{ .timespan = left + right } else .{ .number = left + right },
        .divide => if (is_timespan) .{ .timespan = left / right } else .{ .number = left / right },
        .multiply => if (is_timespan) .{ .timespan = left * right } else .{ .number = left * right },
        else => unreachable,
    };
}

fn runtimeErr(self: *Interpreter, comptime msg: []const u8, fmt: anytype, loc: Loc) error{ RuntimeError, StderrWriteFailed } {
    try self.report.err(loc, "runtime error: " ++ msg, fmt);
    return error.RuntimeError;
}

fn expectedErr(self: *Interpreter, exp: []const u8, found: Value, loc: Loc) error{ RuntimeError, StderrWriteFailed } {
    return self.runtimeErr("expected {s}, found '{s}'", .{ exp, @tagName(found) }, loc);
}

fn incompatibleTypesErr(self: *Interpreter, left: Value, right: Value, loc: Loc) error{ RuntimeError, StderrWriteFailed } {
    return self.runtimeErr("incompatible types: '{s}' and '{s}'", .{ @tagName(left), @tagName(right) }, loc);
}
