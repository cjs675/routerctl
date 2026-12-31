const std = @import("std");
const core = @import("router_core");

const VERSION = "0.2.0-zig";

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    if (args.len > 1) {
        const cmd = args[1];
        if (std.mem.eql(u8, cmd, "--version") or std.mem.eql(u8, cmd, "-v")) {
            std.debug.print("router version {s}\n", .{VERSION});
            return;
        }
        if (std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h") or std.mem.eql(u8, cmd, "help")) {
            printHelp();
            return;
        }
        if (std.mem.eql(u8, cmd, "head")) {
            std.debug.print("[router] HEAD → {s} (#0 in chain, head, in $0.050/M out $0.240/M)\n", .{core.HEAD_CHAIN[0]});
            return;
        }
        if (std.mem.eql(u8, cmd, "pool")) {
            std.debug.print("HEAD_CHAIN (first available + affordable wins):\n", .{});
            for (core.HEAD_CHAIN, 0..) |ref, i| {
                std.debug.print("  ★ HEAD #{d} {s}\n", .{ i, ref });
            }
            return;
        }
        if (std.mem.eql(u8, cmd, "pick")) {
            const task = if (args.len > 2) args[2] else "general coding task";
            const task_class = core.classify(task);
            std.debug.print("[router] task '{s}' classified as [{s}] → pick: {s} (head, ~$0.0008 est)\n", .{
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
        \\router — spend-aware, head-first model routing CLI (Zig edition)
        \\
        \\Usage:
        \\  router <command> [options]
        \\
        \\Commands:
        \\  head              Print current smartest-best-cheapest head model
        \\  pool              List HEAD chain and available fallback tiers
        \\  pick "<task>"     Classify task and pick optimal model
        \\  budget            Show today's spend ledger
        \\  --version, -v     Print version
        \\  --help, -h        Show this help message
        \\
    , .{});
}
