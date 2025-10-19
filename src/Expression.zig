const Token = @import("Tokenizer.zig").Token;

pub const Expression = union(enum) {
    binary: struct {
        left: *const Expression,
        operator: Token,
        right: *const Expression,
    },
    grouping: struct {
        expression: *const Expression,
    },
    literal: union(enum) {
        bool: bool,
        null,
        string: []const u8,
        number: []const u8,
    },
    unary: struct {
        operator: Token,
        right: *const Expression,
    },
    variable_name: []const u8,
};
