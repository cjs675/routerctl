const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.addModule("router_core", .{
        .root_source_file = b.path("src/core.zig"),
        .target = target,
    });

    const exe = b.addExecutable(.{
        .name = "router",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "router_core", .module = mod },
            },
        }),
    });

    b.installArtifact(exe);

    const core_test = b.addTest(.{
        .root_module = mod,
    });

    const run_core_test = b.addRunArtifact(core_test);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_core_test.step);
}
