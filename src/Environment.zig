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

pub fn assign(self: *Environment, name: []const u8, new_value: Any) error{NameNotDefined}!void {
    const entry = self.values.getEntry(name) orelse return error.NameNotDefined;
    entry.value_ptr.* = new_value;
}

pub fn get(self: Environment, name: []const u8) error{NameNotDefined}!?Any {
    return self.values.get(name) orelse error.NameNotDefined;
}
