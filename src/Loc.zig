//! Position in source code.

const Loc = @This();

start: usize,
end: usize,

pub fn init(start: usize, end: usize) Loc {
    return .{ .start = start, .end = end };
}
