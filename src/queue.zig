//! The deferrable-work queue: the scheduler half of the flex/batch feature.
//!
//! Routing alone cannot time-shift anything. `--tier flex` decides *where* a turn
//! goes; it does not decide *when*. Deferrable, non-interactive work (overnight
//! jobs, bulk summaries, test triage) should be held and released into a
//! provider's flex/batch tier, which runs at about half price -- and that is a
//! scheduling question, which is what this file answers.
//!
//! State is an append-only log (`data/queue.ndjson`), the same design as the spend
//! ledger: `add` and `state` records append one JSON line under an exclusive lock
//! and the view is folded on read, so writes stay O(1) and two producers cannot
//! lose each other's jobs.
//!
//! The policy is pure. `plan()` takes the folded jobs plus the clock and reports
//! which jobs may be released now, at which tier, on which model, and what that
//! saves against running the same turn interactively. The one rule worth stating
//! up front: a deadline beats a discount. A job that would miss its deadline by
//! waiting for the window is promoted to a tier that runs immediately, because
//! half price on work that arrives too late is not a saving.
const std = @import("std");
const cat = @import("catalog.zig");
const core = @import("core.zig");
const policy = @import("policy.zig");

pub const JobState = enum {
    pending,
    running,
    done,
    failed,
    cancelled,

    pub fn toString(self: JobState) []const u8 {
        return @tagName(self);
    }

    pub fn fromString(s: []const u8) ?JobState {
        if (std.mem.eql(u8, s, "pending")) return .pending;
        if (std.mem.eql(u8, s, "running")) return .running;
        if (std.mem.eql(u8, s, "done")) return .done;
        if (std.mem.eql(u8, s, "failed")) return .failed;
        if (std.mem.eql(u8, s, "cancelled")) return .cancelled;
        return null;
    }

    pub fn isTerminal(self: JobState) bool {
        return self == .done or self == .failed or self == .cancelled;
    }
};

/// One job as the policy sees it: the folded result of its `add` plus every
/// `state` record that followed.
pub const Job = struct {
    id: []const u8 = "",
    created_at: i64 = 0,
    updated_at: i64 = 0,
    task: []const u8 = "",
    class: []const u8 = "",
    /// The tier the submitter asked to defer to.
    tier: cat.Tier = .batch,
    /// Epoch seconds by which the result is needed; 0 means "no deadline".
    deadline: i64 = 0,
    in_tok: u64 = 0,
    out_tok: u64 = 0,
    state: JobState = .pending,
    model: []const u8 = "",
    cost_usd: f64 = 0,
    note: []const u8 = "",
};

/// A line in the queue log. `t` discriminates: "add" opens a job, "state" moves it.
pub const Rec = struct {
    t: []const u8 = "",
    id: []const u8 = "",
    ts: i64 = 0,
    task: []const u8 = "",
    class: []const u8 = "",
    tier: []const u8 = "",
    deadline: i64 = 0,
    in_tok: u64 = 0,
    out_tok: u64 = 0,
    state: []const u8 = "",
    model: []const u8 = "",
    cost: f64 = 0,
    note: []const u8 = "",
};

/// Append a job and return the id it was given.
///
/// The id is assigned *here*, under the append lock, and not by the caller. Two
/// jobs submitted in the same second with the same text would otherwise collide,
/// and a duplicate id makes the fold apply one job's state to another -- the
/// exact failure that made a 10-job bulk submit look like 3 jobs. Every append
/// adds exactly one line, so the line count is a sequence number that is unique
/// for as long as the lock is held. The queue is human-scale, so counting
/// newlines costs nothing; the lock is what makes this correct rather than merely
/// unlikely. `job.id` is ignored.
pub fn addJob(allocator: std.mem.Allocator, io: std.Io, path: []const u8, job: Job) ![]const u8 {
    const dir = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |d| try dir.createDirPath(io, d);
    const f = try dir.createFile(io, path, .{ .truncate = false, .lock = .exclusive });
    defer f.close(io);

    const size = (try f.stat(io)).size;
    // Safe to read through a second handle: every writer holds this lock, so the
    // bytes cannot change while we hold it.
    const existing = dir.readFileAlloc(io, path, allocator, std.Io.Limit.limited(64 << 20)) catch "";
    var seq: usize = 1;
    for (existing) |c| {
        if (c == '\n') seq += 1;
    }
    const id = try std.fmt.allocPrint(allocator, "q-{d}-{d}", .{ job.created_at, seq });

    const line = try std.json.Stringify.valueAlloc(allocator, Rec{
        .t = "add",
        .id = id,
        .ts = job.created_at,
        .task = job.task,
        .class = job.class,
        .tier = job.tier.toString(),
        .deadline = job.deadline,
        .in_tok = job.in_tok,
        .out_tok = job.out_tok,
    }, .{});

    var buf: [8192]u8 = undefined;
    var w = f.writer(io, &buf);
    try w.seekTo(size);
    try w.interface.writeAll(line);
    try w.interface.writeAll("\n");
    try w.flush();
    return id;
}

/// Move a job to a new state.
pub fn setState(
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    id: []const u8,
    state: JobState,
    now: i64,
    model: []const u8,
    cost: f64,
    note: []const u8,
) !void {
    try cat.appendLine(allocator, io, path, Rec{
        .t = "state",
        .id = id,
        .ts = now,
        .state = state.toString(),
        .model = model,
        .cost = cost,
        .note = note,
    });
}

/// Fold the queue log into the current view. A missing log is an empty queue.
pub fn load(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]Job {
    var jobs = std.ArrayList(Job).empty;
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, std.Io.Limit.limited(64 << 20)) catch return jobs.items;

    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |line| {
        if (line.len == 0) continue;
        const parsed = std.json.parseFromSlice(Rec, allocator, line, .{ .ignore_unknown_fields = true }) catch continue;
        const r = parsed.value;

        if (std.mem.eql(u8, r.t, "add")) {
            try jobs.append(allocator, .{
                .id = r.id,
                .created_at = r.ts,
                .updated_at = r.ts,
                .task = r.task,
                .class = r.class,
                .tier = cat.Tier.fromString(r.tier) orelse .batch,
                .deadline = r.deadline,
                .in_tok = r.in_tok,
                .out_tok = r.out_tok,
                .state = .pending,
            });
            continue;
        }
        if (std.mem.eql(u8, r.t, "state")) {
            for (jobs.items) |*j| {
                if (!std.mem.eql(u8, j.id, r.id)) continue;
                j.state = JobState.fromString(r.state) orelse j.state;
                j.model = r.model;
                j.cost_usd = r.cost;
                j.note = r.note;
                j.updated_at = r.ts;
                break;
            }
        }
    }
    return jobs.items;
}

pub fn find(jobs: []Job, id: []const u8) ?*Job {
    for (jobs) |*j| {
        if (std.mem.eql(u8, j.id, id)) return j;
    }
    return null;
}

/// Jobs still waiting to be dispatched, oldest first, so the queue is FIFO.
pub fn pendingCount(jobs: []const Job) usize {
    var n: usize = 0;
    for (jobs) |j| {
        if (j.state == .pending) n += 1;
    }
    return n;
}

// ---------------------------------------------------------------------------
// The off-peak window
// ---------------------------------------------------------------------------

/// Local hour of day (0-23), as UTC plus the configured offset.
pub fn localHour(now: i64, cfg: cat.QueueConfig) i64 {
    const offset: i64 = @as(i64, cfg.utc_offset_hours) * 3600;
    return @divFloor(@mod(now + offset, 86400), 3600);
}

/// Hours are local (UTC + `utc_offset_hours`). A window whose start and end are
/// equal is always open (the "no window" setting).
pub fn inWindow(now: i64, cfg: cat.QueueConfig) bool {
    const s: i64 = @intCast(cfg.batch_window_start_hour);
    const e: i64 = @intCast(cfg.batch_window_end_hour);
    if (s == e) return true;
    const hour = localHour(now, cfg);
    if (s < e) return hour >= s and hour < e;
    return hour >= s or hour < e; // wraps midnight
}

/// Seconds until the batch window next opens; 0 when it is already open.
pub fn secondsUntilWindow(now: i64, cfg: cat.QueueConfig) i64 {
    if (inWindow(now, cfg)) return 0;
    const s: i64 = @intCast(cfg.batch_window_start_hour);
    const hour = localHour(now, cfg);
    var delta = s - hour;
    if (delta <= 0) delta += 24;
    return delta * 3600;
}

/// True when waiting for the window would eat into the deadline's head-room, so
/// the job should be promoted to a tier that runs now. A deadline beats a discount.
pub fn urgent(job: *const Job, now: i64, cfg: cat.QueueConfig) bool {
    if (job.deadline <= 0) return false;
    const wait = secondsUntilWindow(now, cfg);
    return now + wait + @as(i64, @intCast(cfg.deadline_slack_seconds)) >= job.deadline;
}

// ---------------------------------------------------------------------------
// The scheduling policy
// ---------------------------------------------------------------------------

pub const Hold = struct {
    job: *const Job,
    reason: []const u8,
};

pub const Release = struct {
    job: *const Job,
    /// The tier to dispatch at. This is the job's own tier unless the window or
    /// the deadline changed it.
    tier: cat.Tier,
    reason: []const u8,
    choice: policy.Choice,
    /// Projected cost at `tier`.
    cost_usd: f64,
    /// Projected cost of the same turn run interactively.
    standard_cost_usd: f64,
    /// `standard_cost_usd - cost_usd`, never negative.
    saving_usd: f64,
};

pub const Plan = struct {
    release: []Release,
    hold: []Hold,
    /// Total projected saving across everything releasable now.
    saving_usd: f64,
    /// Seconds until the batch window opens; 0 when it is open.
    window_in_seconds: i64,
};

/// Which tier a job should run at right now, or null to hold it.
pub const Route = struct {
    tier: cat.Tier,
    reason: []const u8,
};

/// The scheduling rule, on its own so it can be reasoned about and tested apart
/// from model selection.
pub fn routeFor(job: *const Job, now: i64, cfg: cat.QueueConfig) ?Route {
    switch (job.tier) {
        // Never deferred in the first place: run it.
        .standard => return .{ .tier = .standard, .reason = "immediate" },
        // Flex is the cheap-but-available tier; it is not held.
        .flex => return .{ .tier = .flex, .reason = "immediate" },
        .batch => {
            if (inWindow(now, cfg)) return .{ .tier = .batch, .reason = "in_window" };
            if (urgent(job, now, cfg)) return .{ .tier = .flex, .reason = "deadline_promoted" };
            return null;
        },
    }
}

/// Decide what may be dispatched now. Drives the real `policy.pick`, so the
/// projected costs describe the shipping policy rather than a copy of it.
pub fn plan(
    allocator: std.mem.Allocator,
    models: []const cat.Model,
    reg: *const cat.Registry,
    ledger: *const cat.Ledger,
    jobs: []Job,
    now: i64,
) !Plan {
    var release = std.ArrayList(Release).empty;
    var hold = std.ArrayList(Hold).empty;
    var saving: f64 = 0;

    for (jobs) |*job| {
        if (job.state != .pending) {
            try hold.append(allocator, .{ .job = job, .reason = job.state.toString() });
            continue;
        }

        const route = routeFor(job, now, reg.queue) orelse {
            try hold.append(allocator, .{ .job = job, .reason = "outside_window" });
            continue;
        };

        const class = core.TaskClass.fromString(job.class) orelse .code;
        const est = policy.Est.fixed(@floatFromInt(job.in_tok), @floatFromInt(job.out_tok));
        const bar = policy.barFor(class, reg);

        // The tier we would like, then the interactive price of the same turn.
        const chosen = (try policy.pick(allocator, models, reg, ledger, now, null, .{
            .class = class,
            .est = est,
            .bar = bar,
            .tier = route.tier,
        })) orelse blk: {
            // Nothing clears the bar at that tier: try the safe one before giving up.
            break :blk try policy.pick(allocator, models, reg, ledger, now, null, .{
                .class = class,
                .est = est,
                .bar = bar,
                .tier = .standard,
            });
        } orelse {
            try hold.append(allocator, .{ .job = job, .reason = "no_model" });
            continue;
        };

        const interactive = (try policy.pick(allocator, models, reg, ledger, now, null, .{
            .class = class,
            .est = est,
            .bar = bar,
            .tier = .standard,
        })) orelse chosen;

        const cost = chosen.cash;
        const std_cost = interactive.cash;
        const saved = if (std_cost > cost) std_cost - cost else 0;
        saving += saved;

        try release.append(allocator, .{
            .job = job,
            .tier = route.tier,
            .reason = route.reason,
            .choice = chosen,
            .cost_usd = cost,
            .standard_cost_usd = std_cost,
            .saving_usd = saved,
        });
    }

    return .{
        .release = release.items,
        .hold = hold.items,
        .saving_usd = saving,
        .window_in_seconds = secondsUntilWindow(now, reg.queue),
    };
}

/// Projected saving for a job that is not releasable yet, so `queue list` can
/// still say what waiting is worth.
pub fn projectedSaving(
    allocator: std.mem.Allocator,
    models: []const cat.Model,
    reg: *const cat.Registry,
    ledger: *const cat.Ledger,
    job: *const Job,
    now: i64,
) !?Release {
    if (job.state != .pending) return null;
    const class = core.TaskClass.fromString(job.class) orelse .code;
    const est = policy.Est.fixed(@floatFromInt(job.in_tok), @floatFromInt(job.out_tok));
    const bar = policy.barFor(class, reg);

    const chosen = (try policy.pick(allocator, models, reg, ledger, now, null, .{
        .class = class,
        .est = est,
        .bar = bar,
        .tier = job.tier,
    })) orelse return null;

    const interactive = (try policy.pick(allocator, models, reg, ledger, now, null, .{
        .class = class,
        .est = est,
        .bar = bar,
        .tier = .standard,
    })) orelse chosen;

    const saved = if (interactive.cash > chosen.cash) interactive.cash - chosen.cash else 0;
    return .{
        .job = job,
        .tier = job.tier,
        .reason = "projected",
        .choice = chosen,
        .cost_usd = chosen.cash,
        .standard_cost_usd = interactive.cash,
        .saving_usd = saved,
    };
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "JobState round-trips and knows its terminal states" {
    for ([_]JobState{ .pending, .running, .done, .failed, .cancelled }) |s| {
        try std.testing.expectEqual(s, JobState.fromString(s.toString()).?);
    }
    try std.testing.expect(JobState.fromString("zombie") == null);
    try std.testing.expect(!JobState.pending.isTerminal());
    try std.testing.expect(!JobState.running.isTerminal());
    try std.testing.expect(JobState.done.isTerminal());
    try std.testing.expect(JobState.failed.isTerminal());
    try std.testing.expect(JobState.cancelled.isTerminal());
}

test "the batch window wraps midnight and can be disabled" {
    const cfg = cat.QueueConfig{ .batch_window_start_hour = 22, .batch_window_end_hour = 6 };
    const hour = 3600;
    // 21:00 closed, 22:00 open, 03:00 open (after the wrap), 06:00 closed.
    try std.testing.expect(!inWindow(21 * hour, cfg));
    try std.testing.expect(inWindow(22 * hour, cfg));
    try std.testing.expect(inWindow(3 * hour, cfg));
    try std.testing.expect(!inWindow(6 * hour, cfg));

    // A daytime window does not wrap.
    const day = cat.QueueConfig{ .batch_window_start_hour = 9, .batch_window_end_hour = 17 };
    try std.testing.expect(!inWindow(8 * hour, day));
    try std.testing.expect(inWindow(9 * hour, day));
    try std.testing.expect(inWindow(16 * hour, day));
    try std.testing.expect(!inWindow(17 * hour, day));

    // start == end means "always open", i.e. no window at all.
    const always = cat.QueueConfig{ .batch_window_start_hour = 0, .batch_window_end_hour = 0 };
    try std.testing.expect(inWindow(0, always));
    try std.testing.expect(inWindow(13 * hour, always));
}

test "secondsUntilWindow counts to the next opening" {
    const cfg = cat.QueueConfig{ .batch_window_start_hour = 22, .batch_window_end_hour = 6 };
    const hour = 3600;
    try std.testing.expectEqual(@as(i64, 0), secondsUntilWindow(23 * hour, cfg)); // open
    try std.testing.expectEqual(@as(i64, hour), secondsUntilWindow(21 * hour, cfg)); // 21:00 -> 22:00
    try std.testing.expectEqual(@as(i64, 15 * hour), secondsUntilWindow(7 * hour, cfg)); // 07:00 -> 22:00
}

test "the window follows the configured UTC offset, not silently UTC" {
    const hour = 3600;
    // 22:00-06:00 local at UTC+10 is 12:00-20:00 UTC.
    const plus10 = cat.QueueConfig{ .batch_window_start_hour = 22, .batch_window_end_hour = 6, .utc_offset_hours = 10 };
    try std.testing.expectEqual(@as(i64, 8), localHour(22 * hour, plus10)); // 22:00 UTC = 08:00 next day
    try std.testing.expect(inWindow(14 * hour, plus10)); // 14:00 UTC = 00:00 local: open
    try std.testing.expect(!inWindow(10 * hour, plus10)); // 10:00 UTC = 20:00 local: closed
    // 10:00 UTC -> local 20:00, so 2h until the 22:00 local opening.
    try std.testing.expectEqual(@as(i64, 2 * hour), secondsUntilWindow(10 * hour, plus10));

    // A negative offset works too: 22:00-06:00 local at UTC-5 is 03:00-11:00 UTC.
    const minus5 = cat.QueueConfig{ .batch_window_start_hour = 22, .batch_window_end_hour = 6, .utc_offset_hours = -5 };
    try std.testing.expectEqual(@as(i64, 21), localHour(2 * hour, minus5)); // 02:00 UTC = 21:00 local
    try std.testing.expect(inWindow(5 * hour, minus5)); // 05:00 UTC = 00:00 local: open
    try std.testing.expect(!inWindow(13 * hour, minus5)); // 13:00 UTC = 08:00 local: closed
}

test "a deadline beats a discount" {
    const cfg = cat.QueueConfig{ .batch_window_start_hour = 22, .batch_window_end_hour = 6, .deadline_slack_seconds = 1800 };
    const hour = 3600;

    // No deadline: waiting is free, so the job is not urgent.
    const open_ended = Job{ .id = "a", .tier = .batch, .deadline = 0 };
    try std.testing.expect(!urgent(&open_ended, 10 * hour, cfg));

    // 10:00, window opens in 12h, slack 30m: a deadline 13h away can wait
    // (10h + 12h + 0.5h = 22.5h < 23h)...
    const later = Job{ .id = "b", .tier = .batch, .deadline = 23 * hour };
    try std.testing.expect(!urgent(&later, 10 * hour, cfg));

    // ...but at 10:30 the same 22:00 deadline cannot: 10.5h + 11.5h + 0.5h
    // overshoots it, so the job must run now rather than miss it.
    const soon = Job{ .id = "c", .tier = .batch, .deadline = 22 * hour };
    try std.testing.expect(urgent(&soon, 10 * hour + 1800, cfg));

    // An already-missed deadline is certainly urgent.
    const late = Job{ .id = "d", .tier = .batch, .deadline = 9 * hour };
    try std.testing.expect(urgent(&late, 10 * hour, cfg));
}

test "routeFor holds batch work outside the window and promotes on deadline" {
    const cfg = cat.QueueConfig{ .batch_window_start_hour = 22, .batch_window_end_hour = 6, .deadline_slack_seconds = 1800 };
    const hour = 3600;

    const batch = Job{ .id = "b", .tier = .batch };
    // 10:00: closed and no deadline, so hold.
    try std.testing.expect(routeFor(&batch, 10 * hour, cfg) == null);
    // 23:00: open, so dispatch at batch.
    try std.testing.expectEqual(cat.Tier.batch, routeFor(&batch, 23 * hour, cfg).?.tier);
    try std.testing.expectEqualStrings("in_window", routeFor(&batch, 23 * hour, cfg).?.reason);

    // A deadline forces it out of the window, at the tier that runs now.
    const urgent_job = Job{ .id = "u", .tier = .batch, .deadline = 11 * hour };
    const r = routeFor(&urgent_job, 10 * hour, cfg).?;
    try std.testing.expectEqual(cat.Tier.flex, r.tier);
    try std.testing.expectEqualStrings("deadline_promoted", r.reason);

    // Flex and standard are never held.
    try std.testing.expectEqual(cat.Tier.flex, routeFor(&Job{ .id = "f", .tier = .flex }, 10 * hour, cfg).?.tier);
    try std.testing.expectEqual(cat.Tier.standard, routeFor(&Job{ .id = "s", .tier = .standard }, 10 * hour, cfg).?.tier);
}

// Two providers, one with a flex tier, at the same list price, so the only
// reason to move is the tier.
const q_models = [_]cat.Model{
    .{ .ref = "rigid/mid", .provider = "rigid", .id = "mid", .in = 0.10, .out = 0.40, .cap = 80, .classes = &.{ "code", "hard" }, .bucket = "cash" },
    .{ .ref = "flex/mid", .provider = "flex", .id = "mid", .in = 0.10, .out = 0.40, .cap = 80, .classes = &.{ "code", "hard" }, .bucket = "cash" },
};
const q_buckets = [_]cat.Bucket{
    .{ .id = "cash", .provider = "rigid", .kind = .cash, .granted_usd = 10_000 },
};

fn qRegistry(allocator: std.mem.Allocator, flex_providers: bool) !cat.Registry {
    var providers: std.json.ArrayHashMap(cat.Provider) = .{};
    try providers.map.put(allocator, "flex", .{ .flex = flex_providers });
    try providers.map.put(allocator, "rigid", .{ .flex = false });
    return .{
        .buckets = &q_buckets,
        .providers = providers,
        .tiers = .{ .flex = 0.5, .batch = 0.5 },
        .queue = .{ .batch_window_start_hour = 22, .batch_window_end_hour = 6, .deadline_slack_seconds = 1800 },
    };
}

test "plan releases in-window work at the deferred tier and prices the saving" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const reg = try qRegistry(a, true);
    const led = cat.Ledger{};
    const hour: i64 = 3600;

    var jobs = [_]Job{
        .{ .id = "batch1", .class = "hard", .tier = .batch, .in_tok = 20_000, .out_tok = 500 },
        .{ .id = "flex1", .class = "hard", .tier = .flex, .in_tok = 20_000, .out_tok = 500 },
    };

    // 10:00: the batch job waits, the flex job goes.
    const early = try plan(a, &q_models, &reg, &led, &jobs, 10 * hour);
    try std.testing.expectEqual(@as(usize, 1), early.release.len);
    try std.testing.expectEqualStrings("flex1", early.release[0].job.id);
    try std.testing.expectEqual(@as(usize, 1), early.hold.len);
    try std.testing.expectEqualStrings("outside_window", early.hold[0].reason);
    // 20k in / 500 out at 0.10 / 0.40 = $0.0022 list; flex halves it.
    try std.testing.expectApproxEqAbs(@as(f64, 0.0022), early.release[0].standard_cost_usd, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0011), early.release[0].cost_usd, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0011), early.saving_usd, 1e-9);

    // 23:00: the window is open, so both go and both are halved.
    const night = try plan(a, &q_models, &reg, &led, &jobs, 23 * hour);
    try std.testing.expectEqual(@as(usize, 2), night.release.len);
    try std.testing.expectEqual(@as(usize, 0), night.hold.len);
    try std.testing.expectEqual(cat.Tier.batch, night.release[0].tier);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0022), night.saving_usd, 1e-9);
}

test "plan never discounts a provider that has no tier, and holds terminal jobs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const reg = try qRegistry(a, false); // nobody offers flex
    const led = cat.Ledger{};
    const hour: i64 = 3600;

    var jobs = [_]Job{
        .{ .id = "batch1", .class = "hard", .tier = .batch, .in_tok = 20_000, .out_tok = 500 },
        .{ .id = "gone", .class = "hard", .tier = .batch, .in_tok = 20_000, .out_tok = 500, .state = .done },
    };
    const night = try plan(a, &q_models, &reg, &led, &jobs, 23 * hour);
    try std.testing.expectEqual(@as(usize, 1), night.release.len);
    try std.testing.expectEqual(@as(f64, 1.0), night.release[0].choice.tier_mul);
    try std.testing.expectApproxEqAbs(@as(f64, 0), night.release[0].saving_usd, 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 0), night.saving_usd, 1e-12);
    // The finished job is not a candidate, and says so.
    try std.testing.expectEqual(@as(usize, 1), night.hold.len);
    try std.testing.expectEqualStrings("done", night.hold[0].reason);
}

test "a promoted job still reports what it saved over running interactively" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const reg = try qRegistry(a, true);
    const led = cat.Ledger{};
    const hour: i64 = 3600;

    var jobs = [_]Job{.{
        .id = "deadline",
        .class = "hard",
        .tier = .batch,
        .deadline = 11 * hour,
        .in_tok = 20_000,
        .out_tok = 500,
    }};
    // 10:00: cannot wait for 22:00 without missing the deadline, so it runs now
    // at flex -- cheaper than interactive, dearer than batch would have been.
    const p = try plan(a, &q_models, &reg, &led, &jobs, 10 * hour);
    try std.testing.expectEqual(@as(usize, 1), p.release.len);
    try std.testing.expectEqual(cat.Tier.flex, p.release[0].tier);
    try std.testing.expectEqualStrings("deadline_promoted", p.release[0].reason);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0011), p.saving_usd, 1e-9);
}

test "the queue log folds add and state records in order" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = ".zig-cache/test-queue-fold.ndjson";
    std.Io.Dir.cwd().deleteFile(io, path) catch {};
    defer std.Io.Dir.cwd().deleteFile(io, path) catch {};

    // An absent log is an empty queue, not an error.
    try std.testing.expectEqual(@as(usize, 0), (try load(a, io, ".zig-cache/no-queue.ndjson")).len);

    const first = try addJob(a, io, path, .{
        .created_at = 100,
        .task = "summarise the release notes",
        .class = "code",
        .tier = .batch,
        .deadline = 900,
        .in_tok = 4000,
        .out_tok = 500,
    });
    const second = try addJob(a, io, path, .{ .created_at = 101, .task = "triage the flaky test", .class = "hard", .tier = .flex });
    try setState(a, io, path, first, .running, 110, "flex/mid", 0, "");
    try setState(a, io, path, first, .done, 120, "flex/mid", 0.0042, "");

    const jobs = try load(a, io, path);
    try std.testing.expectEqual(@as(usize, 2), jobs.len);
    try std.testing.expectEqualStrings(first, jobs[0].id);
    try std.testing.expectEqualStrings("summarise the release notes", jobs[0].task);
    try std.testing.expectEqual(cat.Tier.batch, jobs[0].tier);
    try std.testing.expectEqual(@as(i64, 900), jobs[0].deadline);
    try std.testing.expectEqual(@as(u64, 4000), jobs[0].in_tok);
    // The latest state record wins.
    try std.testing.expectEqual(JobState.done, jobs[0].state);
    try std.testing.expectEqualStrings("flex/mid", jobs[0].model);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0042), jobs[0].cost_usd, 1e-12);
    try std.testing.expectEqual(@as(i64, 120), jobs[0].updated_at);
    // The untouched job is still pending.
    try std.testing.expectEqual(JobState.pending, jobs[1].state);
    try std.testing.expectEqual(cat.Tier.flex, jobs[1].tier);
    try std.testing.expectEqual(@as(usize, 1), pendingCount(jobs));
    try std.testing.expect(find(jobs, second) != null);
    try std.testing.expect(find(jobs, "q-nope") == null);
}

test "a bulk submit of identical work still gets distinct ids" {
    // The bug this exists to prevent: ids derived from the task text collide when
    // the same text is queued twice in the same second, and the fold then applies
    // one job's state to another.
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = ".zig-cache/test-queue-ids.ndjson";
    std.Io.Dir.cwd().deleteFile(io, path) catch {};
    defer std.Io.Dir.cwd().deleteFile(io, path) catch {};

    const task = "add a retry to the upload helper";
    var ids: [6][]const u8 = undefined;
    for (&ids) |*id| {
        id.* = try addJob(a, io, path, .{ .created_at = 1_700_000_000, .task = task, .class = "code", .tier = .batch });
    }
    for (ids, 0..) |x, i| {
        for (ids[i + 1 ..]) |y| {
            try std.testing.expect(!std.mem.eql(u8, x, y));
        }
    }
    // Readable and stable in shape: q-<epoch>-<sequence>.
    try std.testing.expect(std.mem.startsWith(u8, ids[0], "q-1700000000-"));

    // And the fold sees six distinct jobs, not one.
    const jobs = try load(a, io, path);
    try std.testing.expectEqual(@as(usize, 6), jobs.len);
    try std.testing.expectEqual(@as(usize, 6), pendingCount(jobs));
}
