const std = @import("std");
const Any = @import("Any.zig").Any;
const Environment = @This();

parent: ?*Environment = null,
values: std.StringHashMap(?Any),

pub fn init(allocator: std.mem.Allocator, parent: ?*Environment) Environment {
    return .{ .values = .init(allocator), .parent = parent };
}

pub fn deinit(self: *Environment) void {
    self.values.deinit();
}

pub fn define(self: *Environment, name: []const u8, value: ?Any) error{ NameAlreadyDefined, OutOfMemory }!void {
    var env: *Environment = self;
    while (true) : (env = env.parent orelse break)
        if (env.values.contains(name)) return error.NameAlreadyDefined;
    try self.values.putNoClobber(name, value);
}

pub fn assign(self: *Environment, name: []const u8, new_value: Any) error{NameNotDefined}!void {
    var env: *Environment = self;
    const entry = while (true) : (env = env.parent orelse return error.NameNotDefined)
        break env.values.getEntry(name) orelse continue;
    entry.value_ptr.* = new_value;
}

pub fn get(self: Environment, name: []const u8) error{NameNotDefined}!?Any {
    var env: *const Environment = &self;
    while (true) : (env = env.parent orelse return error.NameNotDefined)
        return env.values.get(name) orelse continue;
}
