const std = @import("std");
const Value = @import("Value.zig").Value;
const Env = @This();

parent: ?*Env = null,
values: std.StringHashMap(?Value),

pub fn init(allocator: std.mem.Allocator, parent: ?*Env) Env {
    return .{ .values = .init(allocator), .parent = parent };
}

pub fn deinit(self: *Env) void {
    self.values.deinit();
}

pub fn define(self: *Env, name: []const u8, value: ?Value) error{ NameAlreadyDefined, OutOfMemory }!void {
    var env: *Env = self;
    while (true) : (env = env.parent orelse break)
        if (env.values.contains(name)) return error.NameAlreadyDefined;
    try self.values.putNoClobber(name, value);
}

pub fn defineIgnoreParentCollision(self: *Env, name: []const u8, value: ?Value) error{ NameAlreadyDefined, OutOfMemory }!void {
    try self.values.putNoClobber(name, value);
}

pub fn assign(self: *Env, name: []const u8, new_value: Value) error{NameNotDefined}!void {
    var env: *Env = self;
    const entry = while (true) : (env = env.parent orelse return error.NameNotDefined)
        break env.values.getEntry(name) orelse continue;
    entry.value_ptr.* = new_value;
}

pub fn get(self: Env, name: []const u8) error{NameNotDefined}!?Value {
    var env: *const Env = &self;
    while (true) : (env = env.parent orelse return error.NameNotDefined)
        return env.values.get(name) orelse continue;
}
