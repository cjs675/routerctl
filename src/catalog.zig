//! Catalog: typed views over the JSON produced by tools/build_catalog.py,
//! plus the runtime ledger. Everything is loaded through an arena allocator,
//! so no explicit frees are needed.
const std = @import("std");

pub const Paths = struct {
    pub const models = "catalog/models.json";
    pub const registry = "catalog/buckets.json";
    pub const ledger = "data/ledger.json";
    pub const log = "data/log.ndjson";
    pub const snapshot = "data/ledger.snapshot.json";
    pub const lambdas = "data/lambdas.json";
    pub const pin = "data/pin.json";
    pub const session = "data/session.json";
    pub const profile = "data/profile.json";
    pub const manual = "catalog/manual.json";
    pub const queue = "data/queue.ndjson";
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
    /// Fraction of the input price paid for tokens already in the provider's
    /// prompt cache. 1.0 means the provider does not cache (or we have no
    /// figure), so cache-aware routing has nothing to weigh.
    cache_read: f64 = 1.0,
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

/// Which service tier a request may use. `flex` and `batch` are the deferrable,
/// non-interactive tiers: cheaper, but asynchronous, so only for work that can
/// be time-shifted (overnight jobs, bulk summaries, test triage).
pub const Tier = enum {
    standard,
    flex,
    batch,

    pub fn toString(self: Tier) []const u8 {
        return @tagName(self);
    }

    pub fn fromString(s: []const u8) ?Tier {
        if (std.mem.eql(u8, s, "standard")) return .standard;
        if (std.mem.eql(u8, s, "flex")) return .flex;
        if (std.mem.eql(u8, s, "batch")) return .batch;
        return null;
    }
};

/// Tier multipliers from `tiers` in catalog/buckets.json: what a tier costs
/// relative to standard list price.
pub const TierRates = struct {
    standard: f64 = 1.0,
    flex: f64 = 0.5,
    batch: f64 = 0.5,

    pub fn of(self: TierRates, t: Tier) f64 {
        return switch (t) {
            .standard => self.standard,
            .flex => self.flex,
            .batch => self.batch,
        };
    }
};

/// One entry of `providers` in catalog/buckets.json. Only what the engine needs
/// is modelled; the rest is ignored.
pub const Provider = struct {
    kind: []const u8 = "",
    /// True when this provider really offers a deferrable flex/batch tier. This
    /// is what makes the tier multiplier per-provider rather than global.
    flex: bool = false,
};

/// Scheduling settings for the deferrable-work queue (`queue` in
/// catalog/buckets.json).
pub const QueueConfig = struct {
    /// The off-peak window in which the batch tier is dispatched, as hours in
    /// local time. The engine only has epoch seconds and no timezone database, so
    /// local time is UTC plus `utc_offset_hours` -- set that to your offset and
    /// the window means what you think it means. Start equal to end means
    /// "always open", i.e. no window.
    batch_window_start_hour: u8 = 22,
    batch_window_end_hour: u8 = 6,
    /// Your UTC offset in hours, so the window is not silently UTC-only.
    utc_offset_hours: i32 = 0,
    /// Head-room kept before a job's deadline when deciding whether it can afford
    /// to wait for the window. A deadline beats a discount.
    deadline_slack_seconds: u32 = 1800,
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
    /// Providers by name, from `providers` in catalog/buckets.json.
    providers: std.json.ArrayHashMap(Provider) = .{},
    /// Tier multipliers, from `tiers` in catalog/buckets.json.
    tiers: TierRates = .{},
    /// Deferrable-work scheduling, from `queue` in catalog/buckets.json.
    queue: QueueConfig = .{},
    class_bars: ClassBars = .{},
    head_bar: u8 = 90,
    lambda_overrides: LambdaOverrides = .{},
    warn_thresholds: []const u8 = &.{},
    drain_threshold: u8 = 90,
    bedrock_guardrail_alert_pct: u8 = 80,
    /// How long a provider's prompt cache is assumed to stay warm. Affinity is
    /// dropped once a session has been idle longer than this.
    cache_ttl_seconds: i64 = 300,

    pub fn bucket(self: *const Registry, id: []const u8) ?*const Bucket {
        for (self.buckets) |*b| {
            if (std.mem.eql(u8, b.id, id)) return b;
        }
        return null;
    }

    /// True when the provider declares a deferrable flex/batch tier.
    pub fn offersFlex(self: *const Registry, provider: []const u8) bool {
        const p = self.providers.map.get(provider) orelse return false;
        return p.flex;
    }

    /// Price multiplier for routing `provider`'s models at `tier`.
    ///
    /// Deliberately PER PROVIDER. A multiplier applied to every candidate scales
    /// them all by the same factor, so it cannot change the ranking: a global
    /// tier multiplier is a no-op for routing. Only a provider that really offers
    /// the tier is discounted, which is what lets a flex-capable model overtake a
    /// cheaper rival that has no flex tier -- and what stops us from pricing a
    /// discount we cannot actually buy.
    pub fn tierMultiplier(self: *const Registry, provider: []const u8, tier: Tier) f64 {
        if (tier == .standard) return 1.0;
        if (!self.offersFlex(provider)) return 1.0;
        return self.tiers.of(tier);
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
    /// Input tokens the provider billed as a cache read, when it reports them.
    cached_tok: u64 = 0,
};

pub const ArchivedSpend = struct {
    bucket: []const u8,
    spent_usd: f64 = 0,
};

/// Compaction output: totals for events older than the retention window, plus
/// the last known observations. Lets reads stay small as the log grows.
pub const Snapshot = struct {
    archived: []const ArchivedSpend = &.{},
    observed: []const Observed = &.{},
    compacted_at: i64 = 0,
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

// ---------------------------------------------------------------------------
// Append-only ledger log
//
// `record` / `observe` append one JSON line under an exclusive file lock, so a
// write is O(1) and concurrent processes cannot lose each other's records. The
// `Ledger` the policy consumes is folded from the log when it is read.
// ---------------------------------------------------------------------------

/// Events older than this still count toward the totals but are dropped from the
/// in-memory `events` slice (rebalance only needs recent demand).
pub const event_window_days: i64 = 14;

pub const LogRecord = struct {
    t: []const u8 = "", // "e" = event, "o" = observe
    ts: i64 = 0,
    bucket: []const u8 = "",
    model: []const u8 = "",
    class: []const u8 = "",
    in_tok: u64 = 0,
    out_tok: u64 = 0,
    cost: f64 = 0,
    remaining: ?u64 = null,
    limit: ?u64 = null,
    reset_at: i64 = 0,
    cached_tok: u64 = 0,
};

fn exists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

/// Append one JSON value as a line: locked, then seek to end. O(1), race-free.
/// Shared by the spend ledger and the deferrable-work queue, which both keep
/// append-only logs folded on read.
pub fn appendLine(allocator: std.mem.Allocator, io: std.Io, path: []const u8, value: anytype) !void {
    const line = try std.json.Stringify.valueAlloc(allocator, value, .{});
    const dir = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |d| try dir.createDirPath(io, d);
    const f = try dir.createFile(io, path, .{ .truncate = false, .lock = .exclusive });
    defer f.close(io);
    const size = (try f.stat(io)).size;
    var buf: [8192]u8 = undefined;
    var w = f.writer(io, &buf);
    try w.seekTo(size);
    try w.interface.writeAll(line);
    try w.interface.writeAll("\n");
    try w.flush();
}

/// Append one ledger record as a line: locked, then seek to end. O(1), race-free.
pub fn appendRecord(allocator: std.mem.Allocator, io: std.Io, path: []const u8, rec: LogRecord) !void {
    try appendLine(allocator, io, path, rec);
}

fn addCost(states: *std.ArrayList(BucketState), allocator: std.mem.Allocator, id: []const u8, cost: f64, recent: bool) !void {
    for (states.items) |*s| {
        if (std.mem.eql(u8, s.id, id)) {
            s.spent_usd += cost;
            if (recent) s.spent_7d_usd += cost;
            return;
        }
    }
    try states.append(allocator, .{
        .id = id,
        .spent_usd = cost,
        .spent_7d_usd = if (recent) cost else 0,
    });
}

/// Fold the log (+ a one-time migration of the old data/ledger.json) into the
/// view the policy engine consumes.
pub fn loadLog(allocator: std.mem.Allocator, io: std.Io, log_path: []const u8, legacy_path: []const u8, snapshot_path: []const u8, now: i64) !Ledger {
    if (!exists(io, log_path)) {
        if (readJson(Ledger, allocator, io, legacy_path)) |old| {
            for (old.events) |e| {
                try appendRecord(allocator, io, log_path, .{
                    .t = "e", .ts = e.ts, .bucket = e.bucket, .model = e.model,
                    .class = e.class, .in_tok = e.in_tok, .out_tok = e.out_tok, .cost = e.cost,
                });
            }
            for (old.observed) |o| {
                try appendRecord(allocator, io, log_path, .{
                    .t = "o", .ts = now, .model = o.model,
                    .remaining = o.remaining, .limit = o.limit, .reset_at = o.reset_at,
                });
            }
        } else |_| {}
    }

    var states = std.ArrayList(BucketState).empty;
    var observed = std.ArrayList(Observed).empty;

    // Seed from the last compaction: those events are older than the retention
    // window, so they count toward the totals but contribute nothing to spent_7d.
    if (readJson(Snapshot, allocator, io, snapshot_path)) |snap| {
        for (snap.archived) |a| {
            try states.append(allocator, .{ .id = a.bucket, .spent_usd = a.spent_usd });
        }
        for (snap.observed) |o| {
            try observed.append(allocator, .{ .model = o.model, .remaining = o.remaining, .limit = o.limit, .reset_at = o.reset_at });
        }
    } else |_| {}

    const bytes = std.Io.Dir.cwd().readFileAlloc(io, log_path, allocator, std.Io.Limit.limited(256 << 20)) catch return .{
        .updated_at = now,
        .buckets = states.items,
        .observed = observed.items,
    };

    var events = std.ArrayList(Event).empty;

    const cutoff = now - event_window_days * 86400;
    const week_ago = now - 7 * 86400;

    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        const parsed = std.json.parseFromSlice(LogRecord, allocator, line, .{ .ignore_unknown_fields = true }) catch continue;
        const r = parsed.value;
        if (std.mem.eql(u8, r.t, "e")) {
            try addCost(&states, allocator, r.bucket, r.cost, r.ts >= week_ago);
            if (r.ts >= cutoff) {
                try events.append(allocator, .{
                    .ts = r.ts, .bucket = r.bucket, .model = r.model, .class = r.class,
                    .in_tok = r.in_tok, .out_tok = r.out_tok, .cost = r.cost,
                    .cached_tok = r.cached_tok,
                });
            }
        } else if (std.mem.eql(u8, r.t, "o")) {
            var found = false;
            for (observed.items) |*o| {
                if (std.mem.eql(u8, o.model, r.model)) {
                    o.remaining = r.remaining;
                    o.limit = r.limit;
                    o.reset_at = r.reset_at;
                    found = true;
                    break;
                }
            }
            if (!found) try observed.append(allocator, .{
                .model = r.model, .remaining = r.remaining, .limit = r.limit, .reset_at = r.reset_at,
            });
        }
    }

    return .{
        .updated_at = now,
        .buckets = states.items,
        .observed = observed.items,
        .events = events.items,
    };
}

fn addArchived(list: *std.ArrayList(ArchivedSpend), allocator: std.mem.Allocator, bucket: []const u8, cost: f64) !void {
    for (list.items) |*a| {
        if (std.mem.eql(u8, a.bucket, bucket)) {
            a.spent_usd += cost;
            return;
        }
    }
    try list.append(allocator, .{ .bucket = bucket, .spent_usd = cost });
}

fn upsertObserved(list: *std.ArrayList(Observed), allocator: std.mem.Allocator, r: LogRecord) !void {
    for (list.items) |*o| {
        if (std.mem.eql(u8, o.model, r.model)) {
            o.remaining = r.remaining;
            o.limit = r.limit;
            o.reset_at = r.reset_at;
            return;
        }
    }
    try list.append(allocator, .{
        .model = r.model, .remaining = r.remaining, .limit = r.limit, .reset_at = r.reset_at,
    });
}

pub const Compaction = struct {
    folded: usize = 0,
    kept: usize = 0,
    buckets: usize = 0,
};

/// Fold events older than `keep_days` into the snapshot and drop them from the
/// log, so reads stop growing. Totals are unchanged by construction.
pub fn compact(allocator: std.mem.Allocator, io: std.Io, log_path: []const u8, snapshot_path: []const u8, now: i64, keep_days: i64) !Compaction {
    const before = readJson(Snapshot, allocator, io, snapshot_path) catch Snapshot{};

    var archived = std.ArrayList(ArchivedSpend).empty;
    for (before.archived) |a| {
        try archived.append(allocator, .{ .bucket = a.bucket, .spent_usd = a.spent_usd });
    }
    var observed = std.ArrayList(Observed).empty;
    for (before.observed) |o| {
        try observed.append(allocator, .{ .model = o.model, .remaining = o.remaining, .limit = o.limit, .reset_at = o.reset_at });
    }

    const bytes = std.Io.Dir.cwd().readFileAlloc(io, log_path, allocator, std.Io.Limit.limited(256 << 20)) catch return .{};

    const cutoff = now - keep_days * 86400;
    var keep = std.ArrayList(u8).empty;
    var folded: usize = 0;
    var kept: usize = 0;

    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        const parsed = std.json.parseFromSlice(LogRecord, allocator, line, .{ .ignore_unknown_fields = true }) catch continue;
        const r = parsed.value;
        if (std.mem.eql(u8, r.t, "e") and r.ts < cutoff) {
            try addArchived(&archived, allocator, r.bucket, r.cost);
            folded += 1;
            continue;
        }
        if (std.mem.eql(u8, r.t, "o")) {
            // observations are tiny and latest-wins; they live in the snapshot
            try upsertObserved(&observed, allocator, r);
        }
        try keep.appendSlice(allocator, line);
        try keep.append(allocator, '\n');
        kept += 1;
    }

    try writeJson(allocator, io, snapshot_path, Snapshot{
        .archived = archived.items,
        .observed = observed.items,
        .compacted_at = now,
    });

    // Rewrite the log under the same lock writers take, so a concurrent record
    // cannot be lost mid-compaction.
    const f = try std.Io.Dir.cwd().createFile(io, log_path, .{ .truncate = true, .lock = .exclusive });
    defer f.close(io);
    var buf: [8192]u8 = undefined;
    var w = f.writer(io, &buf);
    try w.interface.writeAll(keep.items);
    try w.flush();

    return .{ .folded = folded, .kept = kept, .buckets = archived.items.len };
}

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

// ---------------------------------------------------------------------------
// Service tiers
// ---------------------------------------------------------------------------

test "Tier round-trips through its string form" {
    for ([_]Tier{ .standard, .flex, .batch }) |t| {
        try std.testing.expectEqual(t, Tier.fromString(t.toString()).?);
    }
    try std.testing.expect(Tier.fromString("express") == null);
}

test "the tier multiplier is per provider, not global" {
    var providers: std.json.ArrayHashMap(Provider) = .{};
    try providers.map.put(std.testing.allocator, "flexible", .{ .kind = "direct", .flex = true });
    try providers.map.put(std.testing.allocator, "rigid", .{ .kind = "direct", .flex = false });
    defer providers.map.deinit(std.testing.allocator);

    const reg = Registry{ .providers = providers, .tiers = .{ .flex = 0.5, .batch = 0.4 } };

    // A provider that offers the tier is discounted.
    try std.testing.expectEqual(@as(f64, 0.5), reg.tierMultiplier("flexible", .flex));
    try std.testing.expectEqual(@as(f64, 0.4), reg.tierMultiplier("flexible", .batch));
    // One that does not is priced at full list, whatever the tier says.
    try std.testing.expectEqual(@as(f64, 1.0), reg.tierMultiplier("rigid", .flex));
    try std.testing.expectEqual(@as(f64, 1.0), reg.tierMultiplier("rigid", .batch));
    // An unknown provider is never discounted.
    try std.testing.expectEqual(@as(f64, 1.0), reg.tierMultiplier("ghost", .flex));
    // Standard is always a no-op, so nothing changes when no tier is asked for.
    try std.testing.expectEqual(@as(f64, 1.0), reg.tierMultiplier("flexible", .standard));
}

// ---------------------------------------------------------------------------
// Append-only log
// ---------------------------------------------------------------------------

test "log: appends fold into bucket totals and observations" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const path = ".zig-cache/test-log-fold.ndjson";
    std.Io.Dir.cwd().deleteFile(io, path) catch {};
    defer std.Io.Dir.cwd().deleteFile(io, path) catch {};

    try appendRecord(allocator, io, path, .{ .t = "e", .ts = 1000, .bucket = "a", .model = "m1", .cost = 1.5 });
    try appendRecord(allocator, io, path, .{ .t = "e", .ts = 2000, .bucket = "a", .model = "m1", .cost = 0.5 });
    try appendRecord(allocator, io, path, .{ .t = "e", .ts = 3000, .bucket = "b", .model = "m2", .cost = 2.0 });
    try appendRecord(allocator, io, path, .{ .t = "o", .ts = 3000, .model = "m2", .remaining = 7, .limit = 50 });

    const led = try loadLog(allocator, io, path, ".zig-cache/does-not-exist.json", ".zig-cache/no-snap.json", 3000);
    try std.testing.expectEqual(@as(usize, 3), led.events.len);
    try std.testing.expectEqual(@as(f64, 2.0), led.state("a").spent_usd);
    try std.testing.expectEqual(@as(f64, 2.0), led.state("b").spent_usd);
    try std.testing.expectEqual(@as(f64, 4.0), led.state("a").spent_usd + led.state("b").spent_usd);
    try std.testing.expectEqual(@as(usize, 1), led.observed.len);
    try std.testing.expectEqual(@as(?u64, 7), led.observed[0].remaining);
}

test "log: the latest observation for a model wins" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const path = ".zig-cache/test-log-observe.ndjson";
    std.Io.Dir.cwd().deleteFile(io, path) catch {};
    defer std.Io.Dir.cwd().deleteFile(io, path) catch {};

    try appendRecord(allocator, io, path, .{ .t = "o", .ts = 1, .model = "m", .remaining = 7, .limit = 50 });
    try appendRecord(allocator, io, path, .{ .t = "o", .ts = 2, .model = "m", .remaining = 3, .limit = 50 });

    const led = try loadLog(allocator, io, path, ".zig-cache/does-not-exist.json", ".zig-cache/no-snap.json", 2);
    try std.testing.expectEqual(@as(usize, 1), led.observed.len);
    try std.testing.expectEqual(@as(?u64, 3), led.observed[0].remaining);
}

test "log: migrates a legacy ledger.json once" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const log = ".zig-cache/test-log-migrate.ndjson";
    const legacy = ".zig-cache/test-log-migrate.json";
    std.Io.Dir.cwd().deleteFile(io, log) catch {};
    defer {
        std.Io.Dir.cwd().deleteFile(io, log) catch {};
        std.Io.Dir.cwd().deleteFile(io, legacy) catch {};
    }

    try writeJson(allocator, io, legacy, Ledger{
        .buckets = &.{.{ .id = "a", .spent_usd = 0.25 }},
        .events = &.{.{ .ts = 10, .bucket = "a", .model = "m", .class = "code", .cost = 0.25 }},
        .observed = &.{.{ .model = "m", .remaining = 9, .limit = 50 }},
    });

    const led = try loadLog(allocator, io, log, legacy, ".zig-cache/no-snap.json", 100);
    try std.testing.expect(exists(io, log)); // migrated into the log
    try std.testing.expectEqual(@as(f64, 0.25), led.state("a").spent_usd);
    try std.testing.expectEqual(@as(usize, 1), led.observed.len);
}

test "compaction preserves the totals the policy sees" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const log = ".zig-cache/test-compact.ndjson";
    const snap = ".zig-cache/test-compact.snap.json";
    std.Io.Dir.cwd().deleteFile(io, log) catch {};
    std.Io.Dir.cwd().deleteFile(io, snap) catch {};
    defer {
        std.Io.Dir.cwd().deleteFile(io, log) catch {};
        std.Io.Dir.cwd().deleteFile(io, snap) catch {};
    }

    const now: i64 = 1_000_000_000;
    const old = now - 20 * 86400; // outside the retention window
    const recent = now - 2 * 86400;

    try appendRecord(allocator, io, log, .{ .t = "e", .ts = old, .bucket = "a", .cost = 1.0 });
    try appendRecord(allocator, io, log, .{ .t = "e", .ts = old + 1, .bucket = "b", .cost = 2.0 });
    try appendRecord(allocator, io, log, .{ .t = "e", .ts = recent, .bucket = "a", .cost = 0.5 });
    try appendRecord(allocator, io, log, .{ .t = "o", .ts = recent, .model = "m", .remaining = 4, .limit = 50 });

    const before = try loadLog(allocator, io, log, ".zig-cache/none.json", snap, now);
    const a_before = before.state("a").spent_usd;
    const b_before = before.state("b").spent_usd;

    const c = try compact(allocator, io, log, snap, now, event_window_days);
    try std.testing.expectEqual(@as(usize, 2), c.folded); // the two old events
    try std.testing.expectEqual(@as(usize, 2), c.kept); // recent event + observation

    // Same totals, now partly coming from the snapshot.
    const after = try loadLog(allocator, io, log, ".zig-cache/none.json", snap, now);
    try std.testing.expectEqual(a_before, after.state("a").spent_usd);
    try std.testing.expectEqual(b_before, after.state("b").spent_usd);
    try std.testing.expectEqual(@as(f64, 1.5), after.state("a").spent_usd);
    try std.testing.expectEqual(@as(f64, 2.0), after.state("b").spent_usd);
    try std.testing.expectEqual(@as(usize, 1), after.observed.len);
    try std.testing.expectEqual(@as(?u64, 4), after.observed[0].remaining);
}
