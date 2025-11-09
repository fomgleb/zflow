const std = @import("std");
const Token = @import("Tokenizer.zig").Token;
const Value = @import("Value.zig").Value;
const Loc = @import("Loc.zig");

pub const Expression = struct {
    loc: Loc,
    kind: Kind,

    pub const Kind = union(enum) {
        binary: Binary,
        grouping: *const Expression,
        literal: Value,
        unary: Unary,
        variable_name: Loc,
        assignment: struct {
            name: Loc,
            value: *const Expression,
        },
        call: struct {
            callee: *const Expression,
            args: std.ArrayList(Expression),
        },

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
                logic_and,
                logic_or,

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
                        .logic_and => .keyword_and,
                        .logic_or => .keyword_or,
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
};
