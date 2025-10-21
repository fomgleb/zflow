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
arena_state: std.heap.ArenaAllocator,
report: *Report,
had_error: bool = false,

const Error = error{ ParseError, StderrWriteFailed, OutOfMemory };

pub fn init(allocator: std.mem.Allocator, source: [:0]const u8, tokens: []const Token, report: *Report) Parser {
    return .{
        .source = source,
        .tokens = tokens,
        .arena_state = .init(allocator),
        .report = report,
    };
}

pub fn deinit(self: *Parser) void {
    self.arena_state.deinit();
}

/// Returns a slice of statements which is freed in Parser.deinit().
pub fn parse(self: *Parser) error{ StderrWriteFailed, OutOfMemory }![]const Statement {
    const allocator: std.mem.Allocator = self.arena_state.allocator();
    var statements: std.ArrayList(Statement) = .empty;
    while (self.index != self.tokens.len and self.tokens[self.index].tag != .eof) {
        const stmt: Statement = self.declaration() catch |err| switch (err) {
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

        try statements.append(allocator, stmt);
    }
    return statements.items;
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

/// Returns a statement: printStatement | ifStatement | block | expressionStatement.
fn statement(self: *Parser) Error!Statement {
    switch (self.tokens[self.index].tag) {
        .keyword_print => return try self.printStatement(),
        .keyword_if => return try self.ifStatement(),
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

    const allocator: std.mem.Allocator = self.arena_state.allocator();

    const true_branch_ptr: *Statement = try allocator.create(Statement);
    true_branch_ptr.* = true_branch;

    const false_branch_ptr: ?*Statement = if (false_branch != null) try allocator.create(Statement) else null;
    if (false_branch_ptr) |p| p.* = false_branch.?;

    return .{
        .loc = .{ .start = loc_start, .end = if (false_branch) |b| b.loc.end else true_branch.loc.end },
        .kind = .{ .if_else = .{ .condition = condition, .true_branch = true_branch_ptr, .false_branch = false_branch_ptr } },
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
            try statements.append(self.arena_state.allocator(), try self.declaration());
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
        const allocator: std.mem.Allocator = self.arena_state.allocator();
        const value_ptr: *Expression = try allocator.create(Expression);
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
    const allocator: std.mem.Allocator = self.arena_state.allocator();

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
            const right_ptr: *Expression = try allocator.create(Expression);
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
/// NUMBER | STRING | "true" | "false" | "null" | "(" expression ")" | IDENTIFIER.
fn primary(self: *Parser) Error!Expression {
    const allocator: std.mem.Allocator = self.arena_state.allocator();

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
        .left_paren => {
            const start_pos: usize = self.tokens[self.index].loc.start;
            self.index += 1;
            const expr: Expression = try self.expression();
            if (self.tokens[self.index].tag != .right_paren)
                return self.expected("')' after expression");
            const end_pos: usize = self.tokens[self.index].loc.end;
            self.index += 1;
            const expr_ptr: *Expression = try allocator.create(Expression);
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

    const allocator: std.mem.Allocator = self.arena_state.allocator();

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
        const right_ptr: *Expression = try allocator.create(Expression);
        right_ptr.* = right;

        const left_ptr: *Expression = try allocator.create(Expression);
        left_ptr.* = left;

        left = Expression{
            .loc = undefined,
            .kind = .{ .binary = .{ .left = left_ptr, .operator = operator, .right = right_ptr } },
        };
    }
    left.loc = .{ .start = start_pos, .end = end_pos };

    return left;
}

fn expected(self: *Parser, msg: []const u8) error{ ParseError, StderrWriteFailed } {
    const loc: Token.Loc = self.tokens[self.index].loc;
    const found: []const u8 = if (loc.start == self.source.len) "End Of File" else self.source[loc.start..loc.end];
    return self.parseError(loc, "expected {s}, found '{s}'", .{ msg, found });
}

fn parseError(self: *Parser, loc: Token.Loc, comptime fmt: []const u8, args: anytype) error{ ParseError, StderrWriteFailed } {
    try self.report.parseError(loc, fmt, args);
    self.had_error = true;
    return error.ParseError;
}
