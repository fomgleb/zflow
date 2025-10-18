const Expression = @import("Expression.zig").Expression;

pub const Statement = union(enum) {
    expression: Expression,
    print: Expression,
};
