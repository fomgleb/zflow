pub const Any = union(enum) {
    number: f64,
    string: []const u8,
    bool: bool,
    null,
};
