const std = @import("std");
const Expression = @import("Expression.zig").Expression;
const Any = @import("Any.zig").Any;
const Statement = @import("Statement.zig").Statement;
const Environment = @import("Environment.zig");
const Report = @import("Report.zig");
const Loc = @import("Tokenizer.zig").Token.Loc;
const IntervalTask = @import("IntervalTask.zig");
const StoppableThread = @import("zig_kit").StoppableThread;
const Interpreter = @This();

allocator: std.mem.Allocator,
allocated_strs: std.ArrayList([]const u8) = .empty,
src: [:0]const u8,
stdout: std.fs.File.Writer,
report: *Report,
interval_tasks: std.ArrayList(*StoppableThread) = .empty,

const InterpretError = error{ StdoutWriteFailed, StderrWriteFailed, OutOfMemory } || StoppableThread.StartError;

pub fn init(
    allocator: std.mem.Allocator,
    src: [:0]const u8,
    stdout_buf: []u8,
    report: *Report,
    tasks_count: usize,
) error{OutOfMemory}!Interpreter {
    return .{
        .allocator = allocator,
        .src = src,
        .stdout = std.fs.File.stdout().writer(stdout_buf),
        .report = report,
        .interval_tasks = try .initCapacity(allocator, tasks_count),
    };
}

pub fn deinit(self: *Interpreter) void {
    for (self.allocated_strs.items) |str|
        self.allocator.free(str);
    self.allocated_strs.deinit(self.allocator);
    for (self.interval_tasks.items) |*interval_task|
        interval_task.*.stop();
    self.interval_tasks.deinit(self.allocator);
}

pub fn interpret(self: *Interpreter, statements: []const Statement) InterpretError!void {
    var environment: Environment = .init(self.allocator, null);
    defer environment.deinit();

    for (statements) |statement|
        self.execute(&environment, statement) catch |err| switch (err) {
            error.RuntimeError => return,
            else => |e| return e,
        };
}

fn execute(self: *Interpreter, environment: *Environment, statement: Statement) !void {
    switch (statement.kind) {
        .expression => |e| _ = try self.evaluate(environment, e),
        .print => |p| {
            self.stdout.interface.print("{f}", .{try self.evaluate(environment, p)}) catch return error.StdoutWriteFailed;
            self.stdout.interface.flush() catch return error.StdoutWriteFailed;
        },
        .variable => |v| {
            const variable_value: ?Any = if (v.value) |val| try self.evaluate(environment, val) else null;
            environment.define(v.name, variable_value) catch |err| switch (err) {
                error.NameAlreadyDefined => return self.runtimeError(statement.loc, "variable with this name is already defined"),
                else => |e| return e,
            };
        },
        .block => |stmts| {
            var block_environment: Environment = .init(self.allocator, environment);
            defer block_environment.deinit();
            for (stmts.items) |stmt|
                try self.execute(&block_environment, stmt);
        },
        .if_else => |stmt| {
            const condition: bool = switch (try self.evaluate(environment, stmt.condition)) {
                .bool => |b| b,
                else => return self.runtimeError(stmt.condition.loc, "condition must be bool"),
            };
            if (condition)
                try self.execute(environment, stmt.true_branch.*)
            else if (stmt.false_branch) |f|
                try self.execute(environment, f.*);
        },
        .interval_task => |i| {
            const interval: u64 = switch (try self.evaluate(environment, i.interval)) {
                .timespan => |t| t,
                else => |e| return self.expectedError(i.interval.loc, "'timestamp'", e),
            };
            const interval_task_ptr: **StoppableThread = self.interval_tasks.addOneAssumeCapacity();
            interval_task_ptr.* = try IntervalTask.run(self.allocator, self.src, self.report, i.block.items, interval);
        },
    }
}

fn evaluate(self: *Interpreter, environment: *Environment, expression: Expression) !Any {
    switch (expression.kind) {
        .binary => |b| return self.evaluateBinary(environment, b, expression),
        .grouping => |g| return self.evaluate(environment, g.*),
        .literal => |l| return l,
        .unary => |u| {
            const r: Any = try self.evaluate(environment, u.right.*);
            return switch (u.operator) {
                .negation => if (r == .number) .{ .number = -r.number } else self.expectedError(u.right.loc, "'number'", r),
                .logical_not => if (r == .bool) .{ .bool = !r.bool } else self.expectedError(u.right.loc, "'bool'", r),
            };
        },
        .variable_name => |n| {
            const var_name: []const u8 = self.src[n.start..n.end];
            const var_opt_val: ?Any = environment.get(var_name) catch |err| switch (err) {
                error.NameNotDefined => return self.runtimeError(expression.loc, "variable with this name is not defined"),
            };
            return var_opt_val orelse return self.runtimeError(expression.loc, "variable with this name is defined but has no value");
        },
        .assignment => |a| {
            const var_name: []const u8 = self.src[a.name.start..a.name.end];
            const var_new_val: Any = try self.evaluate(environment, a.value.*);
            environment.assign(var_name, var_new_val) catch |err| switch (err) {
                error.NameNotDefined => return self.runtimeError(a.name, "variable with this name is not defined"),
            };
            return var_new_val;
        },
    }
}

fn evaluateBinary(
    self: *Interpreter,
    environment: *Environment,
    binary: Expression.Kind.Binary,
    expression: Expression,
) (InterpretError || error{RuntimeError})!Any {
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
            const loc: Loc = expression.loc;
            switch (binary.operator) {
                .not_equal => return .{ .bool = !(try self.isEqual(left, right, loc)) },
                .equal => return .{ .bool = try self.isEqual(left, right, loc) },
                .greater, .greater_or_equal, .less, .less_or_equal, .minus, .plus, .divide, .multiply => |op| {
                    return switch (left) {
                        .number => |l| switch (right) {
                            .number => |r| compareNumbers(l, op, r, false),
                            else => self.expectedError(binary.right.loc, "'number'", right),
                        },
                        .timespan => |l| switch (right) {
                            .timespan => |r| compareNumbers(l, op, r, true),
                            else => self.expectedError(binary.right.loc, "'timespan'", right),
                        },
                        else => self.expectedError(binary.left.loc, "'number' or 'timespan'", left),
                    };
                },
                .concat_strings => {
                    const l: []const u8 = if (left == .string) left.string else return self.expectedError(binary.left.loc, "'string'", left);
                    const r: []const u8 = if (right == .string) right.string else return self.expectedError(binary.right.loc, "'string'", right);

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
            const l: bool = if (left == .bool) left.bool else return self.expectedError(binary.left.loc, "'bool'", left);
            if (l == if (logic == .logic_and) false else if (logic == .logic_or) true else unreachable)
                return .{ .bool = l };
            const right = try self.evaluate(environment, binary.right.*);
            const r: bool = if (right == .bool) right.bool else return self.expectedError(binary.right.loc, "'bool'", right);
            return .{ .bool = r };
        },
    }
}

fn allocStr(self: *Interpreter, len: usize) ![]u8 {
    const str: []u8 = try self.allocator.alloc(u8, len);
    try self.allocated_strs.append(self.allocator, str);
    return str;
}

fn isEqual(self: *Interpreter, left: Any, right: Any, expr_loc: Loc) error{ RuntimeError, StderrWriteFailed }!bool {
    return switch (left) {
        .number => |l| switch (right) {
            .number => |r| l == r,
            .string => self.runtimeError(expr_loc, "can't compare number with string"),
            .bool => self.runtimeError(expr_loc, "can't compare number with bool"),
            .timespan => self.runtimeError(expr_loc, "can't compare number with timespan"),
            .null => self.runtimeError(expr_loc, "can't compare number with null"),
        },
        .string => |l| switch (right) {
            .number => self.runtimeError(expr_loc, "can't compare string with number"),
            .string => |r| std.mem.eql(u8, l, r),
            .bool => self.runtimeError(expr_loc, "can't compare string with bool"),
            .timespan => self.runtimeError(expr_loc, "can't compare string with timespan"),
            .null => self.runtimeError(expr_loc, "can't compare string with null"),
        },
        .bool => |l| switch (right) {
            .number => self.runtimeError(expr_loc, "can't compare bool with number"),
            .string => self.runtimeError(expr_loc, "can't compare bool with string"),
            .bool => |r| l == r,
            .timespan => self.runtimeError(expr_loc, "can't compare bool with timespan"),
            .null => self.runtimeError(expr_loc, "can't compare bool with null"),
        },
        .timespan => |t| switch (right) {
            .number => self.runtimeError(expr_loc, "can't compare timespan with number"),
            .string => self.runtimeError(expr_loc, "can't compare timespan with string"),
            .bool => self.runtimeError(expr_loc, "can't compare timespan with bool"),
            .timespan => |r| t == r,
            .null => self.runtimeError(expr_loc, "can't compare timespan with null"),
        },
        .null => switch (right) {
            .number => self.runtimeError(expr_loc, "can't compare null with number"),
            .string => self.runtimeError(expr_loc, "can't compare null with string"),
            .bool => self.runtimeError(expr_loc, "can't compare null with bool"),
            .timespan => self.runtimeError(expr_loc, "can't compare null with timespan"),
            .null => true,
        },
    };
}

fn compareNumbers(left: anytype, op: Expression.Kind.Binary.Operator, right: anytype, comptime is_timespan: bool) Any {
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

fn runtimeError(self: *Interpreter, loc: Loc, comptime msg: []const u8) error{ RuntimeError, StderrWriteFailed } {
    try self.report.err(loc, "runtime error: " ++ msg, .{});
    return error.RuntimeError;
}

fn expectedError(self: *Interpreter, loc: Loc, exp: []const u8, found: Any) error{ RuntimeError, StderrWriteFailed } {
    try self.report.err(loc, "runtime error: expected {s}, found '{s}'", .{ exp, @tagName(found) });
    return error.RuntimeError;
}
