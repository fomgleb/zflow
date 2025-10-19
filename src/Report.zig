const std = @import("std");
const Loc = @import("Tokenizer.zig").Token.Loc;
const Report = @This();

src_name: []const u8,
src: []const u8,
stderr: *std.Io.Writer,

const Coord = struct {
    row: usize,
    col: usize,
};

pub fn unexpectedToken(self: *Report, loc: Loc) error{StderrWriteFailed}!void {
    self.printLocation(loc) catch return error.StderrWriteFailed;
    self.stderr.print("parse error: unexpected token '{s}'\n", .{self.src[loc.start..loc.end]}) catch
        return error.StderrWriteFailed;
}

pub fn expected(self: *Report, loc: Loc, msg: []const u8) error{StderrWriteFailed}!void {
    self.printLocation(loc) catch return error.StderrWriteFailed;
    self.stderr.print("parse error: {s}, found '{s}'\n", .{ msg, self.src[loc.start..loc.end] }) catch
        return error.StderrWriteFailed;
}

pub fn runtimeError(self: *Report, loc: Loc, msg: []const u8) error{StderrWriteFailed}!void {
    self.printLocation(loc) catch return error.StderrWriteFailed;
    self.stderr.print("runtime error: {s}\n", .{msg}) catch return error.StderrWriteFailed;
    const line_start: usize = self.findLineStart(loc.start);
    const line_end: usize = self.findLineEnd(loc.end);
    self.stderr.print("{s}\n", .{self.src[line_start..line_end]}) catch return error.StderrWriteFailed;
    for (0..loc.start - line_start) |_|
        self.stderr.writeByte(' ') catch return error.StderrWriteFailed;
    for (0..loc.end - loc.start) |_|
        self.stderr.writeByte('~') catch return error.StderrWriteFailed;
    self.stderr.writeAll("\n\n") catch return error.StderrWriteFailed;
}

fn printLocation(self: *Report, loc: Loc) error{StderrWriteFailed}!void {
    const coord_start: Coord = getCoord(self.src, loc.start);
    self.stderr.print("{s}:{}:{}: ", .{ self.src_name, coord_start.row + 1, coord_start.col }) catch
        return error.StderrWriteFailed;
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
    for (src_idx..self.src.len) |idx|
        if (self.src[idx] == '\n')
            return idx;
    return self.src.len;
}
