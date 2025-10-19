const std = @import("std");
const Any = @import("Any.zig").Any;
const Environment = @This();

values: std.StringHashMap(?Any),

pub fn init(allocator: std.mem.Allocator) Environment {
    return .{ .values = .init(allocator) };
}

pub fn deinit(self: *Environment) void {
    self.values.deinit();
}

pub fn define(self: *Environment, name: []const u8, value: ?Any) error{ NameAlreadyDefined, OutOfMemory }!void {
    if (self.values.contains(name))
        return error.NameAlreadyDefined;
    try self.values.putNoClobber(name, value);
}

pub fn get(self: Environment, name: []const u8) error{NameNotDefined}!?Any {
    return self.values.get(name) orelse error.NameNotDefined;
}
