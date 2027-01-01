const std = @import("std");
const core = @import("core.zig");
const cat = @import("catalog.zig");
const policy = @import("policy.zig");
const decide = @import("decide.zig");
const serve = @import("serve.zig");
const backtest = @import("backtest.zig");
const queue = @import("queue.zig");

const VERSION = "0.6.0-engine";

fn out(bytes: []const u8) void {
    _ = std.c.write(1, bytes.ptr, bytes.len);
}

fn print(comptime fmt: []const u8, args: anytype) void {
    var buf: [8192]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
    out(s);
}

fn warn(comptime fmt: []const u8, args: anytype) void {
    std.debug.print(fmt, args);
}

fn flagValue(items: []const []const u8, name: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < items.len) : (i += 1) {
        if (std.mem.eql(u8, items[i], name) and i + 1 < items.len) return items[i + 1];
    }
    return null;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    var cmd: []const u8 = "head";
    if (args.len > 1) cmd = args[1];

    var json = false;
    var rest = std.ArrayList([]const u8).empty;
    for (args[2..]) |a| {
        if (std.mem.eql(u8, a, "--json")) {
            json = true;
        } else {
            try rest.append(arena, a);
        }
    }
    const items = rest.items;

    if (std.mem.eql(u8, cmd, "--version") or std.mem.eql(u8, cmd, "-v")) {
        print("router {s}\n", .{VERSION});
        return;
    }
    if (std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h") or std.mem.eql(u8, cmd, "help")) {
        printHelp();
        return;
    }

    // Long-lived daemon: loads its own state and never returns.
    if (std.mem.eql(u8, cmd, "serve")) {
        const sock = flagValue(items, "--socket") orelse ".run/router.sock";
        try serve.run(arena, io, sock);
        return;
    }

    const mf = cat.readJson(cat.ModelsFile, arena, io, cat.Paths.models) catch {
        warn("[router] could not read {s} - run: python3 tools/build_catalog.py\n", .{cat.Paths.models});
        return error.NoCatalog;
    };
    const reg = try cat.readJson(cat.Registry, arena, io, cat.Paths.registry);
    const now = policy.nowSec(io);

    // Pure-append commands never read the log, so they stay O(1) no matter how
    // much history has accumulated.
    if (std.mem.eql(u8, cmd, "record")) {
        try cmdRecord(arena, mf, reg, .{}, io, now, items);
        return;
    }
    if (std.mem.eql(u8, cmd, "observe")) {
        try cmdObserve(arena, .{}, io, now, items);
        return;
    }

    // Ledger state is folded from the append-only log (migrates ledger.json once).
    const led = try cat.loadLog(arena, io, cat.Paths.log, cat.Paths.ledger, cat.Paths.snapshot, now);
    const lset = cat.readJsonOr(cat.LambdaSet, arena, io, cat.Paths.lambdas, .{});
    const lp: ?*const cat.LambdaSet = if (lset.entries.len > 0) &lset else null;
    const pin = cat.readJsonOr(cat.Pin, arena, io, cat.Paths.pin, .{});
    const isession = cat.readJsonOr(cat.Session, arena, io, cat.Paths.session, .{});
    const profile = cat.readJsonOr(cat.Profile, arena, io, cat.Paths.profile, .{});
    // Only route across providers the user says they have.
    const mfa = cat.ModelsFile{
        .generated_at = mf.generated_at,
        .models = try cat.filterByProfile(arena, mf.models, profile),
    };

    if (std.mem.eql(u8, cmd, "head")) {
        try cmdHead(arena, mfa, reg, led, now, lp, json);
    } else if (std.mem.eql(u8, cmd, "pick")) {
        try cmdPick(arena, mfa, reg, led, isession, io, now, lp, pin, items, json);
    } else if (std.mem.eql(u8, cmd, "profile")) {
        if (profile.selectsAll()) {
            print("profile   all providers (no data/profile.json)\n", .{});
        } else {
            print("profile   {d} provider(s): ", .{profile.providers.len});
            for (profile.providers, 0..) |p, i| print("{s}{s}", .{ if (i > 0) ", " else "", p });
            print("\n  routing over {d} of {d} catalog models\n", .{ mfa.models.len, mf.models.len });
        }
    } else if (std.mem.eql(u8, cmd, "session")) {
        if (isession.ref.len == 0) {
            print("no active session - the next `pick` starts one\n", .{});
        } else {
            print("session   {s}\n  provider {s}\n  turns    {d}\n  started  {d}\n", .{ isession.ref, isession.provider, isession.turns, isession.started_at });
        }
    } else if (std.mem.eql(u8, cmd, "newsession")) {
        try cat.writeJson(arena, io, cat.Paths.session, cat.Session{});
        print("session cleared - next pick starts fresh\n", .{});
    } else if (std.mem.eql(u8, cmd, "pin")) {
        const ref = firstPositional(items);
        if (ref.len == 0) {
            print("usage: router pin <provider>/<model>   (see: router pool)\n", .{});
        } else {
            const provider = if (std.mem.indexOf(u8, ref, "/")) |i| ref[0..i] else "";
            try cat.writeJson(arena, io, cat.Paths.pin, cat.Pin{ .ref = ref, .provider = provider, .set_at = now });
            print("pinned {s} - routing will use it until: router unpin\n", .{ref});
        }
    } else if (std.mem.eql(u8, cmd, "unpin")) {
        try cat.writeJson(arena, io, cat.Paths.pin, cat.Pin{});
        print("pin cleared - back to automatic routing\n", .{});
    } else if (std.mem.eql(u8, cmd, "pool")) {
        try cmdPool(arena, mfa, reg, led, now, lp, json);
    } else if (std.mem.eql(u8, cmd, "ledger")) {
        try cmdLedger(arena, reg, led, now, lp, json);
    } else if (std.mem.eql(u8, cmd, "backtest")) {
        try cmdBacktest(arena, mfa, reg, led, items);
    } else if (std.mem.eql(u8, cmd, "queue")) {
        try cmdQueue(arena, mfa, reg, led, io, now, items, json);
    } else if (std.mem.eql(u8, cmd, "compact")) {
        const c = try cat.compact(arena, io, cat.Paths.log, cat.Paths.snapshot, now, cat.event_window_days);
        print("compacted: folded {d} old event(s) into {d} bucket(s), kept {d} recent line(s)\n", .{ c.folded, c.buckets, c.kept });
    } else if (std.mem.eql(u8, cmd, "rebalance")) {
        try cmdRebalance(arena, mf, reg, led, io, now, json);
    } else {
        print("unknown command '{s}'\n", .{cmd});
        printHelp();
    }
}

// The pick JSON shape is shared with the daemon; see src/decide.zig.
const PickJson = decide.PickJson;

const PickMeta = struct {
    command: []const u8,
    class: core.TaskClass,
    pinned: bool = false,
    swapped: bool = false,
    reason: []const u8 = "none",
    prev_ref: []const u8 = "",
    session_turns: u64 = 0,
};

fn emitPick(arena: std.mem.Allocator, meta: PickMeta, ch: policy.Choice, reg: *const cat.Registry, led: *const cat.Ledger, now: i64, json: bool) !void {
    const pct = policy.utilization(reg, led, ch.bucket, now);
    const lvl = if (pct) |p| policy.warnLevel(reg, p) else 0;
    if (json) {
        const obj = PickJson{
            .command = meta.command,
            .task_class = meta.class.toString(),
            .ref = ch.model.ref,
            .provider = ch.model.provider,
            .bucket = ch.bucket.id,
            .kind = @tagName(ch.bucket.kind),
            .capability = ch.model.cap,
            .bar = ch.bar,
            .lambda = ch.lambda,
            .cash_cost_usd = ch.cash,
            .effective_cost_usd = ch.cost.v,
            .price_known = ch.model.price_known,
            .warn_level = lvl,
            .warn_pct = pct,
            .pinned = meta.pinned,
            .swapped = meta.swapped,
            .swap_reason = meta.reason,
            .prev_ref = meta.prev_ref,
            .session_turns = meta.session_turns,
        };
        const s = try std.json.Stringify.valueAlloc(arena, obj, .{});
        out(s);
        out("\n");
        return;
    }
    print("  model       {s}{s}\n", .{ ch.model.ref, if (meta.pinned) "   [pinned]" else "" });
    print("  bucket      {s}  ({s})\n", .{ ch.bucket.id, @tagName(ch.bucket.kind) });
    print("  capability  {d}  (bar {d})\n", .{ ch.model.cap, ch.bar });
    print("  lambda      {d:.3}\n", .{ch.lambda});
    print("  cash cost   ~${d:.6}\n", .{ch.cash});
    print("  effective   ~${d:.6}\n", .{ch.cost.v});
    if (!ch.model.price_known) print("  ! price is ESTIMATED ({s})\n", .{ch.model.source});
    if (meta.swapped and meta.reason.len > 0 and !std.mem.eql(u8, meta.reason, "none")) {
        print("  swapped     from {s}  ({s})\n", .{ meta.prev_ref, meta.reason });
    }
    if (pct) |p| {
        const fl = policy.warnLevel(reg, p);
        if (fl > 0) warn("  ! bucket {s} at {d:.1}% (warn {d}%)\n", .{ ch.bucket.id, p, fl });
    }
}

/// If the user pinned a model and it is still viable, use it. Otherwise null
/// so we fall back to cost-based routing (the pin's bucket may be exhausted).
// resolvePin now lives in src/decide.zig, shared with the daemon.

fn cmdHead(arena: std.mem.Allocator, mf: cat.ModelsFile, reg: cat.Registry, led: cat.Ledger, now: i64, lset: ?*const cat.LambdaSet, json: bool) !void {
    const est = policy.Est.fixed(8000, 1500);
    const c = policy.Constraints{ .class = .code, .est = est, .bar = reg.head_bar, .require_fit = false };
    const ch = try policy.pick(arena, mf.models, &reg, &led, now, lset, c);
    if (ch) |choice| {
        if (!json) print("\nHEAD (most capable, cheapest of the capable)\n", .{});
        try emitPick(arena, .{ .command = "head", .class = .code }, choice, &reg, &led, now, json);
    } else {
        print("no viable head model (all over budget or below bar)\n", .{});
    }
}

fn firstPositional(items: []const []const u8) []const u8 {
    for (items) |it| {
        if (!std.mem.startsWith(u8, it, "--")) return it;
    }
    return "";
}

fn hasFlag(items: []const []const u8, name: []const u8) bool {
    for (items) |it| {
        if (std.mem.eql(u8, it, name)) return true;
    }
    return false;
}

/// `--tier <name>`. An unknown name is reported rather than silently ignored.
fn tierOf(items: []const []const u8) cat.Tier {
    const v = flagValue(items, "--tier") orelse return .standard;
    return cat.Tier.fromString(v) orelse {
        warn("[router] unknown tier '{s}' - using standard (try: standard, flex, batch)\n", .{v});
        return .standard;
    };
}

/// Replay the recorded demand through every policy at one service tier, then show
/// what the deferrable tiers would have bought. Everything here is measured by
/// the same `planTurn`/`pick` the router ships, so it cannot drift from it.
fn cmdBacktest(arena: std.mem.Allocator, mf: cat.ModelsFile, reg: cat.Registry, led: cat.Ledger, items: []const []const u8) !void {
    const tier = tierOf(items);
    const ttl = reg.cache_ttl_seconds;
    const policies = [_]backtest.Policy{ .session, .greedy, .cascade, .head };

    print("\nBACKTEST over {d} recorded request(s)", .{led.events.len});
    if (tier != .standard) print("  at tier {s}", .{tier.toString()});
    print("\n", .{});
    print("  {s:<10} {s:>7} {s:>9} {s:>13} {s:>9}\n", .{ "policy", "turns", "switches", "cost (list)", "cached" });
    var base: f64 = 0;
    for (policies, 0..) |p, i| {
        const r = try backtest.simulate(arena, mf.models, &reg, led.events, p, ttl, tier);
        if (i == 0) base = r.cost_usd;
        var dbuf: [24]u8 = undefined;
        const delta: []const u8 = if (i == 0 or base == 0) "" else blk: {
            const pct = (r.cost_usd - base) / base * 100.0;
            break :blk std.fmt.bufPrint(&dbuf, "{s}{d:.1}%", .{ if (pct >= 0) "+" else "", pct }) catch "";
        };
        print("  {s:<10} {d:>7} {d:>9}   ${d:>9.4} {d:>9}  {s}\n", .{ p.toString(), r.turns, r.switches, r.cost_usd, r.cached_tokens, delta });
    }

    if (led.events.len == 0) {
        print("\n  no recorded demand: `python3 bench/trace.py` writes a reproducible one\n", .{});
        return;
    }

    // What the tier actually buys, and whether it is really per-provider. The
    // session policy is the shipping one, so this compares two runs of it.
    const std_run = try backtest.simulate(arena, mf.models, &reg, led.events, .session, ttl, .standard);
    print("\n  tier effect (session policy, list price)\n", .{});
    print("  {s:<10} {s:>11} {s:>9}\n", .{ "tier", "cost (list)", "delta" });
    var flex_run: ?backtest.Result = null;
    for ([_]cat.Tier{ .standard, .flex, .batch }) |t| {
        const r = try backtest.simulate(arena, mf.models, &reg, led.events, .session, ttl, t);
        if (t == .flex) flex_run = r;
        var dbuf: [24]u8 = undefined;
        const delta: []const u8 = if (t == .standard or std_run.cost_usd == 0) "-" else blk: {
            const pct = (r.cost_usd - std_run.cost_usd) / std_run.cost_usd * 100.0;
            break :blk std.fmt.bufPrint(&dbuf, "{s}{d:.1}%", .{ if (pct >= 0) "+" else "", pct }) catch "";
        };
        print("  {s:<10} ${d:>10.4} {s:>9}\n", .{ t.toString(), r.cost_usd, delta });
    }

    // Per provider, so it is visible that a provider with no flex tier is not
    // discounted -- it is simply routed away from.
    if (flex_run) |fr| {
        print("\n  where the money goes (session policy, standard -> flex)\n", .{});
        print("  {s:<12} {s:>11} {s:>11} {s:>9}   {s}\n", .{ "provider", "standard", "flex", "delta", "tier" });
        for (std_run.by_provider) |sp| {
            const fc = if (fr.spend(sp.provider)) |x| x.cost_usd else 0;
            try printProviderDelta(sp.provider, sp.cost_usd, fc, &reg);
        }
        for (fr.by_provider) |fp| {
            if (std_run.spend(fp.provider) != null) continue;
            try printProviderDelta(fp.provider, 0, fp.cost_usd, &reg);
        }
    }

    print("\n  list price, credits not modelled: routing and cache effects only\n", .{});
}

fn printProviderDelta(provider: []const u8, std_cost: f64, flex_cost: f64, reg: *const cat.Registry) !void {
    var dbuf: [24]u8 = undefined;
    const delta: []const u8 = if (std_cost == 0) "-" else blk: {
        const pct = (flex_cost - std_cost) / std_cost * 100.0;
        break :blk std.fmt.bufPrint(&dbuf, "{s}{d:.1}%", .{ if (pct >= 0) "+" else "", pct }) catch "";
    };
    print("  {s:<12} ${d:>10.4} ${d:>10.4} {s:>9}   {s}\n", .{
        provider,
        std_cost,
        flex_cost,
        delta,
        if (reg.offersFlex(provider)) "flex" else "no flex",
    });
}

// ---------------------------------------------------------------------------
// router queue: the deferrable-work scheduler
// ---------------------------------------------------------------------------

const QUEUE_VALUE_FLAGS = [_][]const u8{
    "--tier", "--by", "--in", "--est-in", "--est-out", "--model", "--cost", "--cached", "--note", "--class",
};

fn isValueFlag(it: []const u8) bool {
    for (QUEUE_VALUE_FLAGS) |f| {
        if (std.mem.eql(u8, it, f)) return true;
    }
    return false;
}

/// Positionals with value-flags (and their values) removed, so `queue done <id>
/// --model M` cannot mistake `M` for the id.
fn positionals(arena: std.mem.Allocator, items: []const []const u8) ![]const []const u8 {
    var found = std.ArrayList([]const u8).empty;
    var i: usize = 0;
    while (i < items.len) : (i += 1) {
        const it = items[i];
        if (isValueFlag(it)) {
            i += 1; // skip the flag's value too
            continue;
        }
        if (std.mem.startsWith(u8, it, "--")) continue;
        try found.append(arena, it);
    }
    return found.items;
}

/// `--tier` for a queued job. Unlike `pick`, the default is `batch`: the whole
/// point of putting work in the queue is to defer it.
fn queueTierOf(items: []const []const u8) cat.Tier {
    const v = flagValue(items, "--tier") orelse return .batch;
    return cat.Tier.fromString(v) orelse {
        warn("[router] unknown tier '{s}' - using batch (try: standard, flex, batch)\n", .{v});
        return .batch;
    };
}

const QueueJobJson = struct {
    id: []const u8,
    state: []const u8,
    task: []const u8,
    class: []const u8,
    /// The tier it would actually dispatch at right now.
    tier: []const u8,
    requested_tier: []const u8,
    reason: []const u8,
    releasable: bool = false,
    model: []const u8 = "",
    provider: []const u8 = "",
    bucket: []const u8 = "",
    capability: u8 = 0,
    in_tok: u64 = 0,
    out_tok: u64 = 0,
    deadline: i64 = 0,
    cost_usd: f64 = 0,
    standard_cost_usd: f64 = 0,
    saving_usd: f64 = 0,
};

fn cmdQueue(
    arena: std.mem.Allocator,
    mf: cat.ModelsFile,
    reg: cat.Registry,
    led: cat.Ledger,
    io: std.Io,
    now: i64,
    items: []const []const u8,
    json: bool,
) !void {
    const pos = try positionals(arena, items);
    const sub: []const u8 = if (pos.len > 0) pos[0] else "";

    if (std.mem.eql(u8, sub, "add")) {
        if (pos.len < 2) {
            print("usage: router queue add \"<task>\" [--tier batch|flex|standard]\n", .{});
            print("                        [--in SECONDS | --by EPOCH] [--est-in N] [--est-out N]\n", .{});
            print("                        [--class trivial|code|hard|plan]\n", .{});
            return;
        }
        const task = pos[1];
        const tier = queueTierOf(items);
        var est = policy.Est.forPrompt(task);
        if (flagValue(items, "--est-in")) |v| {
            if (std.fmt.parseFloat(f64, v)) |n| est.in_tokens = n else |_| {}
        }
        if (flagValue(items, "--est-out")) |v| {
            if (std.fmt.parseFloat(f64, v)) |n| est.out_tokens = n else |_| {}
        }
        var deadline: i64 = 0;
        if (flagValue(items, "--by")) |v| {
            deadline = std.fmt.parseInt(i64, v, 10) catch 0;
        } else if (flagValue(items, "--in")) |v| {
            const secs = std.fmt.parseInt(i64, v, 10) catch 0;
            if (secs > 0) deadline = now + secs;
        }

        // A script submitting known work can state the class; otherwise classify.
        const class = if (flagValue(items, "--class")) |v|
            (core.TaskClass.fromString(v) orelse core.classify(task))
        else
            core.classify(task);
        const job = queue.Job{
            .created_at = now,
            .updated_at = now,
            .task = task,
            .class = class.toString(),
            .tier = tier,
            .deadline = deadline,
            .in_tok = @intFromFloat(est.in_tokens),
            .out_tok = @intFromFloat(est.out_tokens),
        };
        // The id is assigned by the queue, under the append lock.
        const id = try queue.addJob(arena, io, cat.Paths.queue, job);

        // Say straight away what deferring this buys, using the shipping policy.
        if (try queue.projectedSaving(arena, mf.models, &reg, &led, &job, now)) |p| {
            print("queued {s}  [{s}]  tier {s}\n", .{ id, job.class, tier.toString() });
            print("  would use   {s}  (cap {d})\n", .{ p.choice.model.ref, p.choice.model.cap });
            print("  projected   ${d:.6} vs ${d:.6} interactive  (saves ${d:.6})\n", .{
                p.cost_usd, p.standard_cost_usd, p.saving_usd,
            });
        } else {
            print("queued {s}  [{s}]  tier {s}  (no model clears the bar yet)\n", .{ id, job.class, tier.toString() });
        }
        if (deadline > 0) print("  deadline    {d}  (in {d}s)\n", .{ deadline, deadline - now });
        print("  dispatch    router queue next   (or: python3 tools/queue_run.py)\n", .{});
        return;
    }

    const jobs = try queue.load(arena, io, cat.Paths.queue);

    if (std.mem.eql(u8, sub, "list") or std.mem.eql(u8, sub, "")) {
        const p = try queue.plan(arena, mf.models, &reg, &led, jobs, now);
        if (json) {
            var objs = std.ArrayList(QueueJobJson).empty;
            for (p.release) |r| try objs.append(arena, releaseJson(r));
            for (p.hold) |h| try objs.append(arena, try holdJson(arena, mf.models, &reg, &led, h, now));
            const s = try std.json.Stringify.valueAlloc(arena, objs.items, .{});
            out(s);
            out("\n");
            return;
        }
        try printQueue(arena, p, jobs, mf.models, &reg, &led, now);
        return;    }

    if (std.mem.eql(u8, sub, "next")) {
        const p = try queue.plan(arena, mf.models, &reg, &led, jobs, now);
        if (json) {
            var objs = std.ArrayList(QueueJobJson).empty;
            for (p.release) |r| try objs.append(arena, releaseJson(r));
            const s = try std.json.Stringify.valueAlloc(arena, objs.items, .{});
            out(s);
            out("\n");
            return;
        }
        if (p.release.len == 0) {
            print("nothing to dispatch now\n", .{});
            if (p.window_in_seconds > 0) print("  batch window opens in {d}h\n", .{@divFloor(p.window_in_seconds, 3600)});
            return;
        }
        print("\nREADY TO DISPATCH ({d} job(s), projected saving ${d:.6})\n", .{ p.release.len, p.saving_usd });
        for (p.release) |r| {
            print("  {s}  [{s}] tier {s} ({s})\n", .{ r.job.id, r.job.class, r.tier.toString(), r.reason });
            print("      {s}  ${d:.6}  (interactive ${d:.6}, saves ${d:.6})\n", .{
                r.choice.model.ref, r.cost_usd, r.standard_cost_usd, r.saving_usd,
            });
        }
        print("\n", .{});
        return;
    }

    if (std.mem.eql(u8, sub, "cancel") or std.mem.eql(u8, sub, "fail") or std.mem.eql(u8, sub, "done")) {
        const id: []const u8 = if (pos.len > 1) pos[1] else "";
        if (id.len == 0) {
            print("usage: router queue {s} <id>\n", .{sub});
            return;
        }
        const job = queue.find(jobs, id) orelse {
            print("no such job: {s}\n", .{id});
            return;
        };

        if (std.mem.eql(u8, sub, "cancel")) {
            try queue.setState(arena, io, cat.Paths.queue, id, .cancelled, now, "", 0, "");
            print("cancelled {s}\n", .{id});
            return;
        }
        if (std.mem.eql(u8, sub, "fail")) {
            const note = flagValue(items, "--note") orelse "";
            try queue.setState(arena, io, cat.Paths.queue, id, .failed, now, "", 0, note);
            print("failed {s}{s}{s}\n", .{ id, if (note.len > 0) "  " else "", note });
            return;
        }

        // done: book the spend against the ledger as well as closing the job, so
        // the shadow prices see work that the queue ran.
        const model = flagValue(items, "--model") orelse "";
        const cached = if (flagValue(items, "--cached")) |v| (std.fmt.parseInt(u64, v, 10) catch 0) else 0;
        var bucket: []const u8 = "";
        var cost: f64 = if (flagValue(items, "--cost")) |v| (std.fmt.parseFloat(f64, v) catch 0) else 0;
        if (model.len > 0) {
            for (mf.models) |m| {
                if (!std.mem.eql(u8, m.ref, model)) continue;
                bucket = m.bucket;
                if (cost == 0) {
                    // Book what was actually paid: the tiered price, not list.
                    cost = policy.tieredCashCost(m, .{
                        .in_tokens = @floatFromInt(job.in_tok),
                        .out_tokens = @floatFromInt(job.out_tok),
                    }, reg.tierMultiplier(m.provider, job.tier));
                }
                break;
            }
        }
        if (bucket.len > 0 and cost > 0) {
            try cat.appendRecord(arena, io, cat.Paths.log, .{
                .t = "e",
                .ts = now,
                .bucket = bucket,
                .model = model,
                .class = job.class,
                .in_tok = job.in_tok,
                .out_tok = job.out_tok,
                .cost = cost,
                .cached_tok = cached,
            });
        }
        try queue.setState(arena, io, cat.Paths.queue, id, .done, now, model, cost, "");
        print("done {s}  ${d:.6}{s}{s}\n", .{
            id,
            cost,
            if (bucket.len > 0) "  booked to " else "  (not booked: no --model)",
            bucket,
        });
        return;
    }

    print("unknown queue subcommand '{s}'\n", .{sub});
    print("  router queue add \"<task>\" [--tier T] [--in SECONDS] [--est-in N] [--est-out N]\n", .{});
    print("  router queue list [--json]\n", .{});
    print("  router queue next [--json]\n", .{});
    print("  router queue done <id> --model M [--cost USD] [--cached N]\n", .{});
    print("  router queue fail <id> [--note TEXT]\n", .{});
    print("  router queue cancel <id>\n", .{});
}

fn releaseJson(r: queue.Release) QueueJobJson {
    return .{
        .id = r.job.id,
        .state = r.job.state.toString(),
        .task = r.job.task,
        .class = r.job.class,
        .tier = r.tier.toString(),
        .requested_tier = r.job.tier.toString(),
        .reason = r.reason,
        .releasable = true,
        .model = r.choice.model.ref,
        .provider = r.choice.model.provider,
        .bucket = r.choice.bucket.id,
        .capability = r.choice.model.cap,
        .in_tok = r.job.in_tok,
        .out_tok = r.job.out_tok,
        .deadline = r.job.deadline,
        .cost_usd = r.cost_usd,
        .standard_cost_usd = r.standard_cost_usd,
        .saving_usd = r.saving_usd,
    };
}

fn holdJson(
    arena: std.mem.Allocator,
    models: []const cat.Model,
    reg: *const cat.Registry,
    led: *const cat.Ledger,
    h: queue.Hold,
    now: i64,
) !QueueJobJson {
    var obj = QueueJobJson{
        .id = h.job.id,
        .state = h.job.state.toString(),
        .task = h.job.task,
        .class = h.job.class,
        .tier = h.job.tier.toString(),
        .requested_tier = h.job.tier.toString(),
        .reason = h.reason,
        .in_tok = h.job.in_tok,
        .out_tok = h.job.out_tok,
        .deadline = h.job.deadline,
    };
    if (try queue.projectedSaving(arena, models, reg, led, h.job, now)) |p| {
        obj.model = p.choice.model.ref;
        obj.provider = p.choice.model.provider;
        obj.bucket = p.choice.bucket.id;
        obj.capability = p.choice.model.cap;
        obj.cost_usd = p.cost_usd;
        obj.standard_cost_usd = p.standard_cost_usd;
        obj.saving_usd = p.saving_usd;
    }
    return obj;
}

fn printQueue(
    arena: std.mem.Allocator,
    p: queue.Plan,
    jobs: []const queue.Job,
    models: []const cat.Model,
    reg: *const cat.Registry,
    led: *const cat.Ledger,
    now: i64,
) !void {
    print("\nDEFERRABLE QUEUE  ({d} job(s), {d} pending)\n", .{ jobs.len, queue.pendingCount(jobs) });
    if (jobs.len == 0) {
        print("  empty. add work with: router queue add \"<task>\" --tier batch\n", .{});
        return;
    }
    print("  {s:<22} {s:<9} {s:<9} {s:<7} {s:<38} {s:>11} {s:>10}  {s}\n", .{
        "id", "state", "tier", "class", "model", "cost (list)", "saving", "note",
    });
    for (p.release) |r| {
        print("  {s:<22} {s:<9} {s:<9} {s:<7} {s:<38} ${d:>10.6} ${d:>9.6}  {s}\n", .{
            r.job.id, r.job.state.toString(), r.tier.toString(), r.job.class, r.choice.model.ref, r.cost_usd, r.saving_usd, "ready",
        });
    }

    // A held job still has a price, and it is the interesting one: what waiting
    // is worth. Sum it too, so the queue's whole value is on one line.
    var total_saving: f64 = 0;
    for (p.hold) |h| {
        const proj = try queue.projectedSaving(arena, models, reg, led, h.job, now);
        if (proj) |pj| {
            total_saving += pj.saving_usd;
            print("  {s:<22} {s:<9} {s:<9} {s:<7} {s:<38} ${d:>10.6} ${d:>9.6}  {s}\n", .{
                h.job.id, h.job.state.toString(), h.job.tier.toString(), h.job.class, pj.choice.model.ref, pj.cost_usd, pj.saving_usd, h.reason,
            });
        } else {
            print("  {s:<22} {s:<9} {s:<9} {s:<7} {s:<38} {s:>11} {s:>10}  {s}\n", .{
                h.job.id, h.job.state.toString(), h.job.tier.toString(), h.job.class, "-", "-", "-", h.reason,
            });
        }
    }

    print("\n  ready now: {d}  projected saving ${d:.6}\n", .{ p.release.len, p.saving_usd });
    print("  deferring everything pending saves ${d:.6} against running it interactively\n", .{total_saving + p.saving_usd});
    if (p.window_in_seconds > 0) {
        print("  batch window (UTC {d}:00-{d}:00) opens in {d}h\n", .{
            reg.queue.batch_window_start_hour,
            reg.queue.batch_window_end_hour,
            @divFloor(p.window_in_seconds, 3600),
        });
    } else {
        print("  batch window is open now\n", .{});
    }
    print("\n", .{});
}

fn cmdPick(arena: std.mem.Allocator, mf: cat.ModelsFile, reg: cat.Registry, led: cat.Ledger, isession: cat.Session, io: std.Io, now: i64, lset: ?*const cat.LambdaSet, pin: cat.Pin, items: []const []const u8, json: bool) !void {
    const task = firstPositional(items);
    var opts = decide.Options{
        .auto = hasFlag(items, "--auto"),
        .fresh = hasFlag(items, "--fresh"),
        .tier = tierOf(items),
    };
    if (flagValue(items, "--est-in")) |v| {
        if (std.fmt.parseFloat(f64, v)) |n| {
            opts.est_in = n;
        } else |_| {}
    }
    if (flagValue(items, "--est-out")) |v| {
        if (std.fmt.parseFloat(f64, v)) |n| {
            opts.est_out = n;
        } else |_| {}
    }

    // Shared with the daemon (src/decide.zig), so both report identically.
    const o = (try decide.decide(arena, io, mf, reg, led, isession, now, lset, pin, task, opts)) orelse {
        print("no model clears the bar for [{s}]\n", .{core.classify(task).toString()});
        return;
    };
    if (json) {
        out(o.json);
        out("\n");
        return;
    }
    decide.printHuman(o, &reg, &led, now);
}

fn cmdPool(arena: std.mem.Allocator, mf: cat.ModelsFile, reg: cat.Registry, led: cat.Ledger, now: i64, lset: ?*const cat.LambdaSet, json: bool) !void {
    const classes = [_]core.TaskClass{ .trivial, .code, .hard, .plan };
    const est = policy.Est.fixed(8000, 1500);
    _ = json;
    print("\nBEST PER CLASS (top 3 by effective cost)\n", .{});
    for (classes) |cl| {
        print("  [{s}] bar {d}\n", .{ cl.toString(), policy.barFor(cl, &reg) });
        const r = try policy.ranked(arena, mf.models, &reg, &led, now, lset, .{ .class = cl, .est = est, .bar = policy.barFor(cl, &reg) });
        var shown: usize = 0;
        for (r) |ch| {
            if (shown >= 3) break;
            print("      {s:<48} cap {d:<3} lam {d:.2}  eff ~${d:.6}\n", .{ ch.model.ref, ch.model.cap, ch.lambda, ch.cost.v });
            shown += 1;
        }
        if (shown == 0) print("      (none)\n", .{});
    }
    print("\n  HEAD bar {d}\n", .{reg.head_bar});
    const hr = try policy.ranked(arena, mf.models, &reg, &led, now, lset, .{ .class = .code, .est = est, .bar = reg.head_bar, .require_fit = false });
    if (hr.len > 0) print("      {s:<48} cap {d:<3} lam {d:.2}  eff ~${d:.6}\n", .{ hr[0].model.ref, hr[0].model.cap, hr[0].lambda, hr[0].cost.v }) else print("      (none)\n", .{});
    print("\n", .{});
}

const LedgerBucketJson = struct {
    id: []const u8,
    provider: []const u8,
    kind: []const u8,
    granted_usd: ?f64 = null,
    spent_usd: f64 = 0,
    left_usd: ?f64 = null,
    lambda: f64 = 0,
    /// "dual" when it came from `rebalance`, "heur" from the analytic fallback.
    source: []const u8 = "heur",
    utilization_pct: ?f64 = null,
    warn_level: u8 = 0,
    note: []const u8 = "",
};

const LedgerJson = struct {
    command: []const u8 = "ledger",
    buckets: []const LedgerBucketJson,
    events: usize = 0,
    cached_tok: u64 = 0,
    input_tok: u64 = 0,
    cache_pct: ?f64 = null,
};

fn cmdLedger(arena: std.mem.Allocator, reg: cat.Registry, led: cat.Ledger, now: i64, lset: ?*const cat.LambdaSet, json: bool) !void {
    var cached: u64 = 0;
    var input: u64 = 0;
    for (led.events) |e| {
        cached += e.cached_tok;
        input += e.in_tok;
    }
    const cache_pct: ?f64 = if (input > 0)
        @as(f64, @floatFromInt(cached)) / @as(f64, @floatFromInt(input)) * 100.0
    else
        null;

    if (json) {
        var rows = std.ArrayList(LedgerBucketJson).empty;
        for (reg.buckets) |*b| {
            const st = led.state(b.id);
            const dual = if (lset) |ls| ls.get(b.id, now) else null;
            const lam = dual orelse policy.lambda(b, st, now, reg.lambda_overrides);
            const pct = policy.utilization(&reg, &led, b, now);
            try rows.append(arena, .{
                .id = b.id,
                .provider = b.provider,
                .kind = @tagName(b.kind),
                .granted_usd = b.granted_usd,
                .spent_usd = st.spent_usd,
                .left_usd = if (b.granted_usd) |g| g - st.spent_usd else null,
                .lambda = lam,
                .source = if (dual != null) "dual" else "heur",
                .utilization_pct = pct,
                .warn_level = if (pct) |p| policy.warnLevel(&reg, p) else 0,
                .note = b.note,
            });
        }
        const out_json = LedgerJson{
            .buckets = rows.items,
            .events = led.events.len,
            .cached_tok = cached,
            .input_tok = input,
            .cache_pct = cache_pct,
        };
        const s = try std.json.Stringify.valueAlloc(arena, out_json, .{});
        out(s);
        out("\n");
        return;
    }

    print("\nBUDGET LEDGER\n", .{});
    for (reg.buckets) |*b| {
        const st = led.state(b.id);
        const dual = if (lset) |ls| ls.get(b.id, now) else null;
        const lam = dual orelse policy.lambda(b, st, now, reg.lambda_overrides);
        const pct = policy.utilization(&reg, &led, b, now);
        if (b.granted_usd) |g| {
            const left = g - st.spent_usd;
            print("  {s:<18} {s:<15} spent ${d:.4}/{d:.2}  left ${d:.4}  lam {d:.2}", .{ b.id, @tagName(b.kind), st.spent_usd, g, left, lam });
        } else {
            print("  {s:<18} {s:<15} (unmetered)                lam {d:.2}", .{ b.id, @tagName(b.kind), lam });
        }
        print(" {s}", .{if (dual != null) "[dual]" else "[heur]"});
        if (pct) |p| {
            const lvl = policy.warnLevel(&reg, p);
            if (lvl > 0) print(" [{d:.0}% warn {d}]", .{ p, lvl }) else print(" [{d:.0}%]", .{p});
        }
        print("\n", .{});
    }
    if (cache_pct) |p| {
        print("  cache: {d} of {d} input tokens served from cache ({d:.1}%)\n", .{ cached, input, p });
    }
    print("  events: {d}\n\n", .{led.events.len});
}

fn cmdRecord(arena: std.mem.Allocator, mf: cat.ModelsFile, reg: cat.Registry, led: cat.Ledger, io: std.Io, now: i64, items: []const []const u8) !void {
    _ = reg;
    const bucket = flagValue(items, "--bucket") orelse {
        print("record needs --bucket\n", .{});
        return;
    };
    const model = flagValue(items, "--model") orelse "";
    const klass = flagValue(items, "--class") orelse "";
    const in_tok = if (flagValue(items, "--in")) |v| (std.fmt.parseInt(u64, v, 10) catch 0) else 0;
    const out_tok = if (flagValue(items, "--out")) |v| (std.fmt.parseInt(u64, v, 10) catch 0) else 0;
    const cached_tok = if (flagValue(items, "--cached")) |v| (std.fmt.parseInt(u64, v, 10) catch 0) else 0;
    var cost: f64 = if (flagValue(items, "--cost")) |v| (std.fmt.parseFloat(f64, v) catch 0) else 0;
    if (cost == 0 and model.len > 0) {
        for (mf.models) |m| {
            if (std.mem.eql(u8, m.ref, model)) {
                cost = policy.cashCost(m, .{ .in_tokens = @floatFromInt(in_tok), .out_tokens = @floatFromInt(out_tok) });
                break;
            }
        }
    }

    _ = led; // state is derived from the log at read time

    try cat.appendRecord(arena, io, cat.Paths.log, .{
        .t = "e", .ts = now, .bucket = bucket, .model = model, .class = klass,
        .in_tok = in_tok, .out_tok = out_tok, .cost = cost, .cached_tok = cached_tok,
    });
    print("recorded ${d:.6} on {s} ({s})\n", .{ cost, bucket, model });
}

fn cmdObserve(arena: std.mem.Allocator, led: cat.Ledger, io: std.Io, now: i64, items: []const []const u8) !void {
    const model = flagValue(items, "--model") orelse {
        print("observe needs --model\n", .{});
        return;
    };
    const remaining = if (flagValue(items, "--remaining")) |v| (std.fmt.parseInt(u64, v, 10) catch null) else null;
    const limit = if (flagValue(items, "--limit")) |v| (std.fmt.parseInt(u64, v, 10) catch null) else null;
    const reset = if (flagValue(items, "--reset")) |v| (std.fmt.parseInt(i64, v, 10) catch 0) else 0;

    _ = led; // state is derived from the log at read time

    try cat.appendRecord(arena, io, cat.Paths.log, .{
        .t = "o", .ts = now, .model = model,
        .remaining = remaining, .limit = limit, .reset_at = reset,
    });
    print("observed {s} remaining={?d} limit={?d}\n", .{ model, remaining, limit });
}

fn cmdRebalance(arena: std.mem.Allocator, mf: cat.ModelsFile, reg: cat.Registry, led: cat.Ledger, io: std.Io, now: i64, json: bool) !void {
    const rep = try policy.rebalance(arena, mf.models, &reg, &led, now);
    const set = cat.LambdaSet{
        .computed_at = now,
        .source = rep.source,
        .ttl_seconds = 86400,
        .demand_events = rep.demand_events,
        .entries = rep.entries,
    };
    try cat.writeJson(arena, io, cat.Paths.lambdas, set);

    if (json) {
        const s = try std.json.Stringify.valueAlloc(arena, set, .{});
        out(s);
        out("\n");
        return;
    }
    print("\nREBALANCE [{s}]  demand={d:.0} events  iters={d}\n", .{ rep.source, rep.demand_events, rep.iterations });
    print("  {s:<18} {s:>8}  {s:>12}  {s:>10}  {s}\n", .{ "bucket", "lambda", "usage_usd", "remaining", "binding" });
    for (rep.entries) |e| {
        if (e.remaining_usd) |b| {
            print("  {s:<18} {d:>8.3}  {d:>12.4}  {d:>10.2}  {s}\n", .{ e.bucket, e.lambda, e.usage_usd, b, if (e.binding) "BINDING" else "" });
        } else {
            print("  {s:<18} {d:>8.3}  {d:>12.4}  {s:>10}  {s}\n", .{ e.bucket, e.lambda, e.usage_usd, "unmetered", "" });
        }
    }
    print("  -> wrote {s}\n\n", .{cat.Paths.lambdas});
}

fn printHelp() void {
    print(
        \\router - spend-aware, expiry-first model router
        \\
        \\Usage: router <command> [args] [--json]
        \\
        \\  head              cheapest model clearing the HEAD capability bar
        \\  pick "<task>"     classify the task, then pick the cheapest capable model
        \\                    flags: --est-in N  --est-out N  --auto  --fresh
        \\                           --tier standard|flex|batch
        \\  session           show the active model (session affinity)
        \\  newsession        forget the session (next pick starts fresh)
        \\  profile           show which providers are in use
        \\  pool              best 3 models per task class (+ head)
        \\  ledger            budget buckets, spend, shadow price, warnings
        \\  rebalance         solve the LP dual over recent demand -> shadow prices
        \\  compact           fold old log events into the snapshot (keeps reads small)
        \\  backtest          replay the log under each policy and compare the cost
        \\                    flags: --tier standard|flex|batch
        \\  queue             deferrable work: hold it, then release it into a cheap tier
        \\                    add "<task>" [--tier batch|flex|standard] [--in SECONDS|--by EPOCH]
        \\                    list [--json] | next [--json] | done <id> --model M | fail <id>
        \\                    cancel <id>
        \\  serve             run a daemon on --socket (.run/router.sock) for the hook
        \\  pin <ref>         force one model (overrides cost routing until unpin)
        \\  unpin             clear the pin, back to automatic routing
        \\  record            --bucket B --model M --class C --in N --out N [--cost USD]
        \\  observe           --model M --remaining R --limit L [--reset EPOCH]
        \\  --version, -v     version
        \\  --help, -h        this help
        \\
        \\
    , .{});
}
