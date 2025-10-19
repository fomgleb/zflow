const Token = @import("Tokenizer.zig").Token;

pub const Expression = union(enum) {
    binary: Binary,
    grouping: struct {
        expression: *const Expression,
    },
    literal: union(enum) {
        bool: bool,
        null,
        string: []const u8,
        number: []const u8,
    },
    unary: Unary,
    variable_name: []const u8,

    pub const Binary = struct {
        left: *const Expression,
        operator: Operator,
        right: *const Expression,

        pub const Operator = enum {
            not_equal,
            equal,
            greater,
            greater_or_equal,
            less,
            less_or_equal,
            minus,
            plus,
            concat_strings,
            divide,
            multiply,

            pub fn toTokenTag(self: Operator) Token.Tag {
                return switch (self) {
                    .not_equal => .bang_equal,
                    .equal => .equal_equal,
                    .greater => .greater,
                    .greater_or_equal => .greater_equal,
                    .less => .less,
                    .less_or_equal => .less_equal,
                    .minus => .minus,
                    .plus => .plus,
                    .concat_strings => .plus_plus,
                    .divide => .slash,
                    .multiply => .star,
                };
            }
        };
    };

    pub const Unary = struct {
        operator: Operator,
        right: *const Expression,

        pub const Operator = enum {
            negation,
            logical_not,
        };
    };
};
