const std = @import("std");
const Expression = @import("Expression.zig").Expression;

pub fn ast(stdout: *std.Io.Writer, source: []const u8, expression: Expression) !void {
    try recursiveAst(stdout, source, expression);
    try stdout.print("\n", .{});
    try stdout.flush();
}

pub fn recursiveAst(stdout: *std.Io.Writer, source: []const u8, expression: Expression) !void {
    try switch (expression) {
        .binary => |e| parenthesize(stdout, source, source[e.operator.loc.start..e.operator.loc.end], &.{ e.left, e.right }),
        .grouping => |g| parenthesize(stdout, source, "group", &.{g.expression}),
        .literal => |l| switch (l) {
            .bool => |b| stdout.writeAll(if (b) "true" else "false"),
            .null => stdout.writeAll("null"),
            .string, .number => |s| stdout.writeAll(s),
        },
        .unary => |u| parenthesize(stdout, source, source[u.operator.loc.start..u.operator.loc.end], &.{u.right}),
    };
}

fn parenthesize(stdout: *std.Io.Writer, source: []const u8, name: []const u8, expressions: []const *const Expression) error{WriteFailed}!void {
    try stdout.print("({s}", .{name});
    for (expressions) |expression| {
        try stdout.print(" ", .{});
        try recursiveAst(stdout, source, expression.*);
    }
    try stdout.print(")", .{});
}
