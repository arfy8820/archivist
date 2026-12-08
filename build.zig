const std = @import("std");
const package = @import("build.zig.zon");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const os = target.result.os.tag;
    const line_editing = b.option(bool, "line-editing", "Enable terminal line editing") orelse (os == .macos or os == .linux);

    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const c = b.addTranslateC(.{
        .root_source_file = b.path("src/c_imports.h"),
        .target = target,
        .optimize = optimize,
    });
    c.addIncludePath(b.path("vendor/tomlc17"));
    module.addImport("c", c.createModule());
    module.addIncludePath(b.path("vendor/tomlc17"));
    module.addCSourceFile(.{ .file = b.path("vendor/tomlc17/tomlc17.c"), .flags = &.{"-std=c17"} });
    if (line_editing) module.linkSystemLibrary(if (os == .macos) "edit" else "readline", .{});
    const options = b.addOptions();
    options.addOption(bool, "line_editing", line_editing);
    options.addOption([]const u8, "version", package.version);
    module.addOptions("build_options", options);

    const executable = b.addExecutable(.{ .name = "archivist", .root_module = module });
    b.installArtifact(executable);

    const run = b.addRunArtifact(executable);
    run.addPassthruArgs();
    b.step("run", "Run Archivist").dependOn(&run.step);

    const tests = b.addTest(.{ .root_module = module });
    b.step("test", "Run Archivist tests").dependOn(&b.addRunArtifact(tests).step);
}
