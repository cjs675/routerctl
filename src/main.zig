const std = @import("std");
const core = @import("core.zig");
const cat = @import("catalog.zig");
const policy = @import("policy.zig");
const decide = @import("decide.zig");
const serve = @import("serve.zig");
const backtest = @import("backtest.zig");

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
        cmdLedger(reg, led, now, lp, json);
    } else if (std.mem.eql(u8, cmd, "backtest")) {
        try cmdBacktest(arena, mfa, reg, led, items);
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

fn cmdLedger(reg: cat.Registry, led: cat.Ledger, now: i64, lset: ?*const cat.LambdaSet, json: bool) void {
    _ = json;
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
    var cached: u64 = 0;
    var input: u64 = 0;
    for (led.events) |e| {
        cached += e.cached_tok;
        input += e.in_tok;
    }
    if (input > 0) {
        const pct = @as(f64, @floatFromInt(cached)) / @as(f64, @floatFromInt(input)) * 100.0;
        print("  cache: {d} of {d} input tokens served from cache ({d:.1}%)\n", .{ cached, input, pct });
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
