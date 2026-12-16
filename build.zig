const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const libc = b.addTranslateC(.{
        .root_source_file = b.path("src/libc.h"),
        .target = target,
        .optimize = optimize,
    }).createModule();

    const exe = b.addExecutable(.{
        .name = "tiz",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "libc", .module = libc }},
        }),
    });
    if (target.result.os.tag != .macos) exe.root_module.linkSystemLibrary("z", .{});
    b.installArtifact(exe);
    b.installFile("man/tiz.1", "share/man/man1/tiz.1");

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run tiz").dependOn(&run.step);

    const tests = b.addTest(.{
        .name = "tiz-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "libc", .module = libc }},
        }),
    });
    if (target.result.os.tag != .macos) tests.root_module.linkSystemLibrary("z", .{});
    const check = b.step("check", "Compile application and tests without running them");
    check.dependOn(&exe.step);
    check.dependOn(&tests.step);
    b.step("test", "Run tests").dependOn(&b.addRunArtifact(tests).step);
    b.step("test-bin", "Install the test executable for native or remote testing").dependOn(&b.addInstallArtifact(tests, .{}).step);
}
