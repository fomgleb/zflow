const Expression = @import("Expression.zig").Expression;

pub const Statement = union(enum) {
    expression: Expression,
    print: Expression,
    variable: struct {
        name: []const u8,
        value: ?Expression,
    },
};
