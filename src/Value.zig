const std = @import("std");
const Interpreter = @import("Interpreter.zig");

pub const Value = union(enum) {
    number: f64,
    string: []const u8,
    bool: bool,
    timespan: u64,
    func: Func,
    null,

    pub const Func = struct {
        args_cnt: u8,
        call: *const fn (interpreter: Interpreter, args: std.ArrayList(Value)) Value,
    };

    pub fn format(self: Value, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try switch (self) {
            .number => |n| writer.print("{}\n", .{n}),
            .string => |s| writer.print("{s}\n", .{s}),
            .bool => |b| writer.print("{s}\n", .{if (b) "true" else "false"}),
            .timespan => |t| writer.print("{D}\n", .{t}),
            .func => writer.print("TODO: Show an error when trying to print strange thing", .{}),
            .null => writer.print("null\n", .{}),
        };
    }
};
