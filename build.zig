const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Expose the router library module for downstream package consumers via @import("router")
    const router_mod = b.addModule("router", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "router",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "router", .module = router_mod },
            },
        }),
    });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    b.step("run", "Run the router").dependOn(&run.step);

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "router", .module = router_mod },
            },
        }),
    });
    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run unit tests").dependOn(&run_tests.step);

    // Module tests from root.zig
    const mod_tests = b.addTest(.{
        .root_module = router_mod,
    });
    const run_mod_tests = b.addRunArtifact(mod_tests);
    run_tests.step.dependOn(&run_mod_tests.step);

    // Documentation generation step: zig build docs -> zig-out/doc
    const doc_test = b.addTest(.{
        .root_module = router_mod,
    });
    const install_docs = b.addInstallDirectory(.{
        .source_dir = doc_test.getEmittedDocs(),
        .install_dir = .prefix,
        .install_subdir = "doc",
    });
    b.step("docs", "Emit API documentation into zig-out/doc").dependOn(&install_docs.step);
}
