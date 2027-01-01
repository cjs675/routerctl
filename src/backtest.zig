//! Offline comparison of routing policies over a recorded demand trace.
//!
//! The trace is the append-only log: every event is one completed request, so it
//! gives us what actually arrived (class, input/output tokens, timestamps). This
//! replays that demand through each policy and reports what it would have cost at
//! list prices, honouring prompt caching.
//!
//! It deliberately calls the real `planTurn` / `pick`, so the numbers describe the
//! shipping policy rather than a reimplementation of it.
//!
//! Scope: it measures *routing* and *cache* effects, not credit exhaustion. Buckets
//! are treated as always viable, so this answers "which policy routes this demand
//! more cheaply at sticker price", not "what would my wallet have paid".
const std = @import("std");
const cat = @import("catalog.zig");
const core = @import("core.zig");
const policy = @import("policy.zig");

pub const Policy = enum {
    session,
    greedy,
    head,
    cascade,

    pub fn toString(self: Policy) []const u8 {
        return @tagName(self);
    }
};

/// Assumed chance that a model succeeds at a class, from how far its capability
/// clears the bar. The cascade comparison rests entirely on this, so it is a
/// single tunable function rather than something scattered through the code.
pub fn successProb(cap: u8, bar: u8) f64 {
    const margin = @as(f64, @floatFromInt(cap)) - @as(f64, @floatFromInt(bar));
    return std.math.clamp(0.5 + margin / 40.0, 0.05, 0.99);
}

/// Expected cost of "try the cheapest capable model, escalate on failure".
/// Failed attempts are paid for, which is the whole reason to measure it.
fn cascadeCost(
    allocator: std.mem.Allocator,
    models: []const cat.Model,
    reg: *const cat.Registry,
    class: core.TaskClass,
    est: policy.Est,
    warm_ref: []const u8,
    now: i64,
    tier: cat.Tier,
) !f64 {
    const bar = policy.barFor(class, reg);
    const c = policy.Constraints{ .class = class, .est = est, .bar = bar, .require_fit = true, .tier = tier };
    const ranked = try policy.ranked(allocator, models, reg, &cat.Ledger{}, now, null, c);

    var expected: f64 = 0;
    var reach: f64 = 1.0; // probability we get this far
    for (ranked) |ch| {
        if (reach < 0.01) break;
        const warm = warm_ref.len > 0 and std.mem.eql(u8, ch.model.ref, warm_ref);
        expected += reach * policy.turnCost(ch.model.*, est, 1.0, warm, ch.tier_mul);
        reach *= 1.0 - successProb(ch.model.cap, bar);
    }
    // the strongest candidate always succeeds, so this is where escalation ends
    return expected;
}

/// Spend attributed to one provider, so the tier effect can be read per provider
/// rather than only in total.
pub const ProviderSpend = struct {
    provider: []const u8,
    cost_usd: f64 = 0,
    turns: usize = 0,
    flex: bool = false,
};

pub const Result = struct {
    policy: Policy,
    tier: cat.Tier = .standard,
    turns: usize,
    switches: usize,
    cost_usd: f64,
    cached_tokens: u64,
    input_tokens: u64,
    by_provider: []const ProviderSpend = &.{},

    /// Cost attributed to `provider`.
    pub fn spend(self: *const Result, provider: []const u8) ?ProviderSpend {
        for (self.by_provider) |p| {
            if (std.mem.eql(u8, p.provider, provider)) return p;
        }
        return null;
    }
};

fn addSpend(
    allocator: std.mem.Allocator,
    list: *std.ArrayList(ProviderSpend),
    provider: []const u8,
    cost: f64,
    flex: bool,
) !void {
    for (list.items) |*p| {
        if (std.mem.eql(u8, p.provider, provider)) {
            p.cost_usd += cost;
            p.turns += 1;
            return;
        }
    }
    try list.append(allocator, .{ .provider = provider, .cost_usd = cost, .turns = 1, .flex = flex });
}

fn estFor(e: cat.Event) policy.Est {
    return .{
        .in_tokens = @floatFromInt(e.in_tok),
        .out_tokens = @floatFromInt(e.out_tok),
    };
}

/// Replay `events` under one policy. `ttl` is the cache lifetime; a model is only
/// credited with a cache read when the same model served the previous turn and
/// the gap between them was inside the TTL. `tier` selects the service tier the
/// demand is priced at, so a deferrable run can be compared with an interactive one.
pub fn simulate(
    allocator: std.mem.Allocator,
    models: []const cat.Model,
    reg: *const cat.Registry,
    events: []const cat.Event,
    p: Policy,
    ttl: i64,
    tier: cat.Tier,
) !Result {
    const led = cat.Ledger{};
    var res = Result{ .policy = p, .tier = tier, .turns = 0, .switches = 0, .cost_usd = 0, .cached_tokens = 0, .input_tokens = 0 };
    var spend = std.ArrayList(ProviderSpend).empty;

    var current: []const u8 = "";
    var prev_ts: i64 = 0;

    for (events) |e| {
        if (!std.mem.eql(u8, e.class, "trivial") and
            !std.mem.eql(u8, e.class, "code") and
            !std.mem.eql(u8, e.class, "hard") and
            !std.mem.eql(u8, e.class, "plan")) continue;

        const class = core.TaskClass.fromString(e.class) orelse .code;
        const est = estFor(e);
        const bar = if (p == .head) reg.head_bar else policy.barFor(class, reg);
        const c = policy.Constraints{
            .class = class,
            .est = est,
            .bar = bar,
            .require_fit = p != .head,
            .idle_seconds = if (prev_ts > 0) e.ts - prev_ts else null,
            .tier = tier,
        };

        const chosen: ?policy.Choice = switch (p) {
            .cascade => null, // a strategy, not a single pick; handled below
            .session => blk: {
                const plan = try policy.planTurn(allocator, models, reg, &led, e.ts, null, current, c);
                break :blk if (plan) |x| x.choice else null;
            },
            .greedy, .head => blk: {
                const ch = try policy.pick(allocator, models, reg, &led, e.ts, null, c);
                break :blk if (ch) |x| x else null;
            },
        };

        if (p == .cascade) {
            const cost = try cascadeCost(allocator, models, reg, class, est, current, e.ts, tier);
            if (cost == 0) continue;
            res.cost_usd += cost;
            res.input_tokens += e.in_tok;
            const first = try policy.pick(allocator, models, reg, &led, e.ts, null, c);
            if (first) |f| {
                const same_c = current.len > 0 and std.mem.eql(u8, f.model.ref, current);
                if (same_c) res.cached_tokens += e.in_tok;
                if (current.len > 0 and !same_c) res.switches += 1;
                try addSpend(allocator, &spend, f.model.provider, cost, reg.offersFlex(f.model.provider));
                current = f.model.ref;
            }
            prev_ts = e.ts;
            res.turns += 1;
            continue;
        }

        if (chosen == null) continue;
        const ch = chosen.?;

        const same = current.len > 0 and std.mem.eql(u8, ch.model.ref, current);
        const warm = same and (prev_ts == 0 or (e.ts - prev_ts) <= ttl);
        const turn = policy.turnCost(ch.model.*, est, 1.0, warm, ch.tier_mul);
        res.cost_usd += turn;
        res.input_tokens += e.in_tok;
        if (warm) res.cached_tokens += e.in_tok;

        if (current.len > 0 and !same) res.switches += 1;
        try addSpend(allocator, &spend, ch.model.provider, turn, reg.offersFlex(ch.model.provider));
        current = ch.model.ref;
        prev_ts = e.ts;
        res.turns += 1;
    }

    res.by_provider = spend.items;
    return res;
}

test "a cascade sits between cheap-only and always-frontier" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const models = [_]cat.Model{
        .{ .ref = "p/cheap", .provider = "p", .id = "cheap", .in = 0.1, .out = 0.4, .cap = 81, .classes = &.{ "code", "hard" }, .bucket = "cash" },
        .{ .ref = "p/mid", .provider = "p", .id = "mid", .in = 1.0, .out = 2.0, .cap = 88, .classes = &.{ "code", "hard" }, .bucket = "cash" },
        .{ .ref = "p/dear", .provider = "p", .id = "dear", .in = 5.0, .out = 20.0, .cap = 95, .classes = &.{ "code", "hard" }, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{.{ .id = "cash", .provider = "p", .kind = .cash, .granted_usd = 10_000 }};
    const reg = cat.Registry{ .buckets = &buckets, .head_bar = 90 };

    var events: [4]cat.Event = undefined;
    for (&events, 0..) |*e, i| {
        e.* = .{ .ts = @intCast(i * 10), .bucket = "cash", .model = "p/cheap", .class = "code", .in_tok = 20_000, .out_tok = 500 };
    }

    const g = try simulate(a, &models, &reg, &events, .greedy, 300, .standard); // cheap only
    const cas = try simulate(a, &models, &reg, &events, .cascade, 300, .standard);
    const h = try simulate(a, &models, &reg, &events, .head, 300, .standard); // frontier only

    // Escalation costs more than never failing, and less than always going big.
    try std.testing.expect(cas.cost_usd > g.cost_usd);
    try std.testing.expect(cas.cost_usd < h.cost_usd);
}

test "success probability rises with the capability margin" {
    try std.testing.expect(successProb(95, 80) > successProb(82, 80));
    try std.testing.expect(successProb(80, 80) > 0.4);
    try std.testing.expect(successProb(200, 80) <= 0.99);
}

test "greedy never costs more than head on the same demand" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const models = [_]cat.Model{
        .{ .ref = "p/cheap", .provider = "p", .id = "cheap", .in = 0.1, .out = 0.4, .cap = 80, .classes = &.{ "code", "hard" }, .bucket = "cash" },
        .{ .ref = "p/dear", .provider = "p", .id = "dear", .in = 5.0, .out = 20.0, .cap = 95, .classes = &.{ "code", "hard", "plan" }, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{.{ .id = "cash", .provider = "p", .kind = .cash, .granted_usd = 10_000 }};
    const reg = cat.Registry{ .buckets = &buckets, .head_bar = 90 };

    var events: [5]cat.Event = undefined;
    for (&events, 0..) |*e, i| {
        e.* = .{ .ts = @intCast(i * 10), .bucket = "cash", .model = "p/cheap", .class = "code", .in_tok = 20_000, .out_tok = 500 };
    }

    const g = try simulate(a, &models, &reg, &events, .greedy, 300, .standard);
    const h = try simulate(a, &models, &reg, &events, .head, 300, .standard);
    try std.testing.expectEqual(@as(usize, 5), g.turns);
    try std.testing.expect(h.cost_usd > g.cost_usd); // head is the dear model
    try std.testing.expectEqual(@as(usize, 0), g.switches); // greedy never moves here
}

test "a warm cache is credited only inside the TTL" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const models = [_]cat.Model{
        .{ .ref = "p/only", .provider = "p", .id = "only", .in = 1.0, .out = 1.0, .cap = 80, .classes = &.{ "code", "hard" }, .bucket = "cash", .cache_read = 0.1 },
    };
    const buckets = [_]cat.Bucket{.{ .id = "cash", .provider = "p", .kind = .cash, .granted_usd = 10_000 }};
    const reg = cat.Registry{ .buckets = &buckets };

    // Two turns 10s apart (inside a 300s TTL), then one 10 minutes later.
    const events = [_]cat.Event{
        .{ .ts = 0, .bucket = "cash", .model = "p/only", .class = "code", .in_tok = 10_000, .out_tok = 100 },
        .{ .ts = 10, .bucket = "cash", .model = "p/only", .class = "code", .in_tok = 10_000, .out_tok = 100 },
        .{ .ts = 610, .bucket = "cash", .model = "p/only", .class = "code", .in_tok = 10_000, .out_tok = 100 },
    };
    const r = try simulate(a, &models, &reg, &events, .session, 300, .standard);
    // Only the second turn is inside the TTL; the first is cold, the third too.
    try std.testing.expectEqual(@as(u64, 10_000), r.cached_tokens);
}

test "a deferrable tier re-routes to the provider that offers it, and only that one" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // The flex provider is dearer at list price, so it only wins once its tier
    // discount is applied: at standard the rigid one is genuinely cheaper.
    const models = [_]cat.Model{
        .{ .ref = "rigid/mid", .provider = "rigid", .id = "mid", .in = 0.10, .out = 0.40, .cap = 80, .classes = &.{ "code", "hard" }, .bucket = "rigid_cash" },
        .{ .ref = "flex/mid", .provider = "flex", .id = "mid", .in = 0.16, .out = 0.64, .cap = 80, .classes = &.{ "code", "hard" }, .bucket = "flex_cash" },
    };
    const buckets = [_]cat.Bucket{
        .{ .id = "rigid_cash", .provider = "rigid", .kind = .cash, .granted_usd = 10_000 },
        .{ .id = "flex_cash", .provider = "flex", .kind = .cash, .granted_usd = 10_000 },
    };
    var providers: std.json.ArrayHashMap(cat.Provider) = .{};
    try providers.map.put(a, "flex", .{ .flex = true });
    try providers.map.put(a, "rigid", .{ .flex = false });
    const reg = cat.Registry{ .buckets = &buckets, .providers = providers, .tiers = .{ .flex = 0.5 } };

    var events: [4]cat.Event = undefined;
    for (&events, 0..) |*e, i| {
        e.* = .{ .ts = @intCast(i * 10), .bucket = "rigid_cash", .model = "rigid/mid", .class = "hard", .in_tok = 20_000, .out_tok = 500 };
    }

    // Standard: the rigid provider is cheaper, so it takes every turn and the
    // flex provider never appears at all.
    const s = try simulate(a, &models, &reg, &events, .session, 300, .standard);
    try std.testing.expectEqual(@as(usize, 4), s.turns);
    try std.testing.expect(s.spend("rigid").?.cost_usd > 0);
    try std.testing.expect(s.spend("flex") == null);

    // Flex: the flex provider halves and wins every turn, and the rigid provider
    // -- which offers no tier -- is not discounted, it is simply routed away from.
    const f = try simulate(a, &models, &reg, &events, .session, 300, .flex);
    try std.testing.expect(f.spend("flex").?.cost_usd > 0);
    try std.testing.expect(f.spend("flex").?.flex);
    try std.testing.expect(f.spend("rigid") == null);
    try std.testing.expect(f.cost_usd < s.cost_usd);
    try std.testing.expectApproxEqAbs(s.cost_usd * 0.8, f.cost_usd, 1e-12);
    try std.testing.expect(!reg.offersFlex("rigid"));
    try std.testing.expect(reg.offersFlex("flex"));

    // With no provider offering the tier, the tier must be a pure no-op.
    var none: std.json.ArrayHashMap(cat.Provider) = .{};
    try none.map.put(a, "flex", .{ .flex = false });
    try none.map.put(a, "rigid", .{ .flex = false });
    const reg_none = cat.Registry{ .buckets = &buckets, .providers = none, .tiers = .{ .flex = 0.5 } };
    const n = try simulate(a, &models, &reg_none, &events, .session, 300, .flex);
    try std.testing.expectEqual(s.cost_usd, n.cost_usd);
    try std.testing.expectEqual(s.switches, n.switches);
}
