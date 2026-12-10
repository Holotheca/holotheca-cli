const std = @import("std");

// holotheca-cli: Zig 主程序 + C 内核（core/platform）静态编译进同一个可执行文件。
// 插件始终是运行时加载，不参与链接。
// 依赖路径可用 -Dspec / -Dplatform / -Dcore 覆盖。
// 自测：zig build；端到端用 zig build run -- demo <unit> <paged.dll> <text.dll>。
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const spec_dir = b.option([]const u8, "spec", "path to holotheca-spec") orelse "../holotheca-spec";
    const platform_dir = b.option([]const u8, "platform", "path to holotheca-platform") orelse "../holotheca-platform";
    const core_dir = b.option([]const u8, "core", "path to holotheca-core") orelse "../holotheca-core";
    const components_dir = b.option([]const u8, "components", "path to holotheca-components-base") orelse "../holotheca-components-base";

    const spec_inc = b.path(b.pathJoin(&.{ spec_dir, "include" }));
    const platform_inc = b.path(b.pathJoin(&.{ platform_dir, "include" }));
    const core_inc = b.path(b.pathJoin(&.{ core_dir, "include" }));
    const components_inc = b.path(b.pathJoin(&.{ components_dir, "include" }));
    const platform_root = b.path(platform_dir);
    const core_root = b.path(core_dir);
    const components_root = b.path(components_dir);

    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    module.addIncludePath(spec_inc);
    module.addIncludePath(platform_inc);
    module.addIncludePath(core_inc);
    module.addIncludePath(components_inc);
    module.addCSourceFiles(.{
        .root = platform_root,
        .files = &.{"src/platform.c"},
        .flags = &.{ "-fno-sanitize=all", "-std=c99" },
    });
    module.addCSourceFiles(.{
        .root = core_root,
        .files = &.{"src/core.c"},
        .flags = &.{ "-fno-sanitize=all", "-std=c99" },
    });
    module.addCSourceFiles(.{
        .root = components_root,
        .files = &.{ "src/json.c", "src/sha256.c", "src/zip.c" },
        .flags = &.{ "-fno-sanitize=all", "-std=c99" },
    });

    const exe = b.addExecutable(.{
        .name = "holotheca",
        .root_module = module,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run holotheca (no args: prints usage)");
    run_step.dependOn(&run_cmd.step);

    // Smoke test: the binary links and starts. End-to-end lives in holotheca-conformance.
    const smoke = b.addRunArtifact(exe);
    const test_step = b.step("test", "Smoke: binary starts and prints usage");
    test_step.dependOn(&smoke.step);
}
