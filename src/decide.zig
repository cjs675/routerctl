//! The pick decision, shared by the CLI and the daemon so the two can never
//! disagree about what the router chose or what it reports.
const std = @import("std");
const cat = @import("catalog.zig");
const core = @import("core.zig");
const policy = @import("policy.zig");

pub const PickJson = struct {
    command: []const u8,
    task_class: []const u8,
    ref: []const u8,
    provider: []const u8,
    bucket: []const u8,
    kind: []const u8,
    capability: u8,
    bar: u8,
    lambda: f64,
    cash_cost_usd: f64,
    effective_cost_usd: f64,
    price_known: bool,
    warn_level: u8,
    warn_pct: ?f64,
    pinned: bool = false,
    swapped: bool = false,
    swap_reason: []const u8 = "none",
    prev_ref: []const u8 = "",
    session_turns: u64 = 0,
    /// Service tier this decision was priced at, and the multiplier actually
    /// applied (1.0 unless the chosen provider offers the tier).
    tier: []const u8 = "standard",
    tier_multiplier: f64 = 1.0,
};

pub const Options = struct {
    est_in: ?f64 = null,
    est_out: ?f64 = null,
    auto: bool = false, // ignore the pin
    fresh: bool = false, // ignore session affinity
    /// Service tier to price for. Non-standard tiers are for deferrable,
    /// non-interactive work; see docs/design.md.
    tier: cat.Tier = .standard,
};

pub const Outcome = struct {
    choice: policy.Choice,
    json: []const u8,
    class: core.TaskClass,
    task: []const u8,
    tier: cat.Tier,
    pinned: bool,
    swapped: bool,
    reason: []const u8,
    prev_ref: []const u8,
    session_turns: u64,
    session: cat.Session,
};

/// An explicit pin wins unless `--auto`; it is ignored once its bucket is spent.
pub fn resolvePin(pin: cat.Pin, mf: cat.ModelsFile, reg: *const cat.Registry, led: *const cat.Ledger, now: i64, est: policy.Est, tier: cat.Tier) ?policy.Choice {
    if (pin.ref.len == 0) return null;
    for (mf.models) |*m| {
        if (!std.mem.eql(u8, m.ref, pin.ref)) continue;
        const b = reg.bucket(m.bucket) orelse return null;
        const st = led.state(m.bucket);
        if (!policy.viable(b, st)) return null;
        const lam = policy.lambdaOf(b, st, now, reg.lambda_overrides, null);
        const mul = reg.tierMultiplier(m.provider, tier);
        return .{
            .model = m,
            .bucket = b,
            .lambda = lam,
            .cost = policy.effectiveCost(m.*, lam, est, mul),
            .cash = policy.tieredCashCost(m.*, est, mul),
            .bar = 0,
            .tier_mul = mul,
        };
    }
    return null;
}

fn warnOf(reg: *const cat.Registry, led: *const cat.Ledger, b: *const cat.Bucket, now: i64) struct { level: u8, pct: ?f64 } {
    const pct = policy.utilization(reg, led, b, now);
    return .{ .level = if (pct) |p| policy.warnLevel(reg, p) else 0, .pct = pct };
}

/// Decide this turn's model and persist the session. Returns null when nothing
/// clears the bar. Writes `data/session.json` so the CLI and daemon behave alike.
pub fn decide(
    arena: std.mem.Allocator,
    io: std.Io,
    mf: cat.ModelsFile,
    reg: cat.Registry,
    led: cat.Ledger,
    isession: cat.Session,
    now: i64,
    lset: ?*const cat.LambdaSet,
    pin: cat.Pin,
    task: []const u8,
    opts: Options,
) !?Outcome {
    const class = core.classify(task);
    var est = policy.Est.forPrompt(task);
    if (opts.est_in) |v| est.in_tokens = v;
    if (opts.est_out) |v| est.out_tokens = v;

    const common = PickJson{
        .command = "pick",
        .task_class = class.toString(),
        .ref = undefined,
        .provider = undefined,
        .bucket = undefined,
        .kind = undefined,
        .capability = 0,
        .bar = 0,
        .lambda = 0,
        .cash_cost_usd = 0,
        .effective_cost_usd = 0,
        .price_known = true,
        .warn_level = 0,
        .warn_pct = null,
        .tier = opts.tier.toString(),
    };

    // 1) an explicit pin
    if (!opts.auto) {
        if (resolvePin(pin, mf, &reg, &led, now, est, opts.tier)) |choice| {
            const w = warnOf(&reg, &led, choice.bucket, now);
            var obj = common;
            obj.ref = choice.model.ref;
            obj.provider = choice.model.provider;
            obj.bucket = choice.bucket.id;
            obj.kind = @tagName(choice.bucket.kind);
            obj.capability = choice.model.cap;
            obj.bar = choice.bar;
            obj.lambda = choice.lambda;
            obj.cash_cost_usd = choice.cash;
            obj.effective_cost_usd = choice.cost.v;
            obj.price_known = choice.model.price_known;
            obj.warn_level = w.level;
            obj.warn_pct = w.pct;
            obj.pinned = true;
            obj.session_turns = isession.turns;
            obj.tier_multiplier = choice.tier_mul;
            return .{
                .choice = choice,
                .json = try std.json.Stringify.valueAlloc(arena, obj, .{}),
                .class = class,
                .task = task,
                .tier = opts.tier,
                .pinned = true,
                .swapped = false,
                .reason = "none",
                .prev_ref = "",
                .session_turns = isession.turns,
                .session = isession,
            };
        }
    }

    // 2) session affinity, with a graceful swap
    const current = if (opts.fresh) "" else isession.ref;
    const idle: ?i64 = if (isession.updated_at > 0) now - isession.updated_at else null;
    const c = policy.Constraints{
        .class = class,
        .est = est,
        .bar = policy.barFor(class, &reg),
        .require_fit = true,
        .idle_seconds = idle,
        .tier = opts.tier,
    };
    const p = (try policy.planTurn(arena, mf.models, &reg, &led, now, lset, current, c)) orelse return null;

    const same = std.mem.eql(u8, p.choice.model.ref, isession.ref);
    const next_session = cat.Session{
        .ref = p.choice.model.ref,
        .provider = p.choice.model.provider,
        .started_at = if (same) isession.started_at else now,
        .updated_at = now,
        .turns = if (same) isession.turns + 1 else 1,
    };
    try cat.writeJson(arena, io, cat.Paths.session, next_session);

    const leaving = p.action == .swap and current.len > 0;
    const w = warnOf(&reg, &led, p.choice.bucket, now);
    var obj = common;
    obj.ref = p.choice.model.ref;
    obj.provider = p.choice.model.provider;
    obj.bucket = p.choice.bucket.id;
    obj.kind = @tagName(p.choice.bucket.kind);
    obj.capability = p.choice.model.cap;
    obj.bar = p.choice.bar;
    obj.lambda = p.choice.lambda;
    obj.cash_cost_usd = p.choice.cash;
    obj.effective_cost_usd = p.choice.cost.v;
    obj.price_known = p.choice.model.price_known;
    obj.warn_level = w.level;
    obj.warn_pct = w.pct;
    obj.swapped = leaving;
    obj.swap_reason = if (leaving) p.reason.toString() else "none";
    obj.prev_ref = if (leaving) isession.ref else "";
    obj.session_turns = next_session.turns;
    obj.tier_multiplier = p.choice.tier_mul;

    return .{
        .choice = p.choice,
        .json = try std.json.Stringify.valueAlloc(arena, obj, .{}),
        .class = class,
        .task = task,
        .tier = opts.tier,
        .pinned = false,
        .swapped = leaving,
        .reason = if (leaving) p.reason.toString() else "none",
        .prev_ref = if (leaving) isession.ref else "",
        .session_turns = next_session.turns,
        .session = next_session,
    };
}

/// Human-readable rendering, matching the CLI's `pick`.
pub fn printHuman(out: Outcome, reg: *const cat.Registry, led: *const cat.Ledger, now: i64) void {
    const ch = out.choice;
    std.debug.print("\nTASK [{s}] \"{s}\"\n", .{ out.class.toString(), out.task });
    std.debug.print("  model       {s}{s}\n", .{ ch.model.ref, if (out.pinned) "   [pinned]" else "" });
    std.debug.print("  bucket      {s}  ({s})\n", .{ ch.bucket.id, @tagName(ch.bucket.kind) });
    std.debug.print("  capability  {d}  (bar {d})\n", .{ ch.model.cap, ch.bar });
    std.debug.print("  lambda      {d:.3}\n", .{ch.lambda});
    std.debug.print("  cash cost   ~${d:.6}\n", .{ch.cash});
    std.debug.print("  effective   ~${d:.6}\n", .{ch.cost.v});
    if (out.tier != .standard) {
        const offered = reg.offersFlex(ch.model.provider);
        std.debug.print("  tier        {s}  x{d:.2}{s}\n", .{
            out.tier.toString(),
            ch.tier_mul,
            if (offered) "" else "   (provider has no flex tier: full price)",
        });
    }
    if (!ch.model.price_known) std.debug.print("  ! price is ESTIMATED ({s})\n", .{ch.model.source});
    if (out.swapped and !std.mem.eql(u8, out.reason, "none")) {
        std.debug.print("  swapped     from {s}  ({s})\n", .{ out.prev_ref, out.reason });
    }
    if (policy.utilization(reg, led, ch.bucket, now)) |pct| {
        if (policy.warnLevel(reg, pct) > 0) {
            std.debug.print("  ! bucket {s} at {d:.1}% (warn {d}%)\n", .{ ch.bucket.id, pct, policy.warnLevel(reg, pct) });
        }
    }
}
