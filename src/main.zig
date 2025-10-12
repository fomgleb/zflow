const std = @import("std");
const log = std.log;

const Token = enum {
    keyword_task,
    keyword_on,
    keyword_interval,
    keyword_print,

    string_literal,
    open_brace,
    close_brace,
    semicolon,
};

const TokenizerState = enum {
    start,
    keyword,
    slash,
    comment,
    string_literal,

    invalid,
};

const max_keyword_len = 20;

const keywords = std.StaticStringMap(Token).initComptime(.{
    .{ "task", .keyword_task },
    .{ "on", .keyword_on },
    .{ "interval", .keyword_interval },
    .{ "print", .keyword_print },
});

pub fn main() !void {
    var da_state: std.heap.DebugAllocator(.{}) = .init;
    defer if (da_state.deinit() == .leak) @panic("Memory leak detected");
    const allocator: std.mem.Allocator = da_state.allocator();

    var arg_iterator: std.process.ArgIterator = std.process.args();
    _ = arg_iterator.skip(); // Skip the first argument because it's program name.
    const file_path: []const u8 = arg_iterator.next() orelse {
        log.err("Path to zflow script is not provided", .{});
        return; // TODO: Should an error be returned from here?
    };

    const file: std.fs.File = try std.fs.cwd().openFile(file_path, .{ .mode = .read_only });
    var file_buf: [1024]u8 = undefined;
    var file_reader: std.fs.File.Reader = file.reader(&file_buf);

    var tokens: std.ArrayList(Token) = .empty;
    defer tokens.deinit(allocator);

    var keyword_start_idx: usize = undefined;
    var keyword_name_buf: [max_keyword_len]u8 = undefined;
    var keyword_name: std.ArrayList(u8) = .initBuffer(&keyword_name_buf);

    blk: switch (TokenizerState.start) {
        .start => {
            const char: u8 = file_reader.interface.peekByte() catch |err| switch (err) {
                error.EndOfStream => break :blk,
                error.ReadFailed => return err,
            };
            switch (char) {
                'a'...'z' => {
                    keyword_name.clearRetainingCapacity();
                    keyword_start_idx = continue :blk .keyword;
                },
                '/' => continue :blk .slash,
                ' ', '\n' => {
                    file_reader.interface.toss(1);
                    continue :blk .start;
                },
                '"' => continue :blk .string_literal,
                '{' => {
                    file_reader.interface.toss(1);
                    try tokens.append(allocator, .open_brace);
                    continue :blk .start;
                },
                '}' => {
                    file_reader.interface.toss(1);
                    try tokens.append(allocator, .close_brace);
                    continue :blk .start;
                },
                ';' => {
                    file_reader.interface.toss(1);
                    try tokens.append(allocator, .semicolon);
                    continue :blk .start;
                },
                else => continue :blk .invalid,
            }
        },
        .keyword => {
            switch (try file_reader.interface.peekByte()) {
                'a'...'z' => |char| {
                    file_reader.interface.toss(1);
                    keyword_name.appendAssumeCapacity(char);
                    continue :blk .keyword;
                },
                else => {
                    const keyword: Token = keywords.get(keyword_name.items) orelse continue :blk .invalid;
                    try tokens.append(allocator, keyword);
                    continue :blk .start;
                },
            }
        },
        .slash => {
            file_reader.interface.toss(1);
            switch (try file_reader.interface.takeByte()) {
                '/' => continue :blk .comment,
                else => continue :blk .invalid,
            }
        },
        .comment => switch (try file_reader.interface.takeByte()) {
            '\n' => continue :blk .start,
            else => continue :blk .comment,
        },
        .string_literal => {
            file_reader.interface.toss(1);
            switch (try file_reader.interface.peekByte()) {
                '"' => {
                    file_reader.interface.toss(1);
                    try tokens.append(allocator, .string_literal);
                    continue :blk .start;
                },
                '\n' => continue :blk .invalid,
                else => continue :blk .string_literal,
            }
        },
        .invalid => {},
    }

    for (tokens.items) |token| {
        log.debug("Token: {}", .{token});
    }
}
