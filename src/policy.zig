//! Policy: the pure, side-effect-free core.
//!
//! ## The optimization
//!
//! Routing is a min-cost allocation LP. Let `x_{k,m}` be the amount of class-k
//! work sent to model m, `p_m` its price/token, `b(m)` its funding bucket, and
//! `B_j` the remaining budget of bucket j:
//!
//!     minimize   sum_{k,m : cash}  x_{k,m} p_m                 (real cash spent)
//!     s.t.       sum_m x_{k,m} = D_k            for every class k   (dual v_k)
//!                sum_{k,m in j} x_{k,m} p_m <= B_j  for every bucket j (dual pi_j)
//!                x >= 0
//!
//! The dual variable `pi_j = d(min cash)/d B_j` is the SHADOW PRICE of bucket j.
//! Complementary slackness gives the routing rule for free:
//!
//!     bucket slack (not fully used)  =>  pi_j = 0   =>  its dollars are free, burn them
//!     pi_j > 0                       =>  bucket is binding (exhausted)
//!
//! The effective cost of routing to model m is therefore
//!
//!     c(m) = p_m * ( [cash] + pi_{b(m)} )          (per token)
//!
//! and picking the argmin per class is exactly our `effective_cost` ranking with
//! `lambda_b = [cash] + pi_b`. `rebalance()` solves for pi by dual ascent over
//! recent demand; the fallback heuristic is a crude analytic guess at the same pi.
const std = @import("std");
const cat = @import("catalog.zig");
const core = @import("core.zig");

/// Typed units. The compiler will not let you add a price to a token count.
pub const Usd = struct {
    v: f64,
    pub fn from(v: f64) Usd {
        return .{ .v = v };
    }
};
pub const PerMtok = f64; // USD per 1M tokens
pub const Tokens = f64;

pub const Est = struct {
    in_tokens: Tokens,
    out_tokens: Tokens,

    /// Cheap heuristic: ~4 chars/token plus a context allowance, ~1.5k out.
    pub fn forPrompt(text: []const u8) Est {
        const chars: f64 = @floatFromInt(text.len);
        return .{ .in_tokens = chars / 4.0 + 2000.0, .out_tokens = 1500.0 };
    }

    pub fn fixed(in_tokens: Tokens, out_tokens: Tokens) Est {
        return .{ .in_tokens = in_tokens, .out_tokens = out_tokens };
    }
};

pub const Choice = struct {
    model: *const cat.Model,
    bucket: *const cat.Bucket,
    lambda: f64,
    cost: Usd, // effective (lambda-weighted)
    cash: f64, // sticker cost, after the tier discount
    bar: u8,
    /// Price multiplier from the service tier actually available to this model's
    /// provider: 1.0 unless the provider offers the requested deferrable tier.
    tier_mul: f64 = 1.0,
};

pub const Constraints = struct {
    class: core.TaskClass,
    est: Est,
    bar: u8,
    require_fit: bool = true,
    /// Seconds since the session model was last used. A provider's prompt cache
    /// expires, so affinity is only worth holding while the prefix is plausibly
    /// warm. null means "assume warm".
    idle_seconds: ?i64 = null,
    /// Service tier to price for. `flex`/`batch` are the deferrable tiers: only
    /// providers that offer them are discounted, so this changes the routing and
    /// not merely the accounting.
    tier: cat.Tier = .standard,
};

pub fn nowSec(io: std.Io) i64 {
    return std.Io.Clock.real.now(io).toSeconds();
}

/// Howard Hinnant's days_from_civil. Days since 1970-01-01.
fn daysFromCivil(y_in: i64, m: i64, d: i64) i64 {
    const y = if (m <= 2) y_in - 1 else y_in;
    const era = @divFloor(if (y >= 0) y else y - 399, 400);
    const yoe = y - era * 400; // [0, 399]
    const mp = if (m > 2) m - 3 else m + 9;
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

/// Parse "YYYY-MM-DD" into days since epoch; null if malformed.
pub fn parseDateDays(s: []const u8) ?i64 {
    if (s.len < 10) return null;
    const y = std.fmt.parseInt(i64, s[0..4], 10) catch return null;
    const m = std.fmt.parseInt(i64, s[5..7], 10) catch return null;
    const d = std.fmt.parseInt(i64, s[8..10], 10) catch return null;
    return daysFromCivil(y, m, d);
}

/// Fallback heuristic shadow price (analytic guess at pi), in [0, 1].
pub fn lambda(b: *const cat.Bucket, st: cat.BucketState, now: i64, ov: cat.LambdaOverrides) f64 {
    switch (b.kind) {
        .cash => return ov.cash,
        .free_quota => return ov.free_quota,
        .subscription => return ov.subscription,
        .prepaid_credit => {
            const granted = b.granted_usd orelse return ov.prepaid_no_expiry;
            const remaining = granted - st.spent_usd;
            if (remaining <= 0) return 1.0; // exhausted
            const exp = b.expires_at orelse return ov.prepaid_no_expiry;
            const exp_days = parseDateDays(exp) orelse return ov.prepaid_no_expiry;
            const days_left: i64 = exp_days - @divFloor(now, 86400);
            if (days_left <= 0) return 1.0;
            const burn_per_day = st.spent_7d_usd / 7.0;
            const projected = burn_per_day * @as(f64, @floatFromInt(days_left));
            var p_use = projected / remaining;
            if (p_use < 0) p_use = 0;
            if (p_use > 1) p_use = 1;
            return p_use;
        },
    }
}

/// Shadow price for a bucket: prefer a freshly computed dual value, else the heuristic.
pub fn lambdaOf(
    b: *const cat.Bucket,
    st: cat.BucketState,
    now: i64,
    ov: cat.LambdaOverrides,
    lset: ?*const cat.LambdaSet,
) f64 {
    if (lset) |ls| {
        if (ls.get(b.id, now)) |l| return l;
    }
    return lambda(b, st, now, ov);
}

pub fn viable(b: *const cat.Bucket, st: cat.BucketState) bool {
    if (!b.enabled) return false;
    const g = b.granted_usd orelse return true; // unmetered (e.g. marketplace spend)
    return st.spent_usd < g;
}

pub fn cashCost(m: cat.Model, est: Est) f64 {
    return (est.in_tokens * m.in + est.out_tokens * m.out) / 1_000_000.0;
}

/// Sticker cost after the service-tier discount. `mul` comes from
/// `Registry.tierMultiplier`, which is 1.0 unless the model's provider really
/// offers the requested tier.
pub fn tieredCashCost(m: cat.Model, est: Est, mul: f64) f64 {
    return cashCost(m, est) * mul;
}

pub fn effectiveCost(m: cat.Model, lam: f64, est: Est, mul: f64) Usd {
    return Usd.from(tieredCashCost(m, est, mul) * lam);
}

pub fn barFor(class: core.TaskClass, reg: *const cat.Registry) u8 {
    return switch (class) {
        .trivial => reg.class_bars.trivial,
        .code => reg.class_bars.code,
        .hard => reg.class_bars.hard,
        .plan => reg.class_bars.plan,
    };
}

pub fn fits(m: cat.Model, class: core.TaskClass) bool {
    if (m.classes.len == 0) return true;
    const name = class.toString();
    for (m.classes) |c| {
        if (std.mem.eql(u8, c, name)) return true;
    }
    return false;
}

/// Every viable model meeting the capability bar, cheapest-effective first.
pub fn ranked(
    allocator: std.mem.Allocator,
    models: []const cat.Model,
    reg: *const cat.Registry,
    ledger: *const cat.Ledger,
    now: i64,
    lset: ?*const cat.LambdaSet,
    c: Constraints,
) ![]Choice {
    var list = std.ArrayList(Choice).empty;
    for (models) |*m| {
        if (m.cap < c.bar) continue;
        if (c.require_fit and !fits(m.*, c.class)) continue;
        const b = reg.bucket(m.bucket) orelse continue;
        const st = ledger.state(m.bucket);
        if (!viable(b, st)) continue;
        const lam = lambdaOf(b, st, now, reg.lambda_overrides, lset);
        // The tier discount is per provider: a provider with no flex tier keeps
        // full list price, so the discount cannot cancel out of the ranking.
        const mul = reg.tierMultiplier(m.provider, c.tier);
        const cost = effectiveCost(m.*, lam, c.est, mul);
        try list.append(allocator, .{
            .model = m,
            .bucket = b,
            .lambda = lam,
            .cost = cost,
            .cash = cashCost(m.*, c.est) * mul,
            .bar = c.bar,
            .tier_mul = mul,
        });
    }
    const items = list.items;
    std.mem.sort(Choice, items, {}, lessByCost);
    return items;
}

fn lessByCost(_: void, a: Choice, b: Choice) bool {
    // Primary: lowest effective (lambda-weighted) cost.
    if (a.cost.v != b.cost.v) return a.cost.v < b.cost.v;
    // Tie (common when every credit has lambda 0): spend the fewest raw dollars...
    if (a.cash != b.cash) return a.cash < b.cash;
    // ...then prefer the more capable model, then a stable lexical order.
    if (a.model.cap != b.model.cap) return a.model.cap > b.model.cap;
    return std.mem.lessThan(u8, a.model.ref, b.model.ref);
}

pub fn pick(
    allocator: std.mem.Allocator,
    models: []const cat.Model,
    reg: *const cat.Registry,
    ledger: *const cat.Ledger,
    now: i64,
    lset: ?*const cat.LambdaSet,
    c: Constraints,
) !?Choice {
    const r = try ranked(allocator, models, reg, ledger, now, lset, c);
    if (r.len == 0) return null;
    return r[0];
}

// ---------------------------------------------------------------------------
// Turn planning: session affinity + graceful swap before a quota runs out.
// ---------------------------------------------------------------------------

pub const TurnAction = enum { keep, swap };

pub const SwapReason = enum {
    none,
    new_session,
    draining,
    exhausted,
    below_bar,
    unavailable,
    cache_cold,
    cache_value,
    /// The session model is healthy, but a rival is simply cheaper and there is
    /// no warm cache worth protecting. No loyalty.
    cheaper,
    deferred,

    pub fn toString(self: SwapReason) []const u8 {
        return @tagName(self);
    }
};

/// Cost of the next turn on `m`. `warm` bills the prefix at the provider's
/// cached input rate; cold bills the whole prompt at full price, which is what
/// switching to a model without the cached prefix costs. `mul` is the service
/// tier multiplier for this model's provider (1.0 for standard).
pub fn turnCost(m: cat.Model, est: Est, lam: f64, warm: bool, mul: f64) f64 {
    const in_price = if (warm) m.in * m.cache_read else m.in;
    return ((est.in_tokens * in_price + est.out_tokens * m.out) / 1_000_000.0) * lam * mul;
}

pub const TurnPlan = struct {
    action: TurnAction,
    reason: SwapReason,
    choice: Choice,
    utilization_pct: ?f64,
    warn_level: u8,
    prev_ref: []const u8,
};

/// Decide this turn's model.
///
/// The default is the cheapest candidate: there is no loyalty to the session
/// model. Staying is right only when it is genuinely cheaper, which happens when
/// the prefix is already warm at the provider (a cache read is cheaper than
/// re-prefilling) or when the session model is simply the cheapest option anyway.
/// So the router does not churn for its own sake, but it will move the moment a
/// rival is cheaper -- including when a credit it is sitting on starts to drain.
pub fn planTurn(
    allocator: std.mem.Allocator,
    models: []const cat.Model,
    reg: *const cat.Registry,
    ledger: *const cat.Ledger,
    now: i64,
    lset: ?*const cat.LambdaSet,
    session_ref: []const u8,
    c: Constraints,
) !?TurnPlan {
    const r = try ranked(allocator, models, reg, ledger, now, lset, c);
    if (r.len == 0) return null;

    const drain_pct: f64 = @floatFromInt(reg.drain_threshold);

    // Deferrable work is not a conversation: there is no warm prefix worth
    // protecting, and the entire point of the tier is to take the cheapest
    // option it allows. So affinity is dropped and we take the best candidate.
    // Without this, a session sitting on a provider with no flex tier would
    // never move to the cheaper flex one, and the discount would never land.
    if (c.tier != .standard) {
        const best = r[0];
        const bsame = std.mem.eql(u8, best.model.ref, session_ref);
        const bpct = utilization(reg, ledger, best.bucket, now);
        return TurnPlan{
            .action = if (bsame) .keep else .swap,
            .reason = if (bsame) .none else .deferred,
            .choice = best,
            .utilization_pct = bpct,
            .warn_level = if (bpct) |p| warnLevel(reg, p) else 0,
            .prev_ref = session_ref,
        };
    }

    // A provider's prompt cache expires. Once a session has been idle past that,
    // affinity protects nothing, and holding it would just refuse the cheapest
    // model for no benefit.
    const cache_cold = if (c.idle_seconds) |idle| idle > reg.cache_ttl_seconds else false;

    // 1) Affinity: keep the current model while it is healthy, so we do not
    //    churn models mid-conversation.
    if (session_ref.len > 0 and !cache_cold) {
        for (r) |ch| {
            if (!std.mem.eql(u8, ch.model.ref, session_ref)) continue;
            const pct = utilization(reg, ledger, ch.bucket, now);
            const healthy = if (pct) |p| p < drain_pct else true;
            if (healthy) {
                // No loyalty. Staying is right only when it is actually cheaper,
                // so compare the session model's next turn (prefix billed at the
                // provider's cached rate) against the best rival (which must
                // re-prefill the whole prompt). If the rival wins, move.
                //
                // For a model that does not cache, both sides are full price, so
                // this is a plain price comparison and the cheapest candidate
                // simply wins. A warm cache is worth something, but not an
                // unlimited amount -- and a credit that has started to drain
                // (lambda rising) is no longer free, which is exactly when
                // holding on out of habit costs real money.
                const warm_cost = turnCost(ch.model.*, c.est, ch.lambda, true, ch.tier_mul);
                for (r) |alt| {
                    if (std.mem.eql(u8, alt.model.ref, session_ref)) continue;
                    const cold_cost = turnCost(alt.model.*, c.est, alt.lambda, false, alt.tier_mul);
                    if (cold_cost < warm_cost) {
                        const apct = utilization(reg, ledger, alt.bucket, now);
                        return TurnPlan{
                            .action = .swap,
                            // cache_value when a warm cache is what we give up;
                            // cheaper when there was nothing to give up.
                            .reason = if (ch.model.cache_read < 1.0) SwapReason.cache_value else SwapReason.cheaper,
                            .choice = alt,
                            .utilization_pct = apct,
                            .warn_level = if (apct) |p| warnLevel(reg, p) else 0,
                            .prev_ref = session_ref,
                        };
                    }
                    break; // ranked is cheapest-first: only the best rival matters
                }
                return TurnPlan{
                    .action = .keep,
                    .reason = .none,
                    .choice = ch,
                    .utilization_pct = pct,
                    .warn_level = if (pct) |p| warnLevel(reg, p) else 0,
                    .prev_ref = session_ref,
                };
            }
            break; // draining -> fall through and swap
        }
    }

    // 2) Swap: the best model that is not the one we are leaving.
    var next: ?Choice = null;
    for (r) |ch| {
        if (session_ref.len > 0 and std.mem.eql(u8, ch.model.ref, session_ref)) continue;
        next = ch;
        break;
    }

    // 3) Nothing else clears the bar: stay put rather than fail the turn.
    if (next == null) {
        var stay: ?Choice = null;
        if (session_ref.len > 0) {
            for (r) |ch| {
                if (std.mem.eql(u8, ch.model.ref, session_ref)) {
                    stay = ch;
                    break;
                }
            }
        }
        const ch = stay orelse r[0];
        const pct = utilization(reg, ledger, ch.bucket, now);
        return TurnPlan{
            .action = .keep,
            .reason = .none,
            .choice = ch,
            .utilization_pct = pct,
            .warn_level = if (pct) |p| warnLevel(reg, p) else 0,
            .prev_ref = session_ref,
        };
    }

    const choice = next.?;
    const pct = utilization(reg, ledger, choice.bucket, now);
    return TurnPlan{
        .action = .swap,
        .reason = if (cache_cold) SwapReason.cache_cold else classifySwap(models, reg, ledger, session_ref, r),
        .choice = choice,
        .utilization_pct = pct,
        .warn_level = if (pct) |p| warnLevel(reg, p) else 0,
        .prev_ref = session_ref,
    };
}

/// Why we are leaving the session model. It is still a candidate iff it is
/// viable and clears the bar, which means we are leaving it because it drains.
fn classifySwap(
    models: []const cat.Model,
    reg: *const cat.Registry,
    ledger: *const cat.Ledger,
    session_ref: []const u8,
    candidates: []Choice,
) SwapReason {
    if (session_ref.len == 0) return .new_session;
    for (candidates) |ch| {
        if (std.mem.eql(u8, ch.model.ref, session_ref)) return .draining;
    }
    for (models) |*m| {
        if (!std.mem.eql(u8, m.ref, session_ref)) continue;
        const b = reg.bucket(m.bucket) orelse return .unavailable;
        if (!viable(b, ledger.state(m.bucket))) return .exhausted;
        return .below_bar;
    }
    return .unavailable;
}

/// Percent of a bucket already consumed (0-100), or null if not measurable.
pub fn utilization(reg: *const cat.Registry, ledger: *const cat.Ledger, b: *const cat.Bucket, now: i64) ?f64 {
    _ = reg;
    const st = ledger.state(b.id);
    if (b.granted_usd) |g| {
        if (g > 0) return (st.spent_usd / g) * 100.0;
    }
    if (b.daily_requests) |lim| {
        if (lim > 0) {
            const day_start = @divFloor(now, 86400) * 86400;
            var used: u64 = 0;
            for (ledger.events) |e| {
                if (e.ts >= day_start and std.mem.eql(u8, e.bucket, b.id)) used += 1;
            }
            return (@as(f64, @floatFromInt(used)) / @as(f64, @floatFromInt(lim))) * 100.0;
        }
    }
    return null;
}

/// Highest configured warn threshold crossed, or 0.
pub fn warnLevel(reg: *const cat.Registry, pct: f64) u8 {
    var crossed: u8 = 0;
    for (reg.warn_thresholds) |t| {
        if (pct >= @as(f64, @floatFromInt(t))) crossed = t;
    }
    return crossed;
}

// ---------------------------------------------------------------------------
// Dual ascent: solve for pi (the shadow prices) over recent demand.
// ---------------------------------------------------------------------------

pub const RebReport = struct {
    source: []const u8,
    iterations: u32,
    demand_events: f64,
    entries: []const cat.LambdaEntry,

    pub fn find(self: *const RebReport, id: []const u8) ?*const cat.LambdaEntry {
        for (self.entries) |*e| {
            if (std.mem.eql(u8, e.bucket, id)) return e;
        }
        return null;
    }
};

fn classIndex(name: []const u8) ?usize {
    if (std.mem.eql(u8, name, "trivial")) return 0;
    if (std.mem.eql(u8, name, "code")) return 1;
    if (std.mem.eql(u8, name, "hard")) return 2;
    if (std.mem.eql(u8, name, "plan")) return 3;
    return null;
}

fn classFromIndex(k: usize) core.TaskClass {
    return switch (k) {
        0 => .trivial,
        1 => .code,
        2 => .hard,
        else => .plan,
    };
}

fn barForIndex(k: usize, reg: *const cat.Registry) u8 {
    return barFor(classFromIndex(k), reg);
}

fn bucketIndex(reg: *const cat.Registry, id: []const u8) ?usize {
    for (reg.buckets, 0..) |b, i| {
        if (std.mem.eql(u8, b.id, id)) return i;
    }
    return null;
}

/// Solve for the shadow prices pi via subgradient dual ascent on the budget
/// constraints, using recent ledger demand as the demand forecast.
///
/// pi_j lives in [0, 1] because a marginal credit dollar is worth at most a cash
/// dollar. Free-quota buckets are priced by daily request utilisation instead of
/// USD (they are request-limited, not dollar-limited).
pub fn rebalance(
    allocator: std.mem.Allocator,
    models: []const cat.Model,
    reg: *const cat.Registry,
    ledger: *const cat.Ledger,
    now: i64,
) !RebReport {
    const nb = reg.buckets.len;
    const pi = try allocator.alloc(f64, nb);
    @memset(pi, 0);

    // Demand forecast: per-class event counts and mean token sizes.
    var counts = [_]f64{ 0, 0, 0, 0 };
    var sum_in = [_]f64{ 0, 0, 0, 0 };
    var sum_out = [_]f64{ 0, 0, 0, 0 };
    for (ledger.events) |e| {
        const ci = classIndex(e.class) orelse continue;
        counts[ci] += 1;
        sum_in[ci] += @floatFromInt(e.in_tok);
        sum_out[ci] += @floatFromInt(e.out_tok);
    }
    var total: f64 = 0;
    for (counts) |c| total += c;

    if (total == 0) {
        // No history: we cannot price scarcity. Fall back to the analytic guess.
        const entries = try allocator.alloc(cat.LambdaEntry, nb);
        for (reg.buckets, 0..) |*b, j| {
            const st = ledger.state(b.id);
            entries[j] = .{ .bucket = b.id, .lambda = lambda(b, st, now, reg.lambda_overrides) };
        }
        return .{ .source = "heuristic(cold-start)", .iterations = 0, .demand_events = 0, .entries = entries };
    }

    const usage = try allocator.alloc(f64, nb);
    var iterations: u32 = 0;
    while (iterations < 500) : (iterations += 1) {
        @memset(usage, 0);

        // Primal step: each class greedily takes its cheapest reduced-cost model.
        var k: usize = 0;
        while (k < 4) : (k += 1) {
            if (counts[k] == 0) continue;
            const mean_in = sum_in[k] / counts[k];
            const mean_out = sum_out[k] / counts[k];
            const bar = barForIndex(k, reg);
            var best_i: ?usize = null;
            var best_rc: f64 = 0;
            for (models, 0..) |m, mi| {
                if (m.cap < bar) continue;
                if (!fits(m, classFromIndex(k))) continue;
                const bi = bucketIndex(reg, m.bucket) orelse continue;
                const b = &reg.buckets[bi];
                if (!viable(b, ledger.state(b.id))) continue;
                const unit = (mean_in * m.in + mean_out * m.out) / 1_000_000.0;
                const base: f64 = if (b.kind == .cash) 1.0 else 0.0;
                const rc = unit * (base + pi[bi]);
                if (best_i == null or rc < best_rc) {
                    best_i = mi;
                    best_rc = rc;
                }
            }
            if (best_i) |mi| {
                const m = models[mi];
                const bi = bucketIndex(reg, m.bucket).?;
                usage[bi] += counts[k] * (mean_in * m.in + mean_out * m.out) / 1_000_000.0;
            }
        }

        // Dual step: over-budget buckets get more expensive.
        var max_move: f64 = 0;
        for (reg.buckets, 0..) |*b, j| {
            if (b.kind == .free_quota) continue; // priced separately below
            const granted = b.granted_usd orelse continue;
            if (granted <= 0) continue;
            // Only what is LEFT can be allocated against.
            const remaining = granted - ledger.state(b.id).spent_usd;
            if (remaining <= 0) {
                pi[j] = 1.0; // already drained: a dollar here is worth a cash dollar
                continue;
            }
            const violation = (usage[j] - remaining) / remaining;
            const next = std.math.clamp(pi[j] + 0.25 * violation, 0.0, 1.0);
            max_move = @max(max_move, @abs(next - pi[j]));
            pi[j] = next;
        }
        if (max_move < 1e-4) break;
    }

    // Free-quota buckets are request-limited: price by today's utilisation.
    const day_start = @divFloor(now, 86400) * 86400;
    for (reg.buckets, 0..) |*b, j| {
        if (b.kind != .free_quota) continue;
        const lim = b.daily_requests orelse continue;
        if (lim == 0) continue;
        var used: u64 = 0;
        for (ledger.events) |e| {
            if (e.ts >= day_start and std.mem.eql(u8, e.bucket, b.id)) used += 1;
        }
        pi[j] = std.math.clamp(@as(f64, @floatFromInt(used)) / @as(f64, @floatFromInt(lim)), 0.0, 1.0);
    }

    const entries = try allocator.alloc(cat.LambdaEntry, nb);
    for (reg.buckets, 0..) |*b, j| {
        const base: f64 = if (b.kind == .cash) 1.0 else 0.0;
        var remaining: ?f64 = null;
        var binding = false;
        if (b.granted_usd) |g| {
            const rem = g - ledger.state(b.id).spent_usd;
            remaining = if (rem > 0) rem else 0;
            binding = rem > 0 and usage[j] >= rem;
        }
        entries[j] = .{
            .bucket = b.id,
            .lambda = base + pi[j],
            .usage_usd = usage[j],
            .remaining_usd = remaining,
            .binding = binding,
        };
    }
    return .{ .source = "dual-ascent", .iterations = iterations, .demand_events = total, .entries = entries };
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "expiry-aware lambda: soon-to-expire credit is cheaper than cash" {
    const ov = cat.LambdaOverrides{};
    const soon = cat.Bucket{
        .id = "x", .provider = "p", .kind = .prepaid_credit,
        .granted_usd = 90, .expires_at = "2027-03-01",
    };
    const now = daysFromCivil(2027, 1, 1) * 86400;
    const st = cat.BucketState{ .id = "x", .spent_usd = 0, .spent_7d_usd = 0 };
    try std.testing.expect(lambda(&soon, st, now, ov) < 0.2);

    const cash = cat.Bucket{ .id = "c", .provider = "p", .kind = .cash, .granted_usd = 4 };
    try std.testing.expectEqual(@as(f64, 1.0), lambda(&cash, .{ .id = "c" }, now, ov));
}

test "lambda rises when we are on track to actually spend the credit" {
    const ov = cat.LambdaOverrides{};
    const b = cat.Bucket{
        .id = "x", .provider = "p", .kind = .prepaid_credit,
        .granted_usd = 90, .expires_at = "2027-03-01",
    };
    const now = daysFromCivil(2027, 1, 1) * 86400;
    const st = cat.BucketState{ .id = "x", .spent_usd = 0, .spent_7d_usd = 10.5 };
    try std.testing.expect(lambda(&b, st, now, ov) > 0.9);
}

test "parseDateDays" {
    try std.testing.expectEqual(@as(i64, 0), parseDateDays("1970-01-01").?);
    try std.testing.expect(parseDateDays("nope") == null);
}

test "cheapest capable model wins, and the head bar gates" {
    const models = [_]cat.Model{
        .{ .ref = "p/cheap-weak", .provider = "p", .id = "cheap-weak", .in = 0.01, .out = 0.02, .cap = 60, .classes = &.{"trivial"}, .bucket = "cash" },
        .{ .ref = "p/mid", .provider = "p", .id = "mid", .in = 0.10, .out = 0.40, .cap = 78, .classes = &.{ "code", "hard" }, .bucket = "cash" },
        .{ .ref = "p/best", .provider = "p", .id = "best", .in = 1.0, .out = 5.0, .cap = 95, .classes = &.{ "code", "hard", "plan" }, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{.{ .id = "cash", .provider = "p", .kind = .cash, .granted_usd = 100 }};
    const reg = cat.Registry{ .buckets = &buckets };
    const led = cat.Ledger{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const est = Est.fixed(10_000, 1_500);

    const code_pick = (try pick(arena.allocator(), &models, &reg, &led, 0, null, .{ .class = .code, .est = est, .bar = 70 })).?;
    try std.testing.expectEqualStrings("p/mid", code_pick.model.ref);

    const head_pick = (try pick(arena.allocator(), &models, &reg, &led, 0, null, .{ .class = .code, .est = est, .bar = 90 })).?;
    try std.testing.expectEqualStrings("p/best", head_pick.model.ref);
}

test "rebalance prices a binding credit above zero" {
    const models = [_]cat.Model{
        .{ .ref = "p/oncred", .provider = "p", .id = "oncred", .in = 0.10, .out = 0.30, .cap = 80, .classes = &.{ "code", "hard" }, .bucket = "cred" },
        .{ .ref = "p/oncash", .provider = "p", .id = "oncash", .in = 0.10, .out = 0.30, .cap = 80, .classes = &.{ "code", "hard" }, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{
        .{ .id = "cred", .provider = "p", .kind = .prepaid_credit, .granted_usd = 0.05 }, // tiny -> binds
        .{ .id = "cash", .provider = "p", .kind = .cash, .granted_usd = 1000 },
    };
    const reg = cat.Registry{ .buckets = &buckets };

    var events: [40]cat.Event = undefined;
    for (&events) |*e| {
        e.* = .{ .ts = 0, .bucket = "cred", .model = "p/oncred", .in_tok = 20000, .out_tok = 4000, .class = "code" };
    }
    const led = cat.Ledger{ .events = &events };

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const rep = try rebalance(arena.allocator(), &models, &reg, &led, 0);

    // The scarce credit is on track to be exhausted, so its shadow price rises
    // toward 1 (where it becomes as costly as cash).
    try std.testing.expect(rep.find("cred").?.lambda > 0.3);
    // Only then does cash get used; it is slack, so its premium stays ~0.
    try std.testing.expect(rep.find("cash").?.lambda >= 1.0);
}

test "rebalance prices a slack credit at ~zero" {
    const models = [_]cat.Model{
        .{ .ref = "p/onbig", .provider = "p", .id = "onbig", .in = 0.10, .out = 0.30, .cap = 80, .classes = &.{ "code", "hard" }, .bucket = "big" },
        .{ .ref = "p/oncash", .provider = "p", .id = "oncash", .in = 0.10, .out = 0.30, .cap = 80, .classes = &.{ "code", "hard" }, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{
        .{ .id = "big", .provider = "p", .kind = .prepaid_credit, .granted_usd = 1000 },
        .{ .id = "cash", .provider = "p", .kind = .cash, .granted_usd = 1000 },
    };
    const reg = cat.Registry{ .buckets = &buckets };

    var events: [10]cat.Event = undefined;
    for (&events) |*e| {
        e.* = .{ .ts = 0, .bucket = "big", .model = "p/onbig", .in_tok = 20000, .out_tok = 4000, .class = "code" };
    }
    const led = cat.Ledger{ .events = &events };

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const rep = try rebalance(arena.allocator(), &models, &reg, &led, 0);
    try std.testing.expect(rep.find("big").?.lambda < 0.05);
}

test "rebalance falls back to the heuristic with no history" {
    const buckets = [_]cat.Bucket{.{ .id = "cred", .provider = "p", .kind = .prepaid_credit, .granted_usd = 90, .expires_at = "2027-03-01" }};
    const reg = cat.Registry{ .buckets = &buckets };
    const led = cat.Ledger{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const rep = try rebalance(arena.allocator(), &.{}, &reg, &led, 0);
    try std.testing.expectEqualStrings("heuristic(cold-start)", rep.source);
}

// ---------------------------------------------------------------------------
// Turn planning tests
// ---------------------------------------------------------------------------

fn tBucket(id: []const u8, kind: cat.Kind, granted: ?f64) cat.Bucket {
    return .{ .id = id, .provider = "p", .kind = kind, .granted_usd = granted };
}

test "a warm cache is worth paying a little for, but not a lot" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const buckets = [_]cat.Bucket{tBucket("cash", .cash, 100)};
    const reg = cat.Registry{ .buckets = &buckets };
    const led = cat.Ledger{};
    const est = Est.fixed(100_000, 1_000);
    const c = Constraints{ .class = .hard, .est = est, .bar = 80, .idle_seconds = 5 };

    // session is dearer per token, but its 100k prefix reads at 10%
    const warm = cat.Model{ .ref = "p/warm", .provider = "p", .id = "warm", .in = 1.0, .out = 1.0, .cap = 80, .classes = &.{"hard"}, .bucket = "cash", .cache_read = 0.1 };

    // a marginal rival: cheaper sticker, but re-prefilling costs more than it saves
    const marginal = [_]cat.Model{
        warm,
        .{ .ref = "p/marginal", .provider = "p", .id = "marginal", .in = 1.2, .out = 1.2, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
    };
    const keep = (try planTurn(arena.allocator(), &marginal, &reg, &led, 0, null, "p/warm", c)).?;
    try std.testing.expectEqual(TurnAction.keep, keep.action);
    try std.testing.expectEqualStrings("p/warm", keep.choice.model.ref);

    // a far cheaper rival: worth eating the re-prefill
    const cheap = [_]cat.Model{
        warm,
        .{ .ref = "p/cheap", .provider = "p", .id = "cheap", .in = 0.05, .out = 0.05, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
    };
    const swap = (try planTurn(arena.allocator(), &cheap, &reg, &led, 0, null, "p/warm", c)).?;
    try std.testing.expectEqual(TurnAction.swap, swap.action);
    try std.testing.expectEqual(SwapReason.cache_value, swap.reason);
    try std.testing.expectEqualStrings("p/cheap", swap.choice.model.ref);
}

test "a warm cache still holds, and a cold one does not" {
    // Affinity only survives on merit: the session model is dearer per token but
    // its prefix is warm, and the rival is priced between the two, so whether it
    // stays depends entirely on the cache.
    const models = [_]cat.Model{
        .{ .ref = "p/session", .provider = "p", .id = "session", .in = 1.0, .out = 1.0, .cap = 80, .classes = &.{"hard"}, .bucket = "cash", .cache_read = 0.1 },
        .{ .ref = "p/rival", .provider = "p", .id = "rival", .in = 0.5, .out = 0.5, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{tBucket("cash", .cash, 100)};
    const reg = cat.Registry{ .buckets = &buckets, .cache_ttl_seconds = 300 };
    const led = cat.Ledger{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const est = Est.fixed(100_000, 1_000);
    // session warm $0.011, session cold $0.101, rival $0.0505.

    // Warm: an idle gap inside the TTL keeps the session model, because
    // re-prefilling 100k tokens costs more than the rival saves.
    const warm = (try planTurn(arena.allocator(), &models, &reg, &led, 0, null, "p/session",
        .{ .class = .hard, .est = est, .bar = 80, .idle_seconds = 10 })).?;
    try std.testing.expectEqual(TurnAction.keep, warm.action);
    try std.testing.expectEqual(SwapReason.none, warm.reason);
    try std.testing.expectEqualStrings("p/session", warm.choice.model.ref);

    // Cold: past the TTL there is no cache left to protect, so take the cheap one.
    const cold = (try planTurn(arena.allocator(), &models, &reg, &led, 0, null, "p/session",
        .{ .class = .hard, .est = est, .bar = 80, .idle_seconds = 600 })).?;
    try std.testing.expectEqual(TurnAction.swap, cold.action);
    try std.testing.expectEqual(SwapReason.cache_cold, cold.reason);
    try std.testing.expectEqualStrings("p/rival", cold.choice.model.ref);
}

test "a session model that caches nothing is never held out of habit" {
    // Same shape, but the session model has no prompt cache (cache_read 1.0), so
    // there is nothing to defend and the cheaper rival wins even inside the TTL.
    const models = [_]cat.Model{
        .{ .ref = "p/session", .provider = "p", .id = "session", .in = 1.0, .out = 1.0, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
        .{ .ref = "p/rival", .provider = "p", .id = "rival", .in = 0.5, .out = 0.5, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{tBucket("cash", .cash, 100)};
    const reg = cat.Registry{ .buckets = &buckets, .cache_ttl_seconds = 300 };
    const led = cat.Ledger{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const plan = (try planTurn(arena.allocator(), &models, &reg, &led, 0, null, "p/session",
        .{ .class = .hard, .est = Est.fixed(100_000, 1_000), .bar = 80, .idle_seconds = 10 })).?;
    try std.testing.expectEqual(TurnAction.swap, plan.action);
    try std.testing.expectEqual(SwapReason.cheaper, plan.reason);
    try std.testing.expectEqualStrings("p/rival", plan.choice.model.ref);
}

test "planTurn takes the cheaper candidate instead of holding the session model" {
    const models = [_]cat.Model{
        .{ .ref = "p/session", .provider = "p", .id = "session", .in = 1.0, .out = 1.0, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
        .{ .ref = "p/cheaper", .provider = "p", .id = "cheaper", .in = 0.1, .out = 0.1, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{tBucket("cash", .cash, 100)};
    const reg = cat.Registry{ .buckets = &buckets };
    const led = cat.Ledger{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const est = Est.fixed(1000, 100);

    // The session model is healthy but 10x dearer and caches nothing, so there is
    // nothing to protect: take the cheaper one. This is the default contract --
    // no loyalty.
    const swap = (try planTurn(arena.allocator(), &models, &reg, &led, 0, null, "p/session",
        .{ .class = .hard, .est = est, .bar = 80 })).?;
    try std.testing.expectEqual(TurnAction.swap, swap.action);
    try std.testing.expectEqual(SwapReason.cheaper, swap.reason);
    try std.testing.expectEqualStrings("p/cheaper", swap.choice.model.ref);

    // With the session model already the cheapest there is no churn, which is what
    // keeps the router from thrashing between equals.
    const tie = [_]cat.Model{
        models[0],
        .{ .ref = "p/dearer", .provider = "p", .id = "dearer", .in = 2.0, .out = 2.0, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
    };
    const keep = (try planTurn(arena.allocator(), &tie, &reg, &led, 0, null, "p/session",
        .{ .class = .hard, .est = est, .bar = 80 })).?;
    try std.testing.expectEqual(TurnAction.keep, keep.action);
    try std.testing.expectEqual(SwapReason.none, keep.reason);
    try std.testing.expectEqualStrings("p/session", keep.choice.model.ref);
}

test "planTurn swaps off a draining model (>= drain threshold)" {
    const models = [_]cat.Model{
        .{ .ref = "p/session", .provider = "p", .id = "session", .in = 0.1, .out = 0.1, .cap = 80, .classes = &.{"hard"}, .bucket = "cred" },
        .{ .ref = "p/other", .provider = "p", .id = "other", .in = 0.5, .out = 0.5, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{ tBucket("cred", .prepaid_credit, 10), tBucket("cash", .cash, 100) };
    const reg = cat.Registry{ .buckets = &buckets, .drain_threshold = 90 };
    const states = [_]cat.BucketState{.{ .id = "cred", .spent_usd = 9.0 }}; // 90%
    const led = cat.Ledger{ .buckets = &states };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const plan = (try planTurn(arena.allocator(), &models, &reg, &led, 0, null, "p/session",
        .{ .class = .hard, .est = Est.fixed(1000, 100), .bar = 80 })).?;
    try std.testing.expectEqual(TurnAction.swap, plan.action);
    try std.testing.expectEqual(SwapReason.draining, plan.reason);
    try std.testing.expectEqualStrings("p/other", plan.choice.model.ref);
}

test "planTurn swaps off an exhausted bucket and says why" {
    const models = [_]cat.Model{
        .{ .ref = "p/session", .provider = "p", .id = "session", .in = 0.1, .out = 0.1, .cap = 80, .classes = &.{"hard"}, .bucket = "cred" },
        .{ .ref = "p/other", .provider = "p", .id = "other", .in = 0.5, .out = 0.5, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{ tBucket("cred", .prepaid_credit, 10), tBucket("cash", .cash, 100) };
    const reg = cat.Registry{ .buckets = &buckets };
    const states = [_]cat.BucketState{.{ .id = "cred", .spent_usd = 10.5 }}; // over budget
    const led = cat.Ledger{ .buckets = &states };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const plan = (try planTurn(arena.allocator(), &models, &reg, &led, 0, null, "p/session",
        .{ .class = .hard, .est = Est.fixed(1000, 100), .bar = 80 })).?;
    try std.testing.expectEqual(TurnAction.swap, plan.action);
    try std.testing.expectEqual(SwapReason.exhausted, plan.reason);
}

test "planTurn swaps when the session model no longer clears the bar" {
    const models = [_]cat.Model{
        .{ .ref = "p/session", .provider = "p", .id = "session", .in = 0.1, .out = 0.1, .cap = 60, .classes = &.{"hard"}, .bucket = "cash" },
        .{ .ref = "p/other", .provider = "p", .id = "other", .in = 0.5, .out = 0.5, .cap = 90, .classes = &.{"hard"}, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{tBucket("cash", .cash, 100)};
    const reg = cat.Registry{ .buckets = &buckets };
    const led = cat.Ledger{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const plan = (try planTurn(arena.allocator(), &models, &reg, &led, 0, null, "p/session",
        .{ .class = .hard, .est = Est.fixed(1000, 100), .bar = 80 })).?;
    try std.testing.expectEqual(SwapReason.below_bar, plan.reason);
    try std.testing.expectEqualStrings("p/other", plan.choice.model.ref);
}

test "planTurn reports the warn level of the model in use" {
    const models = [_]cat.Model{
        .{ .ref = "p/session", .provider = "p", .id = "session", .in = 0.1, .out = 0.1, .cap = 80, .classes = &.{"hard"}, .bucket = "cred" },
    };
    const buckets = [_]cat.Bucket{tBucket("cred", .prepaid_credit, 100)};
    const reg = cat.Registry{ .buckets = &buckets, .warn_thresholds = &.{ 50, 75, 85 }, .drain_threshold = 90 };
    const states = [_]cat.BucketState{.{ .id = "cred", .spent_usd = 75.0 }}; // 75%
    const led = cat.Ledger{ .buckets = &states };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const plan = (try planTurn(arena.allocator(), &models, &reg, &led, 0, null, "p/session",
        .{ .class = .hard, .est = Est.fixed(1000, 100), .bar = 80 })).?;
    try std.testing.expectEqual(TurnAction.keep, plan.action);
    try std.testing.expectEqual(@as(u8, 75), plan.warn_level);
    try std.testing.expectApproxEqAbs(@as(f64, 75.0), plan.utilization_pct.?, 0.001);
}

test "planTurn starts a new session when there is none" {
    const models = [_]cat.Model{
        .{ .ref = "p/a", .provider = "p", .id = "a", .in = 0.1, .out = 0.1, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{tBucket("cash", .cash, 100)};
    const reg = cat.Registry{ .buckets = &buckets };
    const led = cat.Ledger{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const plan = (try planTurn(arena.allocator(), &models, &reg, &led, 0, null, "",
        .{ .class = .hard, .est = Est.fixed(1000, 100), .bar = 80 })).?;
    try std.testing.expectEqual(TurnAction.swap, plan.action);
    try std.testing.expectEqual(SwapReason.new_session, plan.reason);
}

test "planTurn stays put when the draining model has no alternative" {
    const models = [_]cat.Model{
        .{ .ref = "p/only", .provider = "p", .id = "only", .in = 0.1, .out = 0.1, .cap = 80, .classes = &.{"hard"}, .bucket = "cred" },
    };
    const buckets = [_]cat.Bucket{tBucket("cred", .prepaid_credit, 10)};
    const reg = cat.Registry{ .buckets = &buckets, .drain_threshold = 90 };
    const states = [_]cat.BucketState{.{ .id = "cred", .spent_usd = 9.5 }}; // 95%, draining
    const led = cat.Ledger{ .buckets = &states };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const plan = (try planTurn(arena.allocator(), &models, &reg, &led, 0, null, "p/only",
        .{ .class = .hard, .est = Est.fixed(1000, 100), .bar = 80 })).?;
    try std.testing.expectEqual(TurnAction.keep, plan.action);
    try std.testing.expectEqualStrings("p/only", plan.choice.model.ref);
}

test "planTurn swaps to a model that still clears the bar" {
    const models = [_]cat.Model{
        .{ .ref = "p/session", .provider = "p", .id = "session", .in = 0.1, .out = 0.1, .cap = 80, .classes = &.{"hard"}, .bucket = "cred" },
        .{ .ref = "p/toosmall", .provider = "p", .id = "toosmall", .in = 0.01, .out = 0.01, .cap = 60, .classes = &.{"hard"}, .bucket = "cash" },
        .{ .ref = "p/good", .provider = "p", .id = "good", .in = 0.5, .out = 0.5, .cap = 85, .classes = &.{"hard"}, .bucket = "cash" },
    };
    const buckets = [_]cat.Bucket{ tBucket("cred", .prepaid_credit, 10), tBucket("cash", .cash, 100) };
    const reg = cat.Registry{ .buckets = &buckets, .drain_threshold = 90 };
    const states = [_]cat.BucketState{.{ .id = "cred", .spent_usd = 9.5 }};
    const led = cat.Ledger{ .buckets = &states };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const plan = (try planTurn(arena.allocator(), &models, &reg, &led, 0, null, "p/session",
        .{ .class = .hard, .est = Est.fixed(1000, 100), .bar = 80 })).?;
    try std.testing.expectEqualStrings("p/good", plan.choice.model.ref); // never the sub-bar one
}

// ---------------------------------------------------------------------------
// Service tiers
// ---------------------------------------------------------------------------

/// Two providers, one with a flex tier and one without, and a registry that
/// knows which is which. Prices are chosen so the non-flex provider is cheaper
/// at standard list price.
const tier_models = [_]cat.Model{
    .{ .ref = "rigid/mid", .provider = "rigid", .id = "mid", .in = 0.10, .out = 0.40, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
    .{ .ref = "flex/pricier", .provider = "flex", .id = "pricier", .in = 0.15, .out = 0.60, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
};
const tier_buckets = [_]cat.Bucket{
    .{ .id = "cash", .provider = "flex", .kind = .cash, .granted_usd = 100 },
};

fn tierRegistry(allocator: std.mem.Allocator, flex: bool, rigid: bool) !cat.Registry {
    var providers: std.json.ArrayHashMap(cat.Provider) = .{};
    try providers.map.put(allocator, "flex", .{ .flex = flex });
    try providers.map.put(allocator, "rigid", .{ .flex = rigid });
    return .{ .buckets = &tier_buckets, .providers = providers, .tiers = .{ .flex = 0.5 } };
}

test "a global tier multiplier cannot change the ranking" {
    // The trap this feature exists to avoid: scaling every candidate by the same
    // factor leaves the argmin exactly where it was, so a GLOBAL multiplier is a
    // no-op for routing. It would only shrink the reported cost -- a saving we
    // could not actually buy.
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const models = [_]cat.Model{
        .{ .ref = "a/cheap", .provider = "a", .id = "cheap", .in = 0.10, .out = 0.40, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
        .{ .ref = "b/dear", .provider = "b", .id = "dear", .in = 0.20, .out = 0.80, .cap = 80, .classes = &.{"hard"}, .bucket = "cash" },
    };
    var providers: std.json.ArrayHashMap(cat.Provider) = .{};
    try providers.map.put(a, "a", .{ .flex = true });
    try providers.map.put(a, "b", .{ .flex = true }); // every provider offers the tier
    const buckets = [_]cat.Bucket{.{ .id = "cash", .provider = "a", .kind = .cash, .granted_usd = 100 }};
    const reg = cat.Registry{ .buckets = &buckets, .providers = providers, .tiers = .{ .flex = 0.5 } };
    const led = cat.Ledger{};
    const est = Est.fixed(10_000, 1_500);
    const c = Constraints{ .class = .hard, .est = est, .bar = 80 };

    const s = (try pick(a, &models, &reg, &led, 0, null, c)).?;
    const f = (try pick(a, &models, &reg, &led, 0, null, .{ .class = .hard, .est = est, .bar = 80, .tier = .flex })).?;
    try std.testing.expectEqualStrings("a/cheap", s.model.ref);
    try std.testing.expectEqualStrings("a/cheap", f.model.ref); // identical routing
    try std.testing.expectApproxEqAbs(s.cost.v * 0.5, f.cost.v, 1e-12); // only the price moved
}

test "per-provider flex changes the pick, not just the price" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const reg = try tierRegistry(a, true, false);
    const led = cat.Ledger{};
    const est = Est.fixed(10_000, 1_500);

    // Standard: the rigid provider is cheaper, so it wins and pays full list.
    const s = (try pick(a, &tier_models, &reg, &led, 0, null, .{ .class = .hard, .est = est, .bar = 80 })).?;
    try std.testing.expectEqualStrings("rigid/mid", s.model.ref);
    try std.testing.expectEqual(@as(f64, 1.0), s.tier_mul);

    // Flex: only the flex provider is discounted, so it overtakes its cheaper
    // rival. Routing changed -- which is the whole point.
    const f = (try pick(a, &tier_models, &reg, &led, 0, null, .{ .class = .hard, .est = est, .bar = 80, .tier = .flex })).?;
    try std.testing.expectEqualStrings("flex/pricier", f.model.ref);
    try std.testing.expectEqual(@as(f64, 0.5), f.tier_mul);
    try std.testing.expect(f.cost.v < s.cost.v);
}

test "the flex discount only applies where the provider offers it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Nobody offers flex: the tier must then be a no-op for both cost and pick.
    const reg = try tierRegistry(a, false, false);
    const led = cat.Ledger{};
    const est = Est.fixed(10_000, 1_500);

    const s = (try pick(a, &tier_models, &reg, &led, 0, null, .{ .class = .hard, .est = est, .bar = 80 })).?;
    const f = (try pick(a, &tier_models, &reg, &led, 0, null, .{ .class = .hard, .est = est, .bar = 80, .tier = .flex })).?;
    try std.testing.expectEqualStrings(s.model.ref, f.model.ref);
    try std.testing.expectEqual(s.cost.v, f.cost.v);
    try std.testing.expectEqual(@as(f64, 1.0), f.tier_mul);
}

test "deferrable work drops session affinity and moves to the flex tier" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const reg = try tierRegistry(a, true, false);
    const led = cat.Ledger{};
    const est = Est.fixed(10_000, 1_500);

    // The session sits on the rigid model, which is a perfectly good candidate
    // for this class. Interactive work keeps it; deferrable work does not.
    const keep = (try planTurn(a, &tier_models, &reg, &led, 0, null, "rigid/mid",
        .{ .class = .hard, .est = est, .bar = 80 })).?;
    try std.testing.expectEqual(TurnAction.keep, keep.action);

    const moved = (try planTurn(a, &tier_models, &reg, &led, 0, null, "rigid/mid",
        .{ .class = .hard, .est = est, .bar = 80, .tier = .flex })).?;
    try std.testing.expectEqual(TurnAction.swap, moved.action);
    try std.testing.expectEqual(SwapReason.deferred, moved.reason);
    try std.testing.expectEqualStrings("flex/pricier", moved.choice.model.ref);
}

test "turnCost applies the tier multiplier to the whole turn" {
    const m = cat.Model{ .ref = "p/m", .provider = "p", .id = "m", .in = 1.0, .out = 1.0, .cap = 80, .bucket = "cash" };
    const est = Est.fixed(1_000_000, 0);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), turnCost(m, est, 1.0, false, 1.0), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), turnCost(m, est, 1.0, false, 0.5), 1e-9);
}
