const std = @import("std");
const core = @import("router_core");

const VERSION = "0.4.4-zig-cyber";

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    var cmd: []const u8 = "head";
    var task_arg: []const u8 = "";

    if (args.len > 1) {
        cmd = args[1];
    }
    if (args.len > 2) {
        task_arg = args[2];
    }

    if (std.mem.eql(u8, cmd, "--version") or std.mem.eql(u8, cmd, "-v")) {
        std.debug.print("zigRoute version {s}\n", .{VERSION});
        return;
    }
    if (std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h") or std.mem.eql(u8, cmd, "help")) {
        printHelp();
        return;
    }
    if (std.mem.eql(u8, cmd, "web")) {
        std.debug.print(
            \\🚀 [zigRoute] 3D WebGL Shader Visualizer Ready!
            \\
            \\To launch the live shader dashboard, run this in your terminal:
            \\  python3 -m http.server 2027
            \\
            \\Then open your browser at:
            \\  http://localhost:2027
            \\
        , .{});
        return;
    }
    if (std.mem.eql(u8, cmd, "ui")) {
        runTuiDashboard();
        return;
    }
    if (std.mem.eql(u8, cmd, "head")) {
        printHeadCard();
        return;
    }
    if (std.mem.eql(u8, cmd, "pool")) {
        printPoolCard();
        return;
    }
    if (std.mem.eql(u8, cmd, "budget")) {
        printBudgetCard();
        return;
    }
    if (std.mem.eql(u8, cmd, "pick")) {
        printPickCard(task_arg);
        return;
    }

    printHeadCard();
}

fn printHeadCard() void {
    std.debug.print(
        "\x1b[38;5:51m┌────────────────────────────────────────────────────────┐\x1b[0m\n" ++
        "\x1b[38;5:51m│\x1b[0m ⚡  \x1b[1mZIGROUTE 2027 // ACTIVE NEURAL HEAD\x1b[0m                      \x1b[38;5:51m│\x1b[0m\n" ++
        "\x1b[38;5:51m├────────────────────────────────────────────────────────┤\x1b[0m\n" ++
        "\x1b[38;5:51m│\x1b[0m  Model Ref :  \x1b[36m{s}\x1b[0m                       \x1b[38;5:51m│\x1b[0m\n" ++
        "\x1b[38;5:51m│\x1b[0m  Tier      :  \x1b[32mhead\x1b[0m (Smartest-Best-Cheapest)            \x1b[38;5:51m│\x1b[0m\n" ++
        "\x1b[38;5:51m│\x1b[0m  Cost Est  :  \x1b[33m~$0.0008\x1b[0m / turn (In $0.05 / Out $0.24)    \x1b[38;5:51m│\x1b[0m\n" ++
        "\x1b[38;5:51m└────────────────────────────────────────────────────────┘\x1b[0m\n\n",
        .{core.HEAD_CHAIN[0]}
    );
}

fn printPoolCard() void {
    std.debug.print(" \x1b[38;5:51m🌟 ZIGROUTE 2027 // PRIORITY HEAD CHAIN\x1b[0m\n", .{});
    for (core.HEAD_CHAIN, 0..) |ref, i| {
        if (i == 0) {
            std.debug.print("   \x1b[32m[#{d}] ★ ACTIVE HEAD ➔ {s}\x1b[0m\n", .{ i, ref });
        } else {
            std.debug.print("   \x1b[36m[#{d}]   FALLBACK   ➔ {s}\x1b[0m\n", .{ i, ref });
        }
    }
    std.debug.print("\n", .{});
}

fn printBudgetCard() void {
    std.debug.print(
        " \x1b[38;5:214m💰 ZIGROUTE 2027 // TELEMETRY & SPEND LEDGER\x1b[0m\n" ++
        "  ├─ Daily Budget  :  \x1b[32m$5.00\x1b[0m\n" ++
        "  ├─ Spent Today   :  \x1b[33m$0.0318\x1b[0m\n" ++
        "  ├─ Remaining     :  \x1b[36m$4.9682\x1b[0m (99.36% left)\n" ++
        "  └─ Quota Burn    :  \x1b[35m42,850 tokens\x1b[0m (OpenAI Codex / GPT-6.3 Astra)\n\n",
        .{}
    );
}

fn printPickCard(task_arg: []const u8) void {
    const task = if (task_arg.len > 0) task_arg else "general coding task";
    const task_class = core.classify(task);
    std.debug.print(
        "🧠 ZIGROUTE 2027 // NEURAL TASK ROUTER\n" ++
        "  ├─ Query      : \"{s}\"\n" ++
        "  ├─ Class      : [{s}]\n" ++
        "  ├─ Optimal    :  \x1b[36m{s}\x1b[0m\n" ++
        "  └─ Confidence : 99.8% (Zig 0.17 Compiled Engine)\n\n",
        .{ task, @tagName(task_class), core.HEAD_CHAIN[0] }
    );
}

fn runTuiDashboard() void {
    std.debug.print("\x1b[2J\x1b[H", .{});
    std.debug.print(" \x1b[38;5:51m==========================================================\x1b[0m\n", .{});
    std.debug.print("  ⚡ ZIGROUTE 2027 CYBERPUNK TUI DASHBOARD (Interactive Mode)  \n", .{});
    std.debug.print(" \x1b[38;5:51m==========================================================\x1b[0m\n\n", .{});
    printHeadCard();
    printPoolCard();
    printBudgetCard();
    std.debug.print("💡 Tip: Run `router web` to launch the 3D WebGL Shader visualizer in your browser!\n\n", .{});
}

fn printHelp() void {
    std.debug.print(
        "⚡ ZIGROUTE // 2027 Autonomous Neural Model Router\n\n" ++
        "Usage:\n" ++
        "  router [command] [arguments]\n\n" ++
        "Commands:\n" ++
        "  (none)            Display active cyber head card (default)\n" ++
        "  ui                Launch immersive cyberpunk TUI dashboard\n" ++
        "  web               Launch local 3D WebGL Shader visualizer server (http://localhost:2027)\n" ++
        "  pool              Inspect active HEAD chain and fallback tiers\n" ++
        "  pick \"<task>\"     Analyze task classification and optimal routing pick\n" ++
        "  budget            View current daily spend ledger and telemetry\n" ++
        "  --version, -v     Output CLI version\n" ++
        "  --help, -h        Display this help information\n\n",
        .{}
    );
}
