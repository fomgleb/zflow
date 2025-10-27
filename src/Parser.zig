const std = @import("std");
const Expression = @import("Expression.zig").Expression;
const Token = @import("Tokenizer.zig").Token;
const Statement = @import("Statement.zig").Statement;
const Report = @import("Report.zig");
const Parser = @This();

source: [:0]const u8,
/// Last token tag is .eof.
tokens: []const Token,
index: usize = 0,
arena_allocator: std.mem.Allocator,
report: *Report,
had_error: bool = false,

const Error = error{ ParseError, StderrWriteFailed, OutOfMemory };

pub fn init(arena_allocator: std.mem.Allocator, source: [:0]const u8, tokens: []const Token, report: *Report) Parser {
    return .{
        .source = source,
        .tokens = tokens,
        .arena_allocator = arena_allocator,
        .report = report,
    };
}

/// Returns a slice of statements which is freed in Parser.deinit().
pub fn parseLeaky(self: *Parser) error{ StderrWriteFailed, OutOfMemory }![]const Statement {
    var statements: std.ArrayList(Statement) = .empty;
    while (self.index != self.tokens.len and self.tokens[self.index].tag != .eof) {
        const stmt: Statement = self.onlyTopLevel() catch |err| switch (err) {
            error.ParseError => {
                self.index += 1;
                while (self.index < self.tokens.len) : (self.index += 1)
                    if (self.tokens[self.index].tag == .semicolon) {
                        self.index += 1;
                        break;
                    };
                continue;
            },
            else => |e| return e,
        };

        try statements.append(self.arena_allocator, stmt);
    }
    return statements.items;
}

fn onlyTopLevel(self: *Parser) Error!Statement {
    return try switch (self.tokens[self.index].tag) {
        .keyword_task => self.intervalTaskDeclaration(),
        else => self.declaration(),
    };
}

// TODO: interval event should be a part of standard library.
/// Produces statement: "task" STRING "on" "interval" TIMESPAN block.
fn intervalTaskDeclaration(self: *Parser) Error!Statement {
    const loc_start: usize = self.tokens[self.index].loc.start;
    self.index += 1; // Skip 'task' keyword.
    const task_name: []const u8 = blk: switch (self.tokens[self.index].tag) {
        .string_literal => break :blk self.source[self.tokens[self.index].loc.start..self.tokens[self.index].loc.end],
        else => return self.expected("'string'"),
    };
    self.index += 1; // Skip task name.
    if (self.tokens[self.index].tag != .keyword_on) return self.expected("'on' keyword");
    self.index += 1; // Skip 'on' keyword.
    if (self.tokens[self.index].tag != .keyword_interval) return self.expected("'interval' keyword");
    self.index += 1; // Skip 'interval' keyword.
    const interval: Expression = try self.expression();
    if (self.tokens[self.index].tag != .open_brace) return self.expected("'{'");
    const blk: Statement = try self.block();
    return .{
        .loc = .{ .start = loc_start, .end = blk.loc.end },
        .kind = .{ .interval_task = .{ .name = task_name, .interval = interval, .block = blk.kind.block } },
    };
}

/// Returns a statement: variableDeclaration | statement.
fn declaration(self: *Parser) Error!Statement {
    return try switch (self.tokens[self.index].tag) {
        .keyword_var => self.variableDeclaration(),
        else => self.statement(),
    };
}

/// Returns a statement: "var" IDENTIFIER ( "=" expression )? ";".
fn variableDeclaration(self: *Parser) Error!Statement {
    const start_pos: usize = self.tokens[self.index].loc.start;
    self.index += 1;

    const token: Token = self.tokens[self.index];
    const variable_name: []const u8 = switch (token.tag) {
        .identifier => self.source[token.loc.start..token.loc.end],
        else => return self.expected("identifier"),
    };
    self.index += 1;

    const variable_value: ?Expression = blk: {
        if (self.tokens[self.index].tag == .equal) {
            self.index += 1;
            break :blk try self.expression();
        } else break :blk null;
    };

    if (self.tokens[self.index].tag != .semicolon)
        return self.expected("';' after variable declaration");
    const end_pos: usize = self.tokens[self.index].loc.end;
    self.index += 1;

    return .{
        .loc = .{ .start = start_pos, .end = end_pos },
        .kind = .{ .variable = .{
            .name = variable_name,
            .value = variable_value,
        } },
    };
}

/// Produces statement:
/// printStatement | ifStatement | block | whileStatement | expressionStatement.
fn statement(self: *Parser) Error!Statement {
    switch (self.tokens[self.index].tag) {
        .keyword_print => return try self.printStatement(),
        .keyword_if => return try self.ifStatement(),
        .keyword_while => return try self.whileStatement(),
        .open_brace => return try self.block(),
        else => return self.expressionStatement(),
    }
}

/// Returns a statement: expression ";".
fn printStatement(self: *Parser) Error!Statement {
    const start_pos: usize = self.tokens[self.index].loc.start;
    self.index += 1; // Skip 'print' keyword.
    const print_input: Expression = try self.expression();
    if (self.tokens[self.index].tag != .semicolon)
        return self.expected("';' after expression");
    const end_pos: usize = self.tokens[self.index].loc.end;
    self.index += 1;
    return .{ .loc = .{ .start = start_pos, .end = end_pos }, .kind = .{ .print = print_input } };
}

/// Produces statement: "if" expression statement ( "else" statement )?.
fn ifStatement(self: *Parser) Error!Statement {
    const loc_start: usize = self.tokens[self.index].loc.end;
    self.index += 1; // Skip 'if' keyword.
    const condition: Expression = try self.expression();
    const true_branch: Statement = try self.statement();
    const false_branch: ?Statement = blk: switch (self.tokens[self.index].tag) {
        .keyword_else => {
            self.index += 1; // Skip 'else' keyword.
            break :blk try self.statement();
        },
        else => break :blk null,
    };

    const true_branch_ptr: *Statement = try self.arena_allocator.create(Statement);
    true_branch_ptr.* = true_branch;

    const false_branch_ptr: ?*Statement = if (false_branch != null) try self.arena_allocator.create(Statement) else null;
    if (false_branch_ptr) |p| p.* = false_branch.?;

    return .{
        .loc = .{ .start = loc_start, .end = if (false_branch) |b| b.loc.end else true_branch.loc.end },
        .kind = .{ .if_else = .{ .condition = condition, .true_branch = true_branch_ptr, .false_branch = false_branch_ptr } },
    };
}

/// Produces statement: "while" expression statement.
fn whileStatement(self: *Parser) Error!Statement {
    const loc_start: usize = self.take().loc.start;
    const condition: Expression = try self.expression();
    const stmt: Statement = try self.statement();
    const stmt_ptr: *Statement = try self.arena_allocator.create(Statement);
    stmt_ptr.* = stmt;
    return .{
        .loc = .{ .start = loc_start, .end = stmt.loc.end },
        .kind = .{ .while_loop = .{ .condition = condition, .body = stmt_ptr } },
    };
}

// Returns statement: "{" declaration* "}".
fn block(self: *Parser) Error!Statement {
    self.index += 1; // Skip '{'.
    var statements: std.ArrayList(Statement) = .empty;
    blk: switch (self.tokens[self.index].tag) {
        .close_brace => {
            defer self.index += 1;
            return .{ .loc = self.tokens[self.index].loc, .kind = .{ .block = statements } };
        },
        .eof => return self.expected("'}' after block"),
        else => {
            try statements.append(self.arena_allocator, try self.declaration());
            continue :blk self.tokens[self.index].tag;
        },
    }
}

/// Returns a statement: expression ";".
fn expressionStatement(self: *Parser) Error!Statement {
    const start_pos: usize = self.tokens[self.index].loc.start;
    const expr: Expression = try self.expression();
    if (self.tokens[self.index].tag != .semicolon)
        return self.expected("';' after expression");
    const end_pos: usize = self.tokens[self.index].loc.end;
    self.index += 1;
    return .{
        .loc = .{ .start = start_pos, .end = end_pos },
        .kind = .{ .expression = expr },
    };
}

/// Returns this expression: assignment.
fn expression(self: *Parser) Error!Expression {
    return self.assignment();
}

/// Returns expression: logicOr "=" assignment | logicOr.
fn assignment(self: *Parser) Error!Expression {
    const expr: Expression = try self.logicOr();

    if (self.index < self.tokens.len and self.tokens[self.index].tag == .equal) {
        self.index += 1;
        const value: Expression = try self.assignment();
        const value_ptr: *Expression = try self.arena_allocator.create(Expression);
        value_ptr.* = value;
        switch (expr.kind) {
            .variable_name => |v| return .{
                .loc = .{ .start = expr.loc.start, .end = value.loc.end },
                .kind = .{ .assignment = .{ .name = v, .value = value_ptr } },
            },
            else => return self.parseError(expr.loc, "invalid assignment target", .{}),
        }
    }

    return expr;
}

/// Produces expression: logicAnd ("or" logicAnd)*.
fn logicOr(self: *Parser) Error!Expression {
    return self.binary(&.{.logic_or}, logicAnd);
}

/// Produces expression: equality ("and" equality)*.
fn logicAnd(self: *Parser) Error!Expression {
    return self.binary(&.{.logic_and}, equality);
}

/// Returns expression: comparison ( ( "!=" | "==" ) comparison )*.
fn equality(self: *Parser) Error!Expression {
    return self.binary(&.{ .not_equal, .equal }, comparison);
}

/// Returns expression: term ( ( ">" | ">=" | "<" | "<=" ) term )*.
fn comparison(self: *Parser) Error!Expression {
    return self.binary(&.{ .greater, .greater_or_equal, .less, .less_or_equal }, term);
}

/// Returns expression: factor ( ( "-" | "+" | "++" ) factor )*.
fn term(self: *Parser) Error!Expression {
    return self.binary(&.{ .minus, .plus, .concat_strings }, factor);
}

/// Returns expression: unary ( ( "/" | "*" ) unary )*.
fn factor(self: *Parser) Error!Expression {
    return self.binary(&.{ .divide, .multiply }, unary);
}

/// Returns expression: ( "!" | "-" ) unary | primary.
fn unary(self: *Parser) Error!Expression {
    switch (self.tokens[self.index].tag) {
        .bang, .minus => {
            const token: Token = self.tokens[self.index];
            const operator: Expression.Kind.Unary.Operator = switch (token.tag) {
                .bang => .logical_not,
                .minus => .negation,
                else => return self.parseError(self.tokens[self.index].loc, "unknown unary operator", .{}),
            };
            self.index += 1;

            const right: Expression = try self.unary();
            const right_ptr: *Expression = try self.arena_allocator.create(Expression);
            right_ptr.* = right;

            return .{
                .loc = token.loc,
                .kind = .{ .unary = .{ .operator = operator, .right = right_ptr } },
            };
        },
        else => {},
    }

    return self.primary();
}

/// Returns expression:
/// NUMBER | STRING | TIMESPAN | "true" | "false" | "null" | "(" expression ")" | IDENTIFIER.
fn primary(self: *Parser) Error!Expression {
    switch (self.tokens[self.index].tag) {
        .false, .true => |b| {
            const loc: Token.Loc = self.tokens[self.index].loc;
            self.index += 1;
            return .{ .loc = loc, .kind = .{ .literal = .{ .bool = b == .true } } };
        },
        .null => {
            const loc: Token.Loc = self.tokens[self.index].loc;
            self.index += 1;
            return .{ .loc = loc, .kind = .{ .literal = .null } };
        },
        .number_literal => {
            const loc: Token.Loc = self.tokens[self.index].loc;
            self.index += 1;
            const number: f64 = std.fmt.parseFloat(f64, self.source[loc.start..loc.end]) catch unreachable;
            return .{ .loc = loc, .kind = .{ .literal = .{ .number = number } } };
        },
        .string_literal => {
            const loc: Token.Loc = self.tokens[self.index].loc;
            self.index += 1;
            return .{ .loc = loc, .kind = .{ .literal = .{ .string = self.source[loc.start + 1 .. loc.end - 1] } } };
        },
        .timespan_literal => {
            const loc: Token.Loc = self.tokens[self.index].loc;
            self.index += 1;
            return .{ .loc = loc, .kind = .{ .literal = .{ .timespan = parseTimespanLiteral(self.source[loc.start..loc.end]) } } };
        },
        .left_paren => {
            const start_pos: usize = self.tokens[self.index].loc.start;
            self.index += 1;
            const expr: Expression = try self.expression();
            if (self.tokens[self.index].tag != .right_paren)
                return self.expected("')' after expression");
            const end_pos: usize = self.tokens[self.index].loc.end;
            self.index += 1;
            const expr_ptr: *Expression = try self.arena_allocator.create(Expression);
            expr_ptr.* = expr;
            return .{
                .loc = .{ .start = start_pos, .end = end_pos },
                .kind = .{ .grouping = expr_ptr },
            };
        },
        .identifier => {
            const loc: Token.Loc = self.tokens[self.index].loc;
            self.index += 1;
            return .{
                .loc = loc,
                .kind = .{ .variable_name = loc },
            };
        },
        else => return self.expected("expression"),
    }
}

fn binary(
    self: *Parser,
    comptime operators: []const Expression.Kind.Binary.Operator,
    comptime next_precedence: fn (self: *Parser) Error!Expression,
) Error!Expression {
    var left: Expression = try next_precedence(self);

    const start_pos: usize = left.loc.start;
    var end_pos: usize = left.loc.end;

    while (self.index < self.tokens.len) {
        var operator_opt: ?Expression.Kind.Binary.Operator = null;
        inline for (operators) |operator| {
            if (self.tokens[self.index].tag == operator.toTokenTag()) {
                operator_opt = operator;
                break;
            }
        }

        const operator: Expression.Kind.Binary.Operator = if (operator_opt) |o| o else break;
        self.index += 1;

        const right: Expression = try next_precedence(self);
        end_pos = right.loc.end;
        const right_ptr: *Expression = try self.arena_allocator.create(Expression);
        right_ptr.* = right;

        const left_ptr: *Expression = try self.arena_allocator.create(Expression);
        left_ptr.* = left;

        left = Expression{
            .loc = .{ .start = start_pos, .end = end_pos },
            .kind = .{ .binary = .{ .left = left_ptr, .operator = operator, .right = right_ptr } },
        };
    }

    return left;
}

fn parseTimespanLiteral(str: []const u8) u64 {
    const suffix_start_idx: usize = blk: for (str, 0..) |char, i| switch (char) {
        'd', 'h', 'm', 's', 'u', 'n' => break :blk i,
        else => continue,
    } else unreachable;
    const number: u64 = std.fmt.parseUnsigned(u64, str[0..suffix_start_idx], 10) catch unreachable;
    const multiplier: u64 = blk: switch (str[suffix_start_idx]) {
        'd' => break :blk std.time.ns_per_day,
        'h' => break :blk std.time.ns_per_hour,
        'm' => break :blk if (suffix_start_idx + 1 == str.len) std.time.ns_per_min else std.time.ns_per_ms,
        's' => break :blk std.time.ns_per_s,
        'u' => break :blk std.time.ns_per_us,
        'n' => break :blk 1,
        else => unreachable,
    };
    const timespan: u64 = number * multiplier;
    return timespan;
}

fn take(self: *Parser) Token {
    defer self.index += 1;
    return self.tokens[self.index];
}

fn expected(self: *Parser, msg: []const u8) error{ ParseError, StderrWriteFailed } {
    const loc: Token.Loc = self.tokens[self.index].loc;
    const found: []const u8 = if (loc.start == self.source.len) "End Of File" else self.source[loc.start..loc.end];
    return self.parseError(loc, "expected {s}, found '{s}'", .{ msg, found });
}

fn parseError(self: *Parser, loc: Token.Loc, comptime fmt: []const u8, args: anytype) error{ ParseError, StderrWriteFailed } {
    try self.report.err(loc, "parse error: " ++ fmt, args);
    self.had_error = true;
    return error.ParseError;
}

test parseTimespanLiteral {
    try std.testing.expectEqual(1, parseTimespanLiteral("1ns"));
    try std.testing.expectEqual(std.time.ns_per_us, parseTimespanLiteral("1us"));
    try std.testing.expectEqual(std.time.ns_per_ms, parseTimespanLiteral("1ms"));
    try std.testing.expectEqual(std.time.ns_per_s, parseTimespanLiteral("1s"));
    try std.testing.expectEqual(std.time.ns_per_min, parseTimespanLiteral("1m"));
    try std.testing.expectEqual(std.time.ns_per_hour, parseTimespanLiteral("1h"));
    try std.testing.expectEqual(std.time.ns_per_day, parseTimespanLiteral("1d"));

    try std.testing.expectEqual(7895481, parseTimespanLiteral("7895481ns"));
    try std.testing.expectEqual(23458972 * std.time.ns_per_us, parseTimespanLiteral("23458972us"));
    try std.testing.expectEqual(980765 * std.time.ns_per_ms, parseTimespanLiteral("980765ms"));
    try std.testing.expectEqual(978234 * std.time.ns_per_s, parseTimespanLiteral("978234s"));
    try std.testing.expectEqual(98567 * std.time.ns_per_min, parseTimespanLiteral("098567m"));
    try std.testing.expectEqual(908765 * std.time.ns_per_hour, parseTimespanLiteral("908765h"));
    try std.testing.expectEqual(435 * std.time.ns_per_day, parseTimespanLiteral("00435d"));

    try std.testing.expectEqual(0, parseTimespanLiteral("0ns"));
    try std.testing.expectEqual(0, parseTimespanLiteral("0us"));
    try std.testing.expectEqual(0, parseTimespanLiteral("0ms"));
    try std.testing.expectEqual(0, parseTimespanLiteral("0s"));
    try std.testing.expectEqual(0, parseTimespanLiteral("0m"));
    try std.testing.expectEqual(0, parseTimespanLiteral("0h"));
    try std.testing.expectEqual(0, parseTimespanLiteral("0d"));
}
