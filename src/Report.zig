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

pub fn unexpectedToken(self: *Report, loc: Loc) !void {
    const coord_stat: Coord = getCoord(self.src, loc.start);
    try self.stderr.print("{s}:{}:{}: error: Unexpected token '{s}'\n", .{
        self.src_name,
        coord_stat.row + 1,
        coord_stat.col,
        self.src[loc.start..loc.end],
    });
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
