//! router - spend-aware, expiry-first model routing engine
//!
//! Exposes the pure policy core, task classifier, catalog registry,
//! deferrable queue, backtest replay, and decision engine for embedding
//! in Zig applications.

const std = @import("std");

pub const core = @import("core.zig");
pub const catalog = @import("catalog.zig");
pub const policy = @import("policy.zig");
pub const queue = @import("queue.zig");
pub const backtest = @import("backtest.zig");
pub const decide = @import("decide.zig");

// Re-export common types and functions for direct top-level access
pub const TaskClass = core.TaskClass;
pub const classify = core.classify;

pub const Model = catalog.Model;
pub const ModelsFile = catalog.ModelsFile;
pub const Registry = catalog.Registry;
pub const Bucket = catalog.Bucket;
pub const Ledger = catalog.Ledger;
pub const Profile = catalog.Profile;

pub const Usd = policy.Usd;
pub const Est = policy.Est;
pub const Choice = policy.Choice;
pub const ranked = policy.ranked;
pub const pick = policy.pick;
pub const effectiveCost = policy.effectiveCost;
pub const cashCost = policy.cashCost;
pub const barFor = policy.barFor;
pub const rebalance = policy.rebalance;
pub const RebReport = policy.RebReport;
pub const planTurn = policy.planTurn;

test "library api and quickstart" {
    const task = "add a sort option to the toolbar";
    const class = classify(task);
    try std.testing.expectEqual(TaskClass.code, class);

    const est = Est.forPrompt(task);
    const model = Model{
        .ref = "bedrock/anthropic.claude-sonnet-4",
        .provider = "bedrock",
        .id = "anthropic.claude-sonnet-4",
        .in = 3.0,
        .out = 15.0,
        .cap = 85,
        .bucket = "bedrock_credit",
    };
    const cost = effectiveCost(model, 0.0, est, 1.0);
    try std.testing.expect(cost.v == 0.0);
}

test {
    _ = @import("tests.zig");
}
