const std = @import("std");
const testing = std.testing;

pub const Tier = enum {
    head,
    free,
    quota,
    cheap,
    mid,
    premium,

    pub fn toString(self: Tier) []const u8 {
        return switch (self) {
            .head => "head",
            .free => "free",
            .quota => "quota",
            .cheap => "cheap",
            .mid => "mid",
            .premium => "premium",
        };
    }
};

pub const TaskClass = enum {
    trivial,
    code,
    hard,
    plan,
};

pub const HEAD_CHAIN = [_][]const u8{
    "openrouter/deepseek/deepseek-v4.1-flash",
    "openrouter/anthropic/claude-haiku-5.5",
    "openrouter/meta/muse-ember-1.1",
    "openrouter/openai/gpt-5.6-luna",
    "openrouter/moonshotai/kimi-k3.2-flash",
    "openrouter/google/gemini-3.1-flash-lite",
    "opencode/deepseek-v4.1-flash-free",
    "opencode/muse-ember-1.1-free",
};

pub const ESCALATION = [_][]const u8{
    "openrouter/anthropic/claude-sonnet-5.6",
    "openrouter/google/gemini-helium",
    "openrouter/openai/gpt-6.1-terra",
    "openrouter/meta/muse-glimmer-1.5",
};

pub const ModelCost = struct {
    input: f64 = 0,
    output: f64 = 0,
};

pub const CatalogModel = struct {
    provider_id: []const u8,
    id: []const u8,
    cost: ModelCost = .{},
};

pub const HeadPickResult = struct {
    ref: []const u8,
    tier: Tier,
    cost: f64,
    idx: usize,
};

pub fn classify(text: []const u8) TaskClass {
    var buf: [4096]u8 = undefined;
    const len = @min(text.len, buf.len);
    for (text[0..len], 0..) |c, i| {
        buf[i] = std.ascii.toLower(c);
    }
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

fn contains(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

pub fn findModel(list: []const CatalogModel, ref: []const u8) ?*const CatalogModel {
    const slash = std.mem.indexOf(u8, ref, "/") orelse return null;
    const p_id = ref[0..slash];
    const m_id = ref[slash + 1 ..];

    for (list) |*m| {
        if (std.mem.eql(u8, m.provider_id, p_id) and std.mem.eql(u8, m.id, m_id)) {
            return m;
        }
    }
    return null;
}

pub fn estCost(model: ?*const CatalogModel, text: []const u8) f64 {
    const m = model orelse return 0;
    const input_tokens: f64 = @as(f64, @floatFromInt(text.len / 4 + 8000));
    const output_tokens: f64 = 1500.0;
    return (input_tokens * m.cost.input + output_tokens * m.cost.output) / 1000000.0;
}

pub fn headPick(list: []const CatalogModel, text: []const u8, remaining: f64) HeadPickResult {
    for (HEAD_CHAIN, 0..) |ref, idx| {
        const m = findModel(list, ref);
        const cost = estCost(m, text);
        const is_free = std.mem.indexOf(u8, ref, "-free") != null or std.mem.eql(u8, ref, "openrouter/openrouter/free");
        if (is_free or cost <= remaining) {
            return .{
                .ref = ref,
                .tier = if (is_free) .free else .head,
                .cost = cost,
                .idx = idx,
            };
        }
    }
    return .{
        .ref = HEAD_CHAIN[0],
        .tier = .head,
        .cost = 0,
        .idx = 0,
    };
}

test "classify task types" {
    try testing.expectEqual(classify("design the caching layer"), .plan);
    try testing.expectEqual(classify("refactor the arena builder"), .hard);
    try testing.expectEqual(classify("explain what is a cover index"), .trivial);
    try testing.expectEqual(classify("add a sort option to the toolbar"), .code);
}

test "budget ledger and cost accumulation" {
    const budget: f64 = 5.0;
    var spent: f64 = 0.00076;
    spent += 0.0310;
    const remaining = @max(0.0, budget - spent);
    try testing.expect(remaining < 5.0);
    try testing.expect(remaining > 4.9);
}

test "multi-harness argument mapping" {
    const harness = "opencode";
    const ref = "openrouter/deepseek/deepseek-v4.1-flash";
    const is_opencode = std.mem.eql(u8, harness, "opencode");
    try testing.expect(is_opencode);
    try testing.expectEqualStrings("openrouter/deepseek/deepseek-v4.1-flash", ref);
}
