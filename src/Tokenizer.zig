const std = @import("std");
const Tokenizer = @This();

buffer: []const u8,
index: usize = 0,

const keywords = std.StaticStringMap(Tag).initComptime(.{
    .{ "task", .keyword_task },
    .{ "on", .keyword_on },
    .{ "interval", .keyword_interval },
    .{ "print", .keyword_print },
});

pub const Tag = enum {
    keyword_task,
    keyword_on,
    keyword_interval,
    keyword_print,

    string_literal,
    open_brace,
    close_brace,
    semicolon,
    eof,
    invalid,
};

pub const Token = struct {
    tag: Tag,
    loc: Loc,

    const Loc = struct {
        start: usize,
        end: usize,

        pub fn init(start: usize, end: usize) Loc {
            return .{ .start = start, .end = end };
        }
    };
};

const TokenizerState = enum {
    start,
    keyword,
    slash,
    comment,
    string_literal,
    invalid,
};

pub fn init(buffer: []const u8) Tokenizer {
    return .{ .buffer = buffer };
}

pub fn next(self: *Tokenizer) Token {
    var result: Token = .{
        .tag = undefined,
        .loc = .{
            .start = self.index,
            .end = undefined,
        },
    };

    state: switch (TokenizerState.start) {
        .start => {
            if (self.index == self.buffer.len) {
                result.loc.start = self.index;
                self.index += 1;
                result.tag = .eof;
                break :state;
            }

            switch (self.buffer[self.index]) {
                'a'...'z' => {
                    result.loc.start = self.index;
                    continue :state .keyword;
                },
                '/' => continue :state .slash,
                ' ', '\n' => {
                    self.index += 1;
                    result.loc.start = self.index;
                    continue :state .start;
                },
                '"' => {
                    result.tag = .string_literal;
                    continue :state .string_literal;
                },
                '{' => {
                    result.tag = .open_brace;
                    self.index += 1;
                },
                '}' => {
                    result.tag = .close_brace;
                    self.index += 1;
                },
                ';' => {
                    result.tag = .semicolon;
                    self.index += 1;
                },
                else => {
                    self.index += 1;
                    continue :state .invalid;
                },
            }
        },
        .keyword => {
            switch (self.buffer[self.index]) {
                'a'...'z' => {
                    self.index += 1;
                    continue :state .keyword;
                },
                else => {
                    const keyword_name: []const u8 = self.buffer[result.loc.start..self.index];
                    const keyword: Tag = keywords.get(keyword_name) orelse continue :state .invalid;
                    result.tag = keyword;
                },
            }
        },
        .slash => {
            self.index += 1;
            switch (self.buffer[self.index]) {
                '/' => continue :state .comment,
                else => {
                    self.index += 1;
                    continue :state .invalid;
                },
            }
        },
        .comment => {
            self.index += 1;
            switch (self.buffer[self.index]) {
                '\n' => continue :state .start,
                else => continue :state .comment,
            }
        },
        .string_literal => {
            self.index += 1;
            switch (self.buffer[self.index]) {
                '"' => self.index += 1,
                '\n' => continue :state .invalid,
                else => continue :state .string_literal,
            }
        },
        .invalid => {
            result.tag = .invalid;
        },
    }

    result.loc.end = self.index;
    return result;
}
