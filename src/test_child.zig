const std = @import("std");

pub fn main() !void {
    var gpa = std.heap.DebugAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    var child = std.process.Child{
        .argv = &.{ "echo", "hi" },
        .allocator = alloc,
    };
    _ = child;
}
