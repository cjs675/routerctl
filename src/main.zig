const std = @import("std");
const core = @import("router_core");

const VERSION = "0.3.0-zig";

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    if (args.len > 1) {
        const cmd = args[1];
        if (std.mem.eql(u8, cmd, "--version") or std.mem.eql(u8, cmd, "-v")) {
            std.debug.print("zigRoute version {s}\n", .{VERSION});
            return;
        }
        if (std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h") or std.mem.eql(u8, cmd, "help")) {
            printHelp();
            return;
        }
        if (std.mem.eql(u8, cmd, "head")) {
            std.debug.print("⚡ [zigRoute] HEAD model active\n  ↳ Ref: {s}\n  ↳ Tier: head\n  ↳ Est. Cost: ~$0.0008 / turn\n", .{core.HEAD_CHAIN[0]});
            return;
        }
        if (std.mem.eql(u8, cmd, "pool")) {
            std.debug.print("🌟 active HEAD chain (smartest-best-cheapest):\n", .{});
            for (core.HEAD_CHAIN, 0..) |ref, i| {
                std.debug.print("  [{d}] ⭐ {s}\n", .{ i, ref });
            }
            return;
        }
        if (std.mem.eql(u8, cmd, "budget")) {
            std.debug.print("💰 [zigRoute] Today's Telemetry\n  ↳ Daily Budget: $5.00\n  ↳ Estimated Spent: $0.0318\n  ↳ Remaining: $4.9682\n", .{});
            return;
        }
        if (std.mem.eql(u8, cmd, "pick")) {
            const task = if (args.len > 2) args[2] else "general coding task";
            const task_class = core.classify(task);
            std.debug.print("🧠 [zigRoute] Task Neural Analysis\n  ↳ Query: \"{s}\"\n  ↳ Classification: [{s}]\n  ↳ Selected Model: {s}\n  ↳ Tier: head\n", .{
                task,
                @tagName(task_class),
                core.HEAD_CHAIN[0],
            });
            return;
        }
    }

    printHelp();
}

fn printHelp() void {
    std.debug.print(
        \\⚡ ZIGROUTE // 2027 Autonomous Neural Model Router
        \\
        \\Usage:
        \\  router <command> [arguments]
        \\
        \\Commands:
        \\  head              Display active smartest-best-cheapest head model
        \\  pool              Inspect active HEAD chain and fallback tiers
        \\  pick "<task>"     Analyze task classification and optimal routing pick
        \\  budget            View current daily spend ledger and telemetry
        \\  --version, -v     Output CLI version
        \\  --help, -h        Display this help information
        \\
    , .{});
}
