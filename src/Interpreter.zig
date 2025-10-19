const std = @import("std");
const Expression = @import("Expression.zig").Expression;
const Any = @import("Any.zig").Any;
const Statement = @import("Statement.zig").Statement;
const Environment = @import("Environment.zig");
const Interpreter = @This();

allocator: std.mem.Allocator,
allocated_strs: std.ArrayList([]const u8) = .empty,
stdout: *std.Io.Writer,
environment: Environment,

pub fn init(allocator: std.mem.Allocator, stdout: *std.Io.Writer) Interpreter {
    return .{
        .allocator = allocator,
        .stdout = stdout,
        .environment = .init(allocator),
    };
}

pub fn deinit(self: *Interpreter) void {
    for (self.allocated_strs.items) |str| {
        self.allocator.free(str);
    }
    self.allocated_strs.deinit(self.allocator);
    self.environment.deinit();
}

pub fn interpret(self: *Interpreter, statements: []const Statement) !void {
    for (statements) |statement|
        try self.execute(statement);
}

pub fn execute(self: *Interpreter, statement: Statement) !void {
    switch (statement) {
        .expression => |e| _ = try self.evaluate(e),
        .print => |p| try self.stdout.print("{f}", .{try self.evaluate(p)}),
        .variable => |v| {
            const variable_value: ?Any = if (v.value) |val| try self.evaluate(val) else null;
            try self.environment.define(v.name, variable_value);
        },
    }
}

pub fn evaluate(self: *Interpreter, expression: Expression) !Any {
    switch (expression) {
        .binary => |b| {
            const left: Any = try self.evaluate(b.left.*);
            const right: Any = try self.evaluate(b.right.*);
            switch (b.operator.tag) {
                .minus => return .{ .number = left.number - right.number },
                .slash => return .{ .number = left.number / right.number },
                .star => return .{ .number = left.number * right.number },
                .plus => return .{ .number = left.number + right.number },
                .plus_plus => {
                    const str: []u8 = try self.allocStr(left.string.len + right.string.len);
                    var str_writer: std.Io.Writer = .fixed(str);
                    try str_writer.writeAll(left.string);
                    try str_writer.writeAll(right.string);
                    return .{ .string = str };
                },
                .greater => return .{ .bool = left.number > right.number },
                .greater_equal => return .{ .bool = left.number >= right.number },
                .less => return .{ .bool = left.number < right.number },
                .less_equal => return .{ .bool = left.number <= right.number },
                .bang_equal => return .{ .bool = !isEqual(left, right) },
                .equal_equal => return .{ .bool = isEqual(left, right) },
                else => unreachable,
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
            switch (u.operator.tag) {
                .minus => return .{ .number = -right.number },
                .bang => return .{ .bool = !right.bool },
                else => unreachable,
            }
        },
        .variable_name => |n| {
            return (try self.environment.get(n)) orelse .{ .null = {} };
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
