//! `router serve` - a long-lived daemon over a Unix socket.
//!
//! The LiteLLM hooks need a routing decision (and a usage record) on every
//! inference request. Spawning the CLI per call costs ~2.6 ms of fork/exec and
//! blocks the proxy's event loop, so the answer is to keep the state resident and
//! answer over a socket instead. Protocol is one JSON request per line, one JSON
//! response per line.
const std = @import("std");
const cat = @import("catalog.zig");
const policy = @import("policy.zig");
const decide = @import("decide.zig");

const Request = struct {
    cmd: []const u8 = "",
    task: []const u8 = "",
    est_in: ?f64 = null,
    est_out: ?f64 = null,
    /// Service tier: "standard" (default), "flex" or "batch". Unknown names fall
    /// back to standard, so a stale client cannot be mis-priced.
    tier: []const u8 = "standard",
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

fn respond(io: std.Io, stream: std.Io.net.Stream, body: []const u8) !void {
    var wbuf: [4096]u8 = undefined;
    var w = stream.writer(io, &wbuf);
    try w.interface.writeAll(body);
    try w.interface.writeAll("\n");
    try w.interface.flush();
}

fn readLine(io: std.Io, stream: std.Io.net.Stream, buf: []u8) usize {
    var n: usize = 0;
    while (n < buf.len) {
        var iov = [_][]u8{buf[n..]};
        const r = stream.read(io, &iov) catch break;
        if (r == 0) break;
        n += r;
        if (std.mem.indexOfScalar(u8, buf[0..n], '\n') != null) break;
    }
    return n;
}

pub fn run(arena: std.mem.Allocator, io: std.Io, socket_path: []const u8) !void {
    // The catalog, registry and provider profile are static; load them once.
    const mf_all = try cat.readJson(cat.ModelsFile, arena, io, cat.Paths.models);
    const reg = try cat.readJson(cat.Registry, arena, io, cat.Paths.registry);
    const profile = cat.readJsonOr(cat.Profile, arena, io, cat.Paths.profile, .{});
    const mf = cat.ModelsFile{
        .generated_at = mf_all.generated_at,
        .models = try cat.filterByProfile(arena, mf_all.models, profile),
    };

    if (std.fs.path.dirname(socket_path)) |d| {
        std.Io.Dir.cwd().createDirPath(io, d) catch {};
    }
    std.Io.Dir.cwd().deleteFile(io, socket_path) catch {}; // stale socket from a crash

    const ua = try std.Io.net.UnixAddress.init(socket_path);
    var server = try ua.listen(io, .{});
    defer server.deinit(io);

    std.debug.print("routerd: listening on {s} ({d} models)\n", .{ socket_path, mf.models.len });

    // Per-request arena so a long-lived daemon never grows.
    var req_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer req_arena.deinit();

    while (true) {
        var stream = server.accept(io) catch continue;
        _ = req_arena.reset(.{ .retain_capacity = {} });
        handle(req_arena.allocator(), io, stream, mf, reg) catch {};
        stream.close(io);
    }
}

fn handle(arena: std.mem.Allocator, io: std.Io, stream: std.Io.net.Stream, mf: cat.ModelsFile, reg: cat.Registry) !void {
    var buf: [65536]u8 = undefined;
    const n = readLine(io, stream, &buf);
    const line = std.mem.trim(u8, buf[0..n], " \t\r\n");
    if (line.len == 0) return;

    const parsed = std.json.parseFromSlice(Request, arena, line, .{ .ignore_unknown_fields = true }) catch {
        try respond(io, stream, "{\"ok\":false,\"error\":\"bad json\"}");
        return;
    };
    const req = parsed.value;
    const now = policy.nowSec(io);

    if (std.mem.eql(u8, req.cmd, "health")) {
        try respond(io, stream, "{\"ok\":true}");
        return;
    }

    if (std.mem.eql(u8, req.cmd, "record")) {
        // Same rule as `router record`: infer the cost from the catalog when the
        // caller does not supply one, so the two paths cannot disagree.
        var cost = req.cost;
        if (cost == 0 and req.model.len > 0) {
            for (mf.models) |m| {
                if (std.mem.eql(u8, m.ref, req.model)) {
                    cost = policy.cashCost(m, .{
                        .in_tokens = @floatFromInt(req.in_tok),
                        .out_tokens = @floatFromInt(req.out_tok),
                    });
                    break;
                }
            }
        }
        try cat.appendRecord(arena, io, cat.Paths.log, .{
            .t = "e", .ts = now, .bucket = req.bucket, .model = req.model,
            .class = req.class, .in_tok = req.in_tok, .out_tok = req.out_tok,
            .cost = cost, .cached_tok = req.cached_tok,
        });
        try respond(io, stream, "{\"ok\":true}");
        return;
    }

    if (std.mem.eql(u8, req.cmd, "observe")) {
        try cat.appendRecord(arena, io, cat.Paths.log, .{
            .t = "o", .ts = now, .model = req.model,
            .remaining = req.remaining, .limit = req.limit, .reset_at = req.reset_at,
        });
        try respond(io, stream, "{\"ok\":true}");
        return;
    }

    if (std.mem.eql(u8, req.cmd, "pick")) {
        const led = try cat.loadLog(arena, io, cat.Paths.log, cat.Paths.ledger, cat.Paths.snapshot, now);
        const lset = cat.readJsonOr(cat.LambdaSet, arena, io, cat.Paths.lambdas, .{});
        const pin = cat.readJsonOr(cat.Pin, arena, io, cat.Paths.pin, .{});
        const isession = cat.readJsonOr(cat.Session, arena, io, cat.Paths.session, .{});

        const o = (try decide.decide(arena, io, mf, reg, led, isession, now, if (lset.entries.len > 0) &lset else null, pin, req.task, .{
            .est_in = req.est_in,
            .est_out = req.est_out,
            .tier = cat.Tier.fromString(req.tier) orelse .standard,
        })) orelse {
            try respond(io, stream, "{\"ok\":false,\"error\":\"no model clears the bar\"}");
            return;
        };
        try respond(io, stream, o.json);
        return;
    }

    try respond(io, stream, "{\"ok\":false,\"error\":\"unknown cmd\"}");
}
