const std = @import("std");
const testing = std.testing;

/// Task classes the router reasons about. Enum (not string) so every switch is
/// exhaustive and the compiler catches missing cases, Haskell-style.
pub const TaskClass = enum {
    trivial,
    code,
    hard,
    plan,

    pub fn toString(self: TaskClass) []const u8 {
        return @tagName(self);
    }

    pub fn fromString(s: []const u8) ?TaskClass {
        return std.meta.stringToEnum(TaskClass, s);
    }
};

fn contains(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

/// Deliberately cheap, allocation-free heuristic classifier (no model call).
/// Good enough to pick a capability bar; the classifier itself should never
/// cost tokens.
pub fn classify(text: []const u8) TaskClass {
    var buf: [4096]u8 = undefined;
    const len = @min(text.len, buf.len);
    for (text[0..len], 0..) |c, i| buf[i] = std.ascii.toLower(c);
    const t = buf[0..len];

    if (contains(t, "plan") or contains(t, "design") or contains(t, "architect") or
        contains(t, "approach") or contains(t, "strategy") or contains(t, "how should") or
        contains(t, "roadmap") or contains(t, "review"))
    {
        return .plan;
    }
    if (contains(t, "refactor") or contains(t, "implement") or contains(t, "migrate") or
        contains(t, "debug") or contains(t, "optimize") or contains(t, "optimise") or
        contains(t, "rewrite") or contains(t, "fix") or contains(t, "integrate") or
        contains(t, "port") or contains(t, "benchmark"))
    {
        return .hard;
    }
    if (text.len < 200 and
        (contains(t, "explain") or contains(t, "what is") or contains(t, "rename") or
         contains(t, "typo") or contains(t, "format") or contains(t, "comment") or
         contains(t, "summar") or contains(t, "list") or contains(t, "show") or
         contains(t, "where is") or contains(t, "how do i")))
    {
        return .trivial;
    }
    return .code;
}

test "classify task types" {
    try testing.expectEqual(TaskClass.plan, classify("design the caching layer"));
    try testing.expectEqual(TaskClass.hard, classify("refactor the arena builder"));
    try testing.expectEqual(TaskClass.trivial, classify("explain what is a cover index"));
    try testing.expectEqual(TaskClass.code, classify("add a sort option to the toolbar"));
}

test "task class round-trips through its string form" {
    try testing.expectEqual(TaskClass.hard, TaskClass.fromString("hard").?);
    try testing.expect(TaskClass.fromString("nope") == null);
}
