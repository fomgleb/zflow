const std = @import("std");
const Expression = @import("Expression.zig").Expression;
const Token = @import("Tokenizer.zig").Token;
const Statement = @import("Statement.zig").Statement;
const Report = @import("Report.zig");
const Loc = @import("Loc.zig");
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
        const stmt: Statement = self.topLevelDecl() catch |err| switch (err) {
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

/// Produces statement: intervalTaskDecl| funcDecl | declaration.
fn topLevelDecl(self: *Parser) Error!Statement {
    return try switch (self.tokens[self.index].tag) {
        .keyword_task => self.intervalTaskDecl(),
        .keyword_fn => self.funcDecl(),
        else => self.declaration(),
    };
}

// TODO: interval event should be a part of standard library.
/// Produces statement: "task" STRING ( "on" "interval" TIMESPAN )? block.
fn intervalTaskDecl(self: *Parser) Error!Statement {
    const task_keyword_start_pos: usize = self.take().loc.start;
    const task_name: Loc = blk: switch (self.take().tag) {
        .string_literal => break :blk self.peekPrev().loc,
        else => return self.expectedFound("'string'", self.peekPrev().loc),
    };
    const interval_opt: ?Expression = blk: switch (self.peek().tag) {
        .keyword_on => {
            self.index += 1; // Skip `on` keyword.
            if (self.take().tag != .keyword_interval) return self.expectedFound("'interval' keyword", self.peekPrev().loc);
            const interval: Expression = try self.expression();
            if (self.peek().tag != .open_brace) return self.expectedFound("'{{'", self.peek().loc);
            break :blk interval;
        },
        .open_brace => break :blk null,
        else => return self.expectedFound("'{{' or 'on'", self.peek().loc),
    };
    const blk: Statement = try self.block();
    return .{
        .loc = .{ .start = task_keyword_start_pos, .end = blk.loc.end },
        .kind = .{ .interval_task = .{ .name = task_name, .interval = interval_opt, .block = blk.kind.block } },
    };
}

/// Produces statement: variableDeclaration| statement.
fn declaration(self: *Parser) Error!Statement {
    return try switch (self.tokens[self.index].tag) {
        .keyword_var => self.variableDeclaration(),
        else => self.statement(),
    };
}

/// Returns a statement: "var" IDENTIFIER ( "=" expression )? ";".
fn variableDeclaration(self: *Parser) Error!Statement {
    const var_keyword_start_pos: usize = self.take().loc.start;

    const variable_name: []const u8 = switch (self.take().tag) {
        .identifier => self.source[self.peekPrev().loc.start..self.peekPrev().loc.end],
        else => return self.expectedFound("identifier", self.peekPrev().loc),
    };

    const variable_value: ?Expression = blk: {
        if (self.tokens[self.index].tag == .equal) {
            self.index += 1;
            break :blk try self.expression();
        } else break :blk null;
    };

    if (self.take().tag != .semicolon)
        return self.expectedFound("';' after variable declaration", self.peekPrev().loc);

    return .{
        .loc = .{ .start = var_keyword_start_pos, .end = self.peekPrev().loc.end },
        .kind = .{ .variable = .{
            .name = variable_name,
            .value = variable_value,
        } },
    };
}

/// Produces statement: "func" IDENTIFIER "(" parameters? ")" block.
fn funcDecl(self: *Parser) Error!Statement {
    std.debug.assert(self.peek().tag == .keyword_fn);
    const func_keyword_start_pos: usize = self.take().loc.start;
    const fn_name: Loc = switch (self.take().tag) {
        .identifier => self.peekPrev().loc,
        else => return self.expectedFound("function name", self.peekPrev().loc),
    };
    if (self.take().tag != .left_paren) return self.expectedFound("'(' after function name", self.peekPrev().loc);
    const params: []const Loc = blk: switch (self.peek().tag) {
        .right_paren => {
            self.index += 1; // Skip '{'.
            break :blk &.{};
        },
        else => try self.parameters(),
    };
    if (self.peek().tag != .open_brace) return self.expected(
        "'{{' after function prototype",
        .{},
        .{ .start = self.peekPrev().loc.end, .end = self.peekPrev().loc.end + 1 },
    );
    const body: Statement = try self.block();
    return .{
        .loc = .{ .start = func_keyword_start_pos, .end = body.loc.end },
        .kind = .{ .funcDecl = .{ .name = fn_name, .params = params, .body = body.kind.block } },
    };
}

/// Produces names: IDENTIFIER ( "," IDENTIFIER )*.
fn parameters(self: *Parser) Error![]const Loc {
    var params: std.ArrayList(Loc) = .empty;
    while (true) {
        if (params.items.len >= 256) {
            try self.printParseErr(self.peekPrev().loc, "can't have more than 256 arguments", .{});
            break;
        }
        if (self.peek().tag != .identifier) return self.expectedFound("parameter name", self.peek().loc);
        try params.append(self.arena_allocator, self.take().loc);
        switch (self.take().tag) {
            .comma => continue,
            .right_paren => break,
            else => return self.expectedFound("',' or ')'", self.peekPrev().loc),
        }
    }
    return params.items;
}

/// Produces statement:
/// printStatement | ifStatement | whileStatement | forStatement | terminalStatement | returnStmt | block | expressionStatement.
fn statement(self: *Parser) Error!Statement {
    switch (self.peek().tag) {
        .keyword_print => return try self.printStatement(),
        .keyword_if => return try self.ifStatement(),
        .keyword_while => return try self.whileStatement(),
        .keyword_for => return try self.forStatement(),
        .keyword_terminal => return try self.terminalStatement(),
        .keyword_return => return try self.returnStmt(),
        .open_brace => return try self.block(),
        else => return self.expressionStatement(),
    }
}

/// Returns a statement: expression ";".
fn printStatement(self: *Parser) Error!Statement {
    const print_keyword_start_pos: usize = self.take().loc.start;
    const print_input: Expression = try self.expression();
    if (self.take().tag != .semicolon)
        return self.expectedFound("';' after expression", self.peekPrev().loc);
    return .{
        .loc = .{ .start = print_keyword_start_pos, .end = self.peekPrev().loc.end },
        .kind = .{ .print = print_input },
    };
}

/// Produces statement: "if" expression statement ( "else" statement )?.
fn ifStatement(self: *Parser) Error!Statement {
    const if_keyword_start: usize = self.take().loc.start;
    const condition: Expression = try self.expression();
    const true_branch: Statement = try self.statement();
    const false_branch: ?Statement = blk: switch (self.peek().tag) {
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
        .loc = .{ .start = if_keyword_start, .end = if (false_branch) |b| b.loc.end else true_branch.loc.end },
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

/// Produces statement:
/// "for" "(" (variableDeclaration | expressionStatement | ";") expression? ";" expression? ")" statement.
fn forStatement(self: *Parser) Error!Statement {
    const for_keyword_start_pos: usize = self.take().loc.start;
    if (self.take().tag != .left_paren)
        return self.expectedFound("'('", self.peekPrev().loc);
    const initializer: ?Statement = blk: switch (self.peek().tag) {
        .semicolon => {
            self.index += 1;
            break :blk null;
        },
        .keyword_var => try self.variableDeclaration(),
        else => try self.expressionStatement(),
    };
    const condition_start_pos: usize = self.peek().loc.start;
    var condition: ?Expression = blk: switch (self.peek().tag) {
        .semicolon => break :blk null,
        else => try self.expression(),
    };
    self.index += 1; // Skip ';' after condition.
    const increment: ?Expression = blk: switch (self.peek().tag) {
        .semicolon => break :blk null,
        else => try self.expression(),
    };
    if (self.take().tag != .right_paren)
        return self.expectedFound("')'", self.peekPrev().loc);
    var body: Statement = try self.statement();

    if (increment) |inc| {
        var body_and_increment: std.ArrayList(Statement) = try .initCapacity(self.arena_allocator, 2);
        body_and_increment.appendAssumeCapacity(body);
        body_and_increment.appendAssumeCapacity(.{ .loc = inc.loc, .kind = .{ .expression = inc } });
        body.kind = .{ .block = body_and_increment.items };
    }

    if (condition == null)
        condition = .{
            .loc = .{ .start = condition_start_pos, .end = condition_start_pos + 1 },
            .kind = .{ .literal = .{ .bool = true } },
        };
    const body_ptr: *Statement = try self.arena_allocator.create(Statement);
    body_ptr.* = body;
    body.kind = .{ .while_loop = .{ .condition = condition.?, .body = body_ptr } };

    if (initializer) |ini| {
        var initializer_and_body: std.ArrayList(Statement) = try .initCapacity(self.arena_allocator, 2);
        initializer_and_body.appendAssumeCapacity(ini);
        initializer_and_body.appendAssumeCapacity(body);
        body.kind = .{ .block = initializer_and_body.items };
    }

    return .{
        .loc = .{ .start = for_keyword_start_pos, .end = body.loc.end },
        .kind = body.kind,
    };
}

/// Produces statement: "terminal" expressionStatement.
fn terminalStatement(self: *Parser) Error!Statement {
    const terminal_keyword_start_pos: usize = self.take().loc.start;
    const command_stmt: Statement = try self.expressionStatement();
    const command_expr: Expression = switch (command_stmt.kind) {
        .expression => |e| e,
        else => return self.expectedFound("expression", command_stmt.loc),
    };
    return .{
        .loc = .{ .start = terminal_keyword_start_pos, .end = command_stmt.loc.end },
        .kind = .{ .terminal = .{ .command = command_expr } },
    };
}

/// Produces statement: "return" expression? ";".
fn returnStmt(self: *Parser) Error!Statement {
    const return_keyword_loc: Loc = self.take().loc;
    const expr: ?Expression = if (self.peek().tag != .semicolon) try self.expression() else null;
    const semicolon_pos: usize = switch (self.take().tag) {
        .semicolon => self.peekPrev().loc.start,
        else => return self.expectedFound("';'", self.peekPrev().loc),
    };
    return .{
        .loc = .{ .start = return_keyword_loc.start, .end = semicolon_pos },
        .kind = .{ .@"return" = .{
            .keyword_loc = return_keyword_loc,
            .value = expr,
        } },
    };
}

/// Returns statement: "{" declaration* "}".
fn block(self: *Parser) Error!Statement {
    self.index += 1; // Skip '{'.
    var statements: std.ArrayList(Statement) = .empty;
    blk: switch (self.tokens[self.index].tag) {
        .close_brace => {
            defer self.index += 1;
            return .{ .loc = self.tokens[self.index].loc, .kind = .{ .block = statements.items } };
        },
        .eof => return self.expectedFound("'}}' after block", self.peek().loc),
        else => {
            try statements.append(self.arena_allocator, try self.declaration());
            continue :blk self.tokens[self.index].tag;
        },
    }
}

/// Returns a statement: expression ";".
fn expressionStatement(self: *Parser) Error!Statement {
    const expr: Expression = try self.expression();
    if (self.take().tag != .semicolon)
        return self.expectedFound("';' after expression", self.peekPrev().loc);
    return .{
        .loc = .{ .start = expr.loc.start, .end = self.peekPrev().loc.end },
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

/// Returns expression: ( "!" | "-" ) unary | call.
fn unary(self: *Parser) Error!Expression {
    switch (self.tokens[self.index].tag) {
        .bang, .minus => {
            const operator_start_pos: usize = self.take().loc.start;
            const operator: Expression.Kind.Unary.Operator = switch (self.peekPrev().tag) {
                .bang => .logical_not,
                .minus => .negation,
                else => return self.parseError(self.peekPrev().loc, "unknown unary operator", .{}),
            };

            const right: Expression = try self.unary();
            const right_ptr: *Expression = try self.arena_allocator.create(Expression);
            right_ptr.* = right;

            return .{
                .loc = .{ .start = operator_start_pos, .end = right.loc.end },
                .kind = .{ .unary = .{ .operator = operator, .right = right_ptr } },
            };
        },
        else => {},
    }

    return self.call();
}

/// Produces expression: primary ( "(" arguments? ")" )*.
fn call(self: *Parser) Error!Expression {
    var expr: Expression = try self.primary();
    blk: switch (self.peek().tag) {
        .left_paren => {
            self.index += 1; // Skip '('.
            var args: std.ArrayList(Expression) = .empty;
            if (self.peek().tag == .right_paren) {
                self.index += 1; // Skip ')'.
            } else {
                args = try self.arguments();
            }

            const expr_ptr: *Expression = try self.arena_allocator.create(Expression);
            expr_ptr.* = expr;

            expr = .{
                .loc = .{ .start = expr.loc.start, .end = self.peekPrev().loc.end },
                .kind = .{ .fn_call = .{ .callee = expr_ptr, .args = args.items } },
            };

            continue :blk self.peek().tag;
        },
        else => {},
    }
    return expr;
}

/// Produces expressions: expression ( "," expression )*.
fn arguments(self: *Parser) Error!std.ArrayList(Expression) {
    var args: std.ArrayList(Expression) = .empty;
    while (true) {
        if (args.items.len >= 256) {
            try self.printParseErr(self.peekPrev().loc, "can't have more than 256 arguments", .{});
            break;
        }
        try args.append(self.arena_allocator, try self.expression());
        switch (self.take().tag) {
            .comma => continue,
            .right_paren => break,
            else => return self.expectedFound("',' or ')'", self.peekPrev().loc),
        }
    }
    return args;
}

/// Returns expression:
/// NUMBER | STRING | TIMESPAN | "true" | "false" | "null" | "(" expression ")" | IDENTIFIER.
fn primary(self: *Parser) Error!Expression {
    return switch (self.peek().tag) {
        .false, .true => |b| .{ .loc = self.take().loc, .kind = .{ .literal = .{ .bool = b == .true } } },
        .null => .{ .loc = self.take().loc, .kind = .{ .literal = .null } },
        .number_literal => {
            const loc: Loc = self.take().loc;
            const number: f64 = std.fmt.parseFloat(f64, self.source[loc.start..loc.end]) catch unreachable;
            return .{ .loc = loc, .kind = .{ .literal = .{ .number = number } } };
        },
        .string_literal => {
            const loc: Loc = self.take().loc;
            return .{ .loc = loc, .kind = .{ .literal = .{ .string = self.source[loc.start + 1 .. loc.end - 1] } } };
        },
        .timespan_literal => {
            const loc: Loc = self.take().loc;
            return .{ .loc = loc, .kind = .{ .literal = .{ .timespan = parseTimespanLiteral(self.source[loc.start..loc.end]) } } };
        },
        .left_paren => {
            const left_paren_start_pos: usize = self.take().loc.start;
            const expr: Expression = try self.expression();
            if (self.take().tag != .right_paren)
                return self.expectedFound("')' after expression", self.peekPrev().loc);
            const expr_ptr: *Expression = try self.arena_allocator.create(Expression);
            expr_ptr.* = expr;
            return .{
                .loc = .{ .start = left_paren_start_pos, .end = self.peekPrev().loc.end },
                .kind = .{ .grouping = expr_ptr },
            };
        },
        .identifier => {
            const loc: Loc = self.take().loc;
            return .{ .loc = loc, .kind = .{ .variable_name = loc } };
        },
        else => return self.expectedFound("expression", self.peek().loc),
    };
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

fn peek(self: Parser) Token {
    return self.tokens[self.index];
}

fn peekPrev(self: Parser) Token {
    return self.tokens[self.index - 1];
}

fn expectedFound(self: *Parser, comptime msg: []const u8, loc: Loc) error{ ParseError, StderrWriteFailed } {
    const found: []const u8 = if (loc.start == self.source.len) "End Of File" else self.source[loc.start..loc.end];
    return self.expected(msg ++ ", found '{s}'", .{found}, loc);
}

fn expected(self: *Parser, comptime msg: []const u8, args: anytype, loc: Loc) error{ ParseError, StderrWriteFailed } {
    return self.parseError(loc, "expected " ++ msg, args);
}

fn parseError(self: *Parser, loc: Loc, comptime fmt: []const u8, args: anytype) error{ ParseError, StderrWriteFailed } {
    try self.printParseErr(loc, fmt, args);
    self.had_error = true;
    return error.ParseError;
}

fn printParseErr(self: *Parser, loc: Loc, comptime fmt: []const u8, args: anytype) error{StderrWriteFailed}!void {
    try self.report.err(loc, "parse error: " ++ fmt, args);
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
