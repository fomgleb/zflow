const std = @import("std");
const Build = std.Build;
const Module = Build.Module;
const Step = Build.Step;

pub fn build(b: *Build) void {
    const target: Build.ResolvedTarget = b.standardTargetOptions(.{});
    const optimize: std.builtin.OptimizeMode = b.standardOptimizeOption(.{});

    const use_llvm: bool = b.option(bool, "use-llvm", "Default is false") orelse false;

    const imports = &[_]Module.Import{
        .{ .name = "zig_kit", .module = b.dependency("zig_kit", .{ .target = target, .optimize = optimize }).module("zig_kit") },
        .{ .name = "vaxis", .module = b.dependency("vaxis", .{ .target = target, .optimize = optimize }).module("vaxis") },
    };

    const mod: *Module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = imports,
        .link_libc = true,
    });
    mod.linkSystemLibrary("libnotify", .{});

    const exe: *Step.Compile = b.addExecutable(.{ .name = "zflow", .root_module = mod, .use_llvm = use_llvm });
    b.installArtifact(exe);

    const check: *Step.Compile = b.addExecutable(.{ .name = "check", .root_module = mod });
    b.step("check", "Quickly check if the project compiles").dependOn(&check.step);

    const run: *Step.Run = b.addRunArtifact(exe);
    b.step("run", "Run the app").dependOn(&run.step);
    run.step.dependOn(b.getInstallStep());
    if (b.args) |args|
        run.addArgs(args);

    const test_mod: *Module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = imports,
    });

    // const test_check: *Step.Compile = b.addTest(.{ .name = "check", .root_module = test_mod });
    // b.step("check", "Check if project compiles").dependOn(&test_check.step);

    const test_exe: *Step.Compile = b.addTest(.{ .name = "test", .root_module = test_mod });
    const install_test_exe: *Step.InstallArtifact = b.addInstallArtifact(test_exe, .{});
    b.step("test_exe", "Compile `text` for debugging tests").dependOn(&install_test_exe.step);

    const run_tests: *Step.Run = b.addRunArtifact(test_exe);
    b.step("test", "Run unit tests").dependOn(&run_tests.step);
}
