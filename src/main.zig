const std = @import("std");
const core = @import("core.zig");
const cat = @import("catalog.zig");
const policy = @import("policy.zig");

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

    const mf = cat.readJson(cat.ModelsFile, arena, io, cat.Paths.models) catch {
        warn("[router] could not read {s} - run: python3 tools/build_catalog.py\n", .{cat.Paths.models});
        return error.NoCatalog;
    };
    const reg = try cat.readJson(cat.Registry, arena, io, cat.Paths.registry);
    const led = cat.readJsonOr(cat.Ledger, arena, io, cat.Paths.ledger, .{});
    const now = policy.nowSec(io);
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
    } else if (std.mem.eql(u8, cmd, "rebalance")) {
        try cmdRebalance(arena, mf, reg, led, io, now, json);
    } else if (std.mem.eql(u8, cmd, "record")) {
        try cmdRecord(arena, mf, reg, led, io, now, items);
    } else if (std.mem.eql(u8, cmd, "observe")) {
        try cmdObserve(arena, led, io, now, items);
    } else {
        print("unknown command '{s}'\n", .{cmd});
        printHelp();
    }
}

const PickJson = struct {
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
};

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
fn resolvePin(pin: cat.Pin, mf: cat.ModelsFile, reg: *const cat.Registry, led: *const cat.Ledger, now: i64, est: policy.Est) ?policy.Choice {
    if (pin.ref.len == 0) return null;
    for (mf.models) |*m| {
        if (!std.mem.eql(u8, m.ref, pin.ref)) continue;
        const b = reg.bucket(m.bucket) orelse return null;
        const st = led.state(m.bucket);
        if (!policy.viable(b, st)) return null;
        const lam = policy.lambdaOf(b, st, now, reg.lambda_overrides, null);
        return .{
            .model = m,
            .bucket = b,
            .lambda = lam,
            .cost = policy.effectiveCost(m.*, lam, est),
            .cash = policy.cashCost(m.*, est),
            .bar = 0,
        };
    }
    return null;
}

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

fn cmdPick(arena: std.mem.Allocator, mf: cat.ModelsFile, reg: cat.Registry, led: cat.Ledger, isession: cat.Session, io: std.Io, now: i64, lset: ?*const cat.LambdaSet, pin: cat.Pin, items: []const []const u8, json: bool) !void {
    const task = firstPositional(items);
    const class = core.classify(task);
    var est = policy.Est.forPrompt(task);
    if (flagValue(items, "--est-in")) |v| est.in_tokens = std.fmt.parseFloat(f64, v) catch est.in_tokens;
    if (flagValue(items, "--est-out")) |v| est.out_tokens = std.fmt.parseFloat(f64, v) catch est.out_tokens;
    const c = policy.Constraints{ .class = class, .est = est, .bar = policy.barFor(class, &reg), .require_fit = true };

    if (!json) print("\nTASK [{s}] \"{s}\"\n", .{ class.toString(), task });

    // 1) An explicit pin wins, unless --auto.
    if (!hasFlag(items, "--auto")) {
        if (resolvePin(pin, mf, &reg, &led, now, est)) |choice| {
            try emitPick(arena, .{
                .command = "pick",
                .class = class,
                .pinned = true,
                .session_turns = isession.turns,
            }, choice, &reg, &led, now, json);
            return;
        }
    }

    // 2) Session affinity, with a graceful swap before the budget runs out.
    const current = if (hasFlag(items, "--fresh")) "" else isession.ref;
    const p = (try policy.planTurn(arena, mf.models, &reg, &led, now, lset, current, c)) orelse {
        print("no model clears the bar for [{s}]\n", .{class.toString()});
        return;
    };

    // Remember what we are using, so subsequent turns stay put.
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
    try emitPick(arena, .{
        .command = "pick",
        .class = class,
        .swapped = leaving,
        .reason = if (leaving) p.reason.toString() else "none",
        .prev_ref = if (leaving) isession.ref else "",
        .session_turns = next_session.turns,
    }, p.choice, &reg, &led, now, json);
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
    var cost: f64 = if (flagValue(items, "--cost")) |v| (std.fmt.parseFloat(f64, v) catch 0) else 0;
    if (cost == 0 and model.len > 0) {
        for (mf.models) |m| {
            if (std.mem.eql(u8, m.ref, model)) {
                cost = policy.cashCost(m, .{ .in_tokens = @floatFromInt(in_tok), .out_tokens = @floatFromInt(out_tok) });
                break;
            }
        }
    }

    var bst = std.ArrayList(cat.BucketState).empty;
    var found = false;
    for (led.buckets) |s| {
        if (std.mem.eql(u8, s.id, bucket)) {
            try bst.append(arena, .{ .id = s.id, .spent_usd = s.spent_usd + cost, .spent_7d_usd = s.spent_7d_usd + cost });
            found = true;
        } else try bst.append(arena, s);
    }
    if (!found) try bst.append(arena, .{ .id = bucket, .spent_usd = cost, .spent_7d_usd = cost });

    var evs = std.ArrayList(cat.Event).empty;
    try evs.appendSlice(arena, led.events);
    try evs.append(arena, .{ .ts = now, .bucket = bucket, .model = model, .class = klass, .in_tok = in_tok, .out_tok = out_tok, .cost = cost });

    const newled = cat.Ledger{ .updated_at = now, .buckets = bst.items, .observed = led.observed, .events = evs.items };
    try cat.writeJson(arena, io, cat.Paths.ledger, newled);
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

    var obs = std.ArrayList(cat.Observed).empty;
    var found = false;
    for (led.observed) |o| {
        if (std.mem.eql(u8, o.model, model)) {
            try obs.append(arena, .{ .model = model, .remaining = remaining, .limit = limit, .reset_at = reset });
            found = true;
        } else try obs.append(arena, o);
    }
    if (!found) try obs.append(arena, .{ .model = model, .remaining = remaining, .limit = limit, .reset_at = reset });

    const newled = cat.Ledger{ .updated_at = now, .buckets = led.buckets, .observed = obs.items, .events = led.events };
    try cat.writeJson(arena, io, cat.Paths.ledger, newled);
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
        \\  session           show the active model (session affinity)
        \\  newsession        forget the session (next pick starts fresh)
        \\  profile           show which providers are in use
        \\  pool              best 3 models per task class (+ head)
        \\  ledger            budget buckets, spend, shadow price, warnings
        \\  rebalance         solve the LP dual over recent demand -> shadow prices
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
