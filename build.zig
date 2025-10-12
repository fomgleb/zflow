const std = @import("std");
const Build = std.Build;
const Module = Build.Module;
const Step = Build.Step;

pub fn build(b: *Build) void {
    const target: std.Build.ResolvedTarget = b.standardTargetOptions(.{});
    const optimize: std.builtin.OptimizeMode = b.standardOptimizeOption(.{});

    const use_llvm: bool = b.option(bool, "use-llvm", "Default is false") orelse false;

    const mod: *Module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe: *Step.Compile = b.addExecutable(.{ .name = "zflow", .root_module = mod, .use_llvm = use_llvm });
    b.installArtifact(exe);

    const check: *Step.Compile = b.addExecutable(.{ .name = "check", .root_module = mod });
    b.step("check", "Quickly check if the project compiles").dependOn(&check.step);

    const run: *Step.Run = b.addRunArtifact(exe);
    b.step("run", "Run the app").dependOn(&run.step);
    run.step.dependOn(b.getInstallStep());
    if (b.args) |args|
        run.addArgs(args);
}
