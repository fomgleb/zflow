const std = @import("std");
const Expression = @import("Expression.zig").Expression;
const Loc = @import("Loc.zig");

pub const Statement = struct {
    loc: Loc,
    kind: union(enum) {
        expression: Expression,
        print: Expression,
        variable: struct {
            name: []const u8,
            value: ?Expression,
        },
        block: std.ArrayList(Statement),
        if_else: struct {
            condition: Expression,
            true_branch: *const Statement,
            false_branch: ?*const Statement,
        },
        interval_task: struct {
            name: Loc,
            interval: ?Expression,
            block: []const Statement,
        },
        while_loop: struct {
            condition: Expression,
            body: *const Statement,
        },
        terminal: struct {
            command: Expression,
        },
        funcDecl: struct {
            name: Loc,
            params: []const Loc,
            body: []const Statement,
        },
        @"return": struct {
            keyword_loc: Loc,
            value: ?Expression,
        },
    },
};
