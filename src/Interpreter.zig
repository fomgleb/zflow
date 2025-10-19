const std = @import("std");
const Expression = @import("Expression.zig").Expression;
const Any = @import("Any.zig").Any;
const Statement = @import("Statement.zig").Statement;
const Environment = @import("Environment.zig");
const Report = @import("Report.zig");
const Loc = @import("Tokenizer.zig").Token.Loc;
const Interpreter = @This();

allocator: std.mem.Allocator,
allocated_strs: std.ArrayList([]const u8) = .empty,
stdout: *std.Io.Writer,
environment: Environment,
report: *Report,

const Error = error{ RuntimeError, StdoutWriteFailed, StderrWriteFailed, OutOfMemory };

pub fn init(allocator: std.mem.Allocator, stdout: *std.Io.Writer, report: *Report) Interpreter {
    return .{
        .allocator = allocator,
        .stdout = stdout,
        .environment = .init(allocator),
        .report = report,
    };
}

pub fn deinit(self: *Interpreter) void {
    for (self.allocated_strs.items) |str| {
        self.allocator.free(str);
    }
    self.allocated_strs.deinit(self.allocator);
    self.environment.deinit();
}

pub fn interpret(self: *Interpreter, statements: []const Statement) error{
    StdoutWriteFailed,
    StderrWriteFailed,
    OutOfMemory,
}!void {
    for (statements) |statement|
        self.execute(statement) catch |err| switch (err) {
            error.RuntimeError => return,
            else => |e| return e,
        };
}

pub fn execute(self: *Interpreter, statement: Statement) Error!void {
    switch (statement.kind) {
        .expression => |e| _ = try self.evaluate(e),
        .print => |p| self.stdout.print("{f}", .{try self.evaluate(p)}) catch return error.StdoutWriteFailed,
        .variable => |v| {
            const variable_value: ?Any = if (v.value) |val| try self.evaluate(val) else null;
            self.environment.define(v.name, variable_value) catch |err| switch (err) {
                error.NameAlreadyDefined => return self.runtimeError(statement.loc, "variable with this name is already declared"),
                else => |e| return e,
            };
        },
    }
}

pub fn evaluate(self: *Interpreter, expression: Expression) Error!Any {
    switch (expression) {
        .binary => |b| {
            const left: Any = try self.evaluate(b.left.*);
            const right: Any = try self.evaluate(b.right.*);
            switch (b.operator) {
                .not_equal => return .{ .bool = !isEqual(left, right) },
                .equal => return .{ .bool = isEqual(left, right) },
                .greater => return .{ .bool = left.number > right.number },
                .greater_or_equal => return .{ .bool = left.number >= right.number },
                .less => return .{ .bool = left.number < right.number },
                .less_or_equal => return .{ .bool = left.number <= right.number },
                .minus => return .{ .number = left.number - right.number },
                .plus => return .{ .number = left.number + right.number },
                .concat_strings => {
                    const str: []u8 = try self.allocStr(left.string.len + right.string.len);
                    var str_writer: std.Io.Writer = .fixed(str);
                    str_writer.writeAll(left.string) catch unreachable;
                    str_writer.writeAll(right.string) catch unreachable;
                    return .{ .string = str };
                },
                .divide => return .{ .number = left.number / right.number },
                .multiply => return .{ .number = left.number * right.number },
            }
        },
        .grouping => |g| return self.evaluate(g.expression.*),
        .literal => |l| switch (l) {
            .bool => |b| return .{ .bool = b == true },
            .null => return .{ .null = {} },
            .string => |s| return .{ .string = s[1 .. s.len - 1] },
            .number => |n| return .{ .number = std.fmt.parseFloat(f64, n) catch unreachable },
        },
        .unary => |u| {
            const right: Any = try self.evaluate(u.right.*);
            switch (u.operator) {
                .negation => return .{ .number = -right.number },
                .logical_not => return .{ .bool = !right.bool },
            }
        },
        .variable_name => |n| {
            return (self.environment.get(n) catch unreachable) orelse .{ .null = {} };
        },
    }
}

fn allocStr(self: *Interpreter, len: usize) ![]u8 {
    const str: []u8 = try self.allocator.alloc(u8, len);
    try self.allocated_strs.append(self.allocator, str);
    return str;
}

// TODO: Comparing different types should give an error.
fn isEqual(left: Any, right: Any) bool {
    switch (left) {
        .number => |l| switch (right) {
            .number => |r| return l == r,
            .string => return false,
            .bool => return false,
            .null => return false,
        },
        .string => |l| switch (right) {
            .number => return false,
            .string => |r| return std.mem.eql(u8, l, r),
            .bool => return false,
            .null => return false,
        },
        .bool => |l| switch (right) {
            .number => return false,
            .string => return false,
            .bool => |r| return l == r,
            .null => return false,
        },
        .null => switch (right) {
            .number => return false,
            .string => return false,
            .bool => return false,
            .null => return true,
        },
    }
}

fn runtimeError(self: *Interpreter, loc: Loc, msg: []const u8) error{ RuntimeError, StderrWriteFailed } {
    try self.report.runtimeError(loc, msg);
    return error.RuntimeError;
}
