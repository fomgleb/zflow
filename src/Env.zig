const std = @import("std");
const Value = @import("Value.zig").Value;
const Env = @This();

values: std.StringHashMap(?Value),
mutex_or_parent: MutexOrParent,

const MutexOrParent = union(enum) {
    mutex: *std.Thread.Mutex,
    parent: *Env,
};

pub fn init(allocator: std.mem.Allocator, mutex_or_parent: MutexOrParent) Env {
    return .{ .values = .init(allocator), .mutex_or_parent = mutex_or_parent };
}

pub fn deinit(self: *Env) void {
    var values_iter = self.values.valueIterator();
    while (values_iter.next()) |value| switch (value.* orelse continue) {
        .task => |t| self.values.allocator.destroy(t),
        .func => |f| self.values.allocator.destroy(f),
        else => {},
    };
    self.values.deinit();
}

pub fn define(self: *Env, name: []const u8, value: ?Value) error{ NameAlreadyDefined, OutOfMemory }!void {
    var env: *Env = self;
    var mutex: ?*std.Thread.Mutex = null;
    defer if (mutex) |m| m.unlock();
    while (true) {
        switch (env.mutex_or_parent) {
            .mutex => |m| {
                m.lock();
                mutex = m;
            },
            .parent => {},
        }
        if (env.values.contains(name)) return error.NameAlreadyDefined;
        switch (env.mutex_or_parent) {
            .mutex => break,
            .parent => |p| env = p,
        }
    }
    try self.values.putNoClobber(name, value);
}

pub fn defineIgnoreParentCollision(self: *Env, name: []const u8, value: ?Value) error{ NameAlreadyDefined, OutOfMemory }!void {
    switch (self.mutex_or_parent) {
        .mutex => |m| m.lock(),
        .parent => {},
    }
    defer switch (self.mutex_or_parent) {
        .mutex => |m| m.unlock(),
        .parent => {},
    };
    try self.values.putNoClobber(name, value);
}

pub fn assign(self: *Env, name: []const u8, new_value: Value) error{NameNotDefined}!void {
    var env: *Env = self;
    var mutex: ?*std.Thread.Mutex = null;
    defer if (mutex) |m| m.unlock();
    const entry = while (true) {
        switch (env.mutex_or_parent) {
            .mutex => |m| {
                m.lock();
                mutex = m;
            },
            .parent => {},
        }
        if (env.values.getEntry(name)) |e| break e;
        switch (env.mutex_or_parent) {
            .mutex => return error.NameNotDefined,
            .parent => |p| env = p,
        }
    };
    entry.value_ptr.* = new_value;
}

pub fn get(self: Env, name: []const u8) error{NameNotDefined}!?Value {
    var env: *const Env = &self;
    var mutex: ?*std.Thread.Mutex = null;
    defer if (mutex) |m| m.unlock();
    while (true) {
        switch (env.mutex_or_parent) {
            .mutex => |m| {
                m.lock();
                mutex = m;
            },
            .parent => {},
        }
        if (env.values.get(name)) |v| return v;
        switch (self.mutex_or_parent) {
            .mutex => return error.NameNotDefined,
            .parent => |p| env = p,
        }
    }
}
