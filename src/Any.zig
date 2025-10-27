const std = @import("std");

pub const Any = union(enum) {
    number: f64,
    string: []const u8,
    bool: bool,
    timespan: u64,
    null,

    pub fn format(self: Any, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try switch (self) {
            .number => |n| writer.print("{}\n", .{n}),
            .string => |s| writer.print("{s}\n", .{s}),
            .bool => |b| writer.print("{s}\n", .{if (b) "true" else "false"}),
            .timespan => |t| writer.print("{D}\n", .{t}),
            .null => writer.print("null\n", .{}),
        };
    }
};
