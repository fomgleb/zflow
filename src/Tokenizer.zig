const std = @import("std");
const Report = @import("Report.zig");
const Tokenizer = @This();

source: [:0]const u8,
index: usize = 0,
report: *Report,
was_invalid_token: bool = false,

const keywords: std.StaticStringMap(Token.Tag) = .initComptime(.{
    .{ "task", .keyword_task },
    .{ "on", .keyword_on },
    .{ "interval", .keyword_interval },
    .{ "print", .keyword_print },
    .{ "var", .keyword_var },
    .{ "if", .keyword_if },
    .{ "else", .keyword_else },
    .{ "and", .keyword_and },
    .{ "or", .keyword_or },
    .{ "while", .keyword_while },
    .{ "for", .keyword_for },
    .{ "terminal", .keyword_terminal },
    .{ "false", .false },
    .{ "true", .true },
    .{ "null", .null },
});

const State = enum {
    start,
    identifier,
    slash,
    comment,
    string_literal,
    integer_literal,
    float_literal,
    timespan_literal,
    bang,
    equal,
    less,
    greater,
    plus,
    invalid,
};

pub const Token = struct {
    tag: Tag,
    loc: Loc,

    pub const Tag = enum {
        left_paren,
        right_paren,
        open_brace,
        close_brace,
        comma,
        dot,
        minus,
        plus,
        plus_plus,
        semicolon,
        star,
        bang,
        bang_equal,
        equal,
        equal_equal,
        less,
        less_equal,
        greater,
        greater_equal,
        slash,

        // Literals.
        identifier,
        string_literal,
        number_literal,
        timespan_literal,
        false,
        true,
        null,

        // Keywords.
        keyword_task,
        keyword_on,
        keyword_interval,
        keyword_print,
        keyword_var,
        keyword_if,
        keyword_else,
        keyword_and,
        keyword_or,
        keyword_while,
        keyword_for,
        keyword_terminal,

        invalid,
        eof,
    };

    pub const Loc = struct {
        start: usize,
        end: usize,

        pub fn init(start: usize, end: usize) Loc {
            return .{ .start = start, .end = end };
        }
    };
};

pub fn init(source: [:0]const u8, report: *Report) Tokenizer {
    return .{ .source = source, .report = report };
}

/// Free returned slice with `allocator`.
pub fn getTokens(self: *Tokenizer, allocator: std.mem.Allocator) error{ StderrWriteFailed, OutOfMemory }![]const Token {
    var tokens: std.ArrayList(Token) = .empty;
    while (true) {
        const token: Token = try self.next();
        try tokens.append(allocator, token);
        if (token.tag == .eof) break;
    }
    return tokens.toOwnedSlice(allocator);
}

fn next(self: *Tokenizer) error{StderrWriteFailed}!Token {
    var result: Token = undefined;

    state: switch (State.start) {
        .start => {
            result.loc.start = self.index;

            switch (self.source[self.index]) {
                '(' => {
                    result.tag = .left_paren;
                    self.index += 1;
                },
                ')' => {
                    result.tag = .right_paren;
                    self.index += 1;
                },
                '{' => {
                    result.tag = .open_brace;
                    self.index += 1;
                },
                '}' => {
                    result.tag = .close_brace;
                    self.index += 1;
                },
                ',' => {
                    result.tag = .comma;
                    self.index += 1;
                },
                '.' => {
                    result.tag = .dot;
                    self.index += 1;
                },
                '-' => {
                    result.tag = .minus;
                    self.index += 1;
                },
                '+' => continue :state .plus,
                ';' => {
                    result.tag = .semicolon;
                    self.index += 1;
                },
                '*' => {
                    result.tag = .star;
                    self.index += 1;
                },
                '!' => continue :state .bang,
                '=' => continue :state .equal,
                '<' => continue :state .less,
                '>' => continue :state .greater,
                '/' => continue :state .slash,
                'a'...'z', 'A'...'Z', '_' => continue :state .identifier,
                '"' => continue :state .string_literal,
                '0'...'9' => continue :state .integer_literal,
                ' ', '\n', '\r', '\t' => {
                    self.index += 1;
                    continue :state .start;
                },
                0 => {
                    self.index += 1;
                    result.tag = .eof;
                },
                else => continue :state .invalid,
            }
        },
        .identifier => {
            switch (self.source[self.index]) {
                'a'...'z', 'A'...'Z', '0'...'9', '_' => {
                    self.index += 1;
                    continue :state .identifier;
                },
                else => {
                    const keyword_name: []const u8 = self.source[result.loc.start..self.index];
                    if (keywords.get(keyword_name)) |keyword|
                        result.tag = keyword
                    else
                        result.tag = .identifier;
                },
            }
        },
        .slash => {
            self.index += 1;
            switch (self.source[self.index]) {
                '/' => continue :state .comment,
                0 => continue :state .start,
                else => result.tag = .slash,
            }
        },
        .comment => {
            self.index += 1;
            switch (self.source[self.index]) {
                '\n', 0 => continue :state .start,
                else => continue :state .comment,
            }
        },
        .string_literal => {
            self.index += 1;
            switch (self.source[self.index]) {
                '"' => {
                    result.tag = .string_literal;
                    self.index += 1;
                },
                '\n', 0 => continue :state .invalid,
                else => continue :state .string_literal,
            }
        },
        .integer_literal => {
            self.index += 1;
            switch (self.source[self.index]) {
                '0'...'9' => continue :state .integer_literal,
                '.' => continue :state .float_literal,
                'd', 'h', 's', 'm', 'u', 'n' => continue :state .timespan_literal,
                ' ', '\t', '\r', '\n', ')', '*', '/', '-', '+', '=', ';', ',', 0 => result.tag = .number_literal,
                else => continue :state .invalid,
            }
        },
        .float_literal => {
            self.index += 1;
            switch (self.source[self.index]) {
                '0'...'9' => continue :state .float_literal,
                ' ', '\t', '\r', '\n', ')', '*', '/', '-', '+', '=', ';', ',', 0 => result.tag = .number_literal,
                else => continue :state .invalid,
            }
        },
        .timespan_literal => switch (self.source[self.index]) {
            'd', 'h', 's' => switch (self.take()) {
                'a'...'z', 'A'...'Z', '1'...'9', '_' => {
                    try self.expected("end of timespan literal");
                    continue :state .invalid;
                },
                else => result.tag = .timespan_literal,
            },
            'm' => switch (self.take()) {
                's' => continue :state .timespan_literal,
                'a'...'r', 't'...'z', 'A'...'Z', '0'...'9', '_' => {
                    try self.expected("'s' or end of timespan literal");
                    continue :state .invalid;
                },
                else => result.tag = .timespan_literal,
            },
            'u', 'n' => switch (self.take()) {
                's' => continue :state .timespan_literal,
                else => {
                    try self.expected("'s'");
                    continue :state .invalid;
                },
            },
            else => {},
        },
        .bang => {
            self.index += 1;
            switch (self.source[self.index]) {
                '=' => {
                    result.tag = .bang_equal;
                    self.index += 1;
                },
                else => result.tag = .bang,
            }
        },
        .equal => {
            self.index += 1;
            switch (self.source[self.index]) {
                '=' => {
                    result.tag = .equal_equal;
                    self.index += 1;
                },
                else => result.tag = .equal,
            }
        },
        .less => {
            self.index += 1;
            switch (self.source[self.index]) {
                '=' => {
                    result.tag = .less_equal;
                    self.index += 1;
                },
                else => result.tag = .less,
            }
        },
        .greater => {
            self.index += 1;
            switch (self.source[self.index]) {
                '=' => {
                    result.tag = .greater_equal;
                    self.index += 1;
                },
                else => result.tag = .greater,
            }
        },
        .plus => {
            self.index += 1;
            switch (self.source[self.index]) {
                '+' => {
                    result.tag = .plus_plus;
                    self.index += 1;
                },
                else => result.tag = .plus,
            }
        },
        .invalid => {
            self.index += 1;
            switch (self.source[self.index]) {
                ' ', '\t', '\r', '\n', 0 => {
                    self.was_invalid_token = true;
                    result.tag = .invalid;
                },
                else => continue :state .invalid,
            }
        },
    }

    result.loc.end = self.index;

    if (result.tag == .invalid)
        try self.report.err(result.loc, "tokenize error: unexpected token: '{s}'", .{self.source[result.loc.start..result.loc.end]});

    return result;
}

fn take(self: *Tokenizer) u8 {
    self.index += 1;
    return self.source[self.index];
}

fn expected(self: *Tokenizer, msg: []const u8) error{StderrWriteFailed}!void {
    const found: []const u8 = if (self.index == self.source.len) "End Of File" else @ptrCast(&self.source[self.index]);
    return self.report.err(.init(self.index, self.index + 1), "tokenize error: expected {s}, found '{s}'", .{ msg, found });
}
