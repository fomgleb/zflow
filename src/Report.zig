const std = @import("std");
const Loc = @import("Tokenizer.zig").Token.Loc;
const Report = @This();

src_name: []const u8,
src: [:0]const u8,
stderr: *std.Io.Writer,

const Coord = struct {
    row: usize,
    col: usize,
};

pub fn parseError(self: *Report, loc: Loc, comptime fmt: []const u8, args: anytype) error{StderrWriteFailed}!void {
    self.printError(loc, "parse error: " ++ fmt, args) catch |err| switch (err) {
        error.WriteFailed => return error.StderrWriteFailed,
    };
}

pub fn runtimeError(self: *Report, loc: Loc, comptime fmt: []const u8, args: anytype) error{StderrWriteFailed}!void {
    self.printError(loc, "runtime error: " ++ fmt, args) catch |err| switch (err) {
        error.WriteFailed => return error.StderrWriteFailed,
    };
}

fn printError(self: *Report, loc: Loc, comptime fmt: []const u8, args: anytype) error{WriteFailed}!void {
    try self.printLocation(loc);
    try self.stderr.print(fmt ++ "\n", args);
    const line_start: usize = self.findLineStart(loc.start);
    const line_end: usize = self.findLineEnd(loc.end);
    try self.stderr.print("{s}\n", .{self.src[line_start..line_end]});
    for (0..loc.start - line_start) |_|
        try self.stderr.writeByte(' ');
    for (0..loc.end - loc.start) |_|
        try self.stderr.writeByte('~');
    try self.stderr.writeAll("\n\n");
}

fn printLocation(self: *Report, loc: Loc) error{WriteFailed}!void {
    const coord_start: Coord = getCoord(self.src, loc.start);
    try self.stderr.print("{s}:{}:{}: ", .{ self.src_name, coord_start.row + 1, coord_start.col });
}

fn getCoord(src: []const u8, src_idx: usize) Coord {
    var coord: Coord = .{ .row = 0, .col = 0 };
    var index: usize = 0;
    while (index < src.len) {
        const char: u8 = src[index];

        const unicode_len: u3 = std.unicode.utf8ByteSequenceLength(char) catch unreachable;

        coord.col += 1;

        if (index >= src_idx)
            break;

        if (char == '\n') {
            coord.row += 1;
            coord.col = 0;
        }

        index += unicode_len;
    }
    return coord;
}

fn findLineStart(self: Report, src_idx: usize) usize {
    var idx: isize = @intCast(src_idx);
    while (idx >= 0) : (idx -= 1)
        if (self.src[@intCast(idx)] == '\n')
            return @intCast(idx + 1);
    return 0;
}

fn findLineEnd(self: Report, src_idx: usize) usize {
    if (src_idx >= self.src.len)
        return src_idx;

    for (src_idx..self.src.len) |idx|
        if (self.src[idx] == '\n')
            return idx;
    return self.src.len;
}
