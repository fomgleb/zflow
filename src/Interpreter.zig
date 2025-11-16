const std = @import("std");
const Expression = @import("Expression.zig").Expression;
const Value = @import("Value.zig").Value;
const Statement = @import("Statement.zig").Statement;
const Env = @import("Env.zig");
const Report = @import("Report.zig");
const Loc = @import("Loc.zig");
const IntervalTask = @import("IntervalTask.zig");
const StoppableThread = @import("zig_kit").StoppableThread;
const Interpreter = @This();

allocator: std.mem.Allocator,
allocated_strs: std.ArrayList([]const u8) = .empty,
src: [:0]const u8,
stdout: std.fs.File.Writer,
report: *Report,
fn_return: ?FnReturn = null,

const FnReturn = struct {
    value: Value,
    loc: Loc,
};

pub const Error = error{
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

pub fn interpret(self: *Interpreter, env: *Env, stmts: []const Statement) Error!void {
    for (stmts) |stmt|
        self.execute(env, stmt) catch |err| switch (err) {
            error.RuntimeError => return,
            error.Return => self.runtimeErr("'return' must be in a function body", .{}, self.fn_return.?.loc) catch return,
            else => |e| return e,
        };
}

fn execute(self: *Interpreter, env: *Env, statement: Statement) !void {
    switch (statement.kind) {
        .expression => |e| _ = try self.evaluate(env, e),
        .print => |p| {
            self.stdout.interface.print("{f}", .{try self.evaluate(env, p)}) catch return error.StdoutWriteFailed;
            self.stdout.interface.flush() catch return error.StdoutWriteFailed;
        },
        .variable => |v| {
            const variable_value: ?Value = if (v.value) |val| try self.evaluate(env, val) else null;
            env.define(v.name, variable_value) catch |err| switch (err) {
                error.NameAlreadyDefined => return self.runtimeErr("variable with name '{s}' is already defined", .{v.name}, statement.loc),
                else => |e| return e,
            };
        },
        .block => |stmts| {
            var block_env: Env = .init(self.allocator, .{ .parent = env });
            defer block_env.deinit();
            for (stmts.items) |stmt|
                try self.execute(&block_env, stmt);
        },
        .if_else => |stmt| {
            if (try self.evaluateCondition(env, stmt.condition))
                try self.execute(env, stmt.true_branch.*)
            else if (stmt.false_branch) |f|
                try self.execute(env, f.*);
        },
        .interval_task => |i| {
            std.debug.assert(env.mutex_or_parent == .mutex);

            const interval: u64 = if (i.interval) |non_opt_interval|
                switch (try self.evaluate(env, non_opt_interval)) {
                    .timespan => |t| t,
                    else => |e| return self.expectedErr("'timestamp'", e, non_opt_interval.loc),
                }
            else
                std.time.ns_per_day * 360 * 100;
            const name: []const u8 = self.src[i.name.start + 1 .. i.name.end - 1];
            const interval_task: *IntervalTask = try self.allocator.create(IntervalTask);
            errdefer self.allocator.destroy(interval_task);
            interval_task.* = .{ .interval = interval };

            const task: *Value.Task = try self.allocator.create(Value.Task);
            errdefer self.allocator.destroy(task);
            task.* = interval_task.task(i.block);
            env.define(name, .{ .task = task }) catch |err| return switch (err) {
                error.NameAlreadyDefined => self.runtimeErr("task with name '{s}' already defined", .{name}, i.name),
                error.OutOfMemory => |e| e,
            };
        },
        .while_loop => |w| {
            while (try self.evaluateCondition(env, w.condition))
                try self.execute(env, w.body.*);
        },
        .terminal => |t| {
            const command: []const u8 = switch (try self.evaluate(env, t.command)) {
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
        .funcDecl => |f| {
            const fn_name: []const u8 = self.src[f.name.start..f.name.end];

            // Check collisions between param names and outer scope names.
            var params: std.StringHashMap(void) = .init(self.allocator);
            try params.ensureTotalCapacity(@intCast(f.params.len));
            defer params.deinit();
            for (f.params) |param_loc| {
                const param_name: []const u8 = self.src[param_loc.start..param_loc.end];
                if (env.values.contains(param_name))
                    return self.runtimeErr("function parameter shadows declaration of '{s}'", .{param_name}, param_loc);
                if (params.fetchPutAssumeCapacity(param_name, {}) != null)
                    return self.runtimeErr("function parameter with name '{s}' already exists", .{param_name}, param_loc);
                if (std.mem.eql(u8, fn_name, param_name))
                    return self.runtimeErr("function parameter shadows declaration of '{s}'", .{param_name}, param_loc);
            }

            const function: *Value.Func = try self.allocator.create(Value.Func);
            function.* = .{ .params = f.params, .body = f.body, .call = struct {
                fn func(interpreter: *Interpreter, fn_env: *Env, body: []const Statement) Value.Func.CallError!Value {
                    for (body) |stmt| {
                        interpreter.execute(fn_env, stmt) catch |err| switch (err) {
                            error.Return => return interpreter.fn_return.?.value,
                            else => |e| return e,
                        };
                    }
                    return .null;
                }
            }.func };
            env.define(fn_name, .{ .func = function }) catch |err| switch (err) {
                error.NameAlreadyDefined => return self.runtimeErr("identifier '{s}' is already defined", .{fn_name}, f.name),
                error.OutOfMemory => return error.OutOfMemory,
            };
        },
        .@"return" => |r_opt| {
            self.fn_return = .{
                .value = if (r_opt.value) |r| try self.evaluate(env, r) else .null,
                .loc = r_opt.keyword_loc,
            };
            return error.Return;
        },
    }
}

fn evaluate(self: *Interpreter, env: *Env, expression: Expression) !Value {
    switch (expression.kind) {
        .binary => |b| return self.evaluateBinary(env, b, expression),
        .grouping => |g| return self.evaluate(env, g.*),
        .literal => |l| return l,
        .unary => |u| {
            const r: Value = try self.evaluate(env, u.right.*);
            return switch (u.operator) {
                .negation => if (r == .number) .{ .number = -r.number } else self.expectedErr("'number'", r, u.right.loc),
                .logical_not => if (r == .bool) .{ .bool = !r.bool } else self.expectedErr("'bool'", r, u.right.loc),
            };
        },
        .variable_name => |n| {
            const var_name: []const u8 = self.src[n.start..n.end];
            const var_opt_val: ?Value = env.get(var_name) catch |err| switch (err) {
                error.NameNotDefined => return self.runtimeErr("variable with name '{s}' is not defined", .{var_name}, expression.loc),
            };
            return var_opt_val orelse return self.runtimeErr("variable with name '{s}' is defined but has no value", .{var_name}, expression.loc);
        },
        .assignment => |a| {
            const var_name: []const u8 = self.src[a.name.start..a.name.end];
            const var_new_val: Value = try self.evaluate(env, a.value.*);
            env.assign(var_name, var_new_val) catch |err| switch (err) {
                error.NameNotDefined => return self.runtimeErr("variable with name '{s}' is not defined", .{var_name}, a.name),
            };
            return var_new_val;
        },
        .fn_call => |fn_call| {
            const loc: Loc = .init(fn_call.callee.loc.end, fn_call.callee.loc.end + 1);

            var callee: Value.Func = switch (try self.evaluate(env, fn_call.callee.*)) {
                .func => |f| f.*,
                else => return self.runtimeErr("only functions can be called", .{}, loc),
            };

            if (callee.params.len != fn_call.args.len)
                return self.runtimeErr("expected number of arguments: {}, found {}", .{ callee.params.len, fn_call.args.len }, loc);

            var fn_env: Env = .init(self.allocator, .{ .parent = env });
            defer fn_env.deinit();

            for (callee.params, fn_call.args) |param_loc, arg_expr| {
                const param_name: []const u8 = self.src[param_loc.start..param_loc.end];
                fn_env.defineIgnoreParentCollision(param_name, try self.evaluate(env, arg_expr)) catch |err| switch (err) {
                    error.NameAlreadyDefined => unreachable,
                    error.OutOfMemory => return error.OutOfMemory,
                };
            }

            return callee.call(self, &fn_env, callee.body);
        },
    }
}

fn evaluateBinary(
    self: *Interpreter,
    env: *Env,
    binary: Expression.Kind.Binary,
    expression: Expression,
) (Error || error{RuntimeError})!Value {
    const left = try self.evaluate(env, binary.left.*);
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
            const right = try self.evaluate(env, binary.right.*);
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
            const right = try self.evaluate(env, binary.right.*);
            const r: bool = if (right == .bool) right.bool else return self.expectedErr("'bool'", right, binary.right.loc);
            return .{ .bool = r };
        },
    }
}

fn evaluateCondition(self: *Interpreter, env: *Env, condition: Expression) !bool {
    return switch (try self.evaluate(env, condition)) {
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
        .task => unreachable,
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
