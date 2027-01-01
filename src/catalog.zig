//! Catalog: typed views over the JSON produced by tools/build_catalog.py,
//! plus the runtime ledger. Everything is loaded through an arena allocator,
//! so no explicit frees are needed.
const std = @import("std");

pub const Paths = struct {
    pub const models = "catalog/models.json";
    pub const registry = "catalog/buckets.json";
    pub const ledger = "data/ledger.json";
    pub const lambdas = "data/lambdas.json";
    pub const pin = "data/pin.json";
    pub const session = "data/session.json";
    pub const profile = "data/profile.json";
    pub const manual = "catalog/manual.json";
};

/// Which providers this user actually has. Empty means "all of them", so an
/// absent profile behaves exactly like the old, untailored router.
pub const Profile = struct {
    providers: []const []const u8 = &.{},
    updated_at: i64 = 0,
    note: []const u8 = "",

    /// True when the profile selects every provider (or none is set).
    pub fn selectsAll(self: *const Profile) bool {
        return self.providers.len == 0;
    }

    pub fn has(self: *const Profile, provider: []const u8) bool {
        if (self.providers.len == 0) return true;
        for (self.providers) |p| {
            if (std.mem.eql(u8, p, provider)) return true;
        }
        return false;
    }
};

/// Keep only models from providers the user selected.
pub fn filterByProfile(allocator: std.mem.Allocator, models: []const Model, profile: Profile) ![]const Model {
    if (profile.selectsAll()) return models;
    var list = std.ArrayList(Model).empty;
    for (models) |m| {
        if (profile.has(m.provider)) try list.append(allocator, m);
    }
    return list.items;
}

/// The model currently in use for this conversation. Gives affinity so the
/// router does not churn models mid-conversation; swapped only near a limit.
pub const Session = struct {
    ref: []const u8 = "",
    provider: []const u8 = "",
    started_at: i64 = 0,
    updated_at: i64 = 0,
    turns: u64 = 0,
};

pub const Model = struct {
    ref: []const u8,
    provider: []const u8,
    id: []const u8,
    in: f64 = 0, // USD per 1M input tokens
    out: f64 = 0, // USD per 1M output tokens
    ctx: u64 = 0,
    cap: u8 = 0, // curated capability, 0-100
    classes: []const []const u8 = &.{},
    bucket: []const u8 = "",
    price_known: bool = true,
    free: bool = false,
    source: []const u8 = "",
};

pub const ModelsFile = struct {
    generated_at: []const u8 = "",
    models: []const Model = &.{},
};

/// Funding semantics. Drives the shadow price.
pub const Kind = enum {
    cash, // real money already yours: lambda = 1.0
    prepaid_credit, // already paid, may expire: lambda = P(would otherwise use it)
    free_quota, // sunk, rate-limited: lambda ~ 0
    subscription, // sunk, monthly reset: lambda ~ 0
};

pub const Bucket = struct {
    id: []const u8,
    provider: []const u8,
    kind: Kind,
    granted_usd: ?f64 = null,
    expires_at: ?[]const u8 = null,
    reset: []const u8 = "none",
    overage_allowed: bool = false,
    daily_requests: ?u64 = null,
    enabled: bool = true,
    note: []const u8 = "",
};

pub const BucketRule = struct {
    provider: []const u8,
    id_prefix: []const u8 = "",
    bucket: []const u8,
};

pub const ClassBars = struct {
    trivial: u8 = 55,
    code: u8 = 70,
    hard: u8 = 80,
    plan: u8 = 88,
};

pub const LambdaOverrides = struct {
    cash: f64 = 1.0,
    free_quota: f64 = 0.02,
    subscription: f64 = 0.10,
    prepaid_no_expiry: f64 = 0.90,
};

pub const Registry = struct {
    buckets: []const Bucket = &.{},
    bucket_rules: []const BucketRule = &.{},
    class_bars: ClassBars = .{},
    head_bar: u8 = 90,
    lambda_overrides: LambdaOverrides = .{},
    warn_thresholds: []const u8 = &.{},
    drain_threshold: u8 = 90,
    bedrock_guardrail_alert_pct: u8 = 80,

    pub fn bucket(self: *const Registry, id: []const u8) ?*const Bucket {
        for (self.buckets) |*b| {
            if (std.mem.eql(u8, b.id, id)) return b;
        }
        return null;
    }
};

pub const BucketState = struct {
    id: []const u8,
    spent_usd: f64 = 0,
    spent_7d_usd: f64 = 0,
};

pub const Observed = struct {
    model: []const u8,
    remaining: ?u64 = null,
    limit: ?u64 = null,
    reset_at: i64 = 0,
};

pub const Event = struct {
    ts: i64 = 0,
    bucket: []const u8 = "",
    model: []const u8 = "",
    class: []const u8 = "",
    in_tok: u64 = 0,
    out_tok: u64 = 0,
    cost: f64 = 0,
};

/// A computed shadow price (the LP dual) for one bucket.
pub const LambdaEntry = struct {
    bucket: []const u8,
    lambda: f64 = 0,
    usage_usd: f64 = 0,
    remaining_usd: ?f64 = null,
    binding: bool = false,
};

/// A user-chosen model that overrides cost-based routing (set by the picker).
/// Honoured only while the model is still viable, so the router remains a safety net.
pub const Pin = struct {
    ref: []const u8 = "",
    provider: []const u8 = "",
    set_at: i64 = 0,
    note: []const u8 = "",
};

/// Shadow prices produced by `router rebalance`, consumed by the policy engine.
pub const LambdaSet = struct {
    computed_at: i64 = 0,
    source: []const u8 = "",
    ttl_seconds: i64 = 86400,
    demand_events: f64 = 0,
    entries: []const LambdaEntry = &.{},

    /// The lambda for `id`, or null if absent or stale.
    pub fn get(self: *const LambdaSet, id: []const u8, now: i64) ?f64 {
        if (self.ttl_seconds > 0 and now - self.computed_at > self.ttl_seconds) return null;
        for (self.entries) |e| {
            if (std.mem.eql(u8, e.bucket, id)) return e.lambda;
        }
        return null;
    }
};

pub const Ledger = struct {
    updated_at: i64 = 0,
    buckets: []const BucketState = &.{},
    observed: []const Observed = &.{},
    events: []const Event = &.{},

    pub fn state(self: *const Ledger, id: []const u8) BucketState {
        for (self.buckets) |s| {
            if (std.mem.eql(u8, s.id, id)) return s;
        }
        return .{ .id = id };
    }
};

/// Read + parse a JSON file into T. Caller owns the arena; nothing is freed.
pub fn readJson(comptime T: type, allocator: std.mem.Allocator, io: std.Io, path: []const u8) !T {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, std.Io.Limit.limited(64 << 20));
    const parsed = try std.json.parseFromSlice(T, allocator, bytes, .{ .ignore_unknown_fields = true });
    return parsed.value;
}

pub fn readJsonOr(comptime T: type, allocator: std.mem.Allocator, io: std.Io, path: []const u8, default: T) T {
    return readJson(T, allocator, io, path) catch default;
}

/// Serialize `value` and write it to `path`, creating parent dirs as needed.
pub fn writeJson(allocator: std.mem.Allocator, io: std.Io, path: []const u8, value: anytype) !void {
    const bytes = try std.json.Stringify.valueAlloc(allocator, value, .{});
    if (std.fs.path.dirname(path)) |dir| {
        try std.Io.Dir.cwd().createDirPath(io, dir);
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
}

test "bucket lookup finds a known bucket and misses an unknown one" {
    const buckets = [_]Bucket{
        .{ .id = "a", .provider = "p", .kind = .cash },
        .{ .id = "b", .provider = "p", .kind = .prepaid_credit },
    };
    const reg = Registry{ .buckets = &buckets };
    try std.testing.expect(reg.bucket("b") != null);
    try std.testing.expect(reg.bucket("zzz") == null);
}

test "ledger state defaults to zero for an unseen bucket" {
    const led = Ledger{};
    const st = led.state("nope");
    try std.testing.expectEqual(@as(f64, 0), st.spent_usd);
}
