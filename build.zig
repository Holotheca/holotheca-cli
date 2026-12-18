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
    const sdk_dir = b.option([]const u8, "sdk", "path to holotheca-sdk") orelse "../holotheca-sdk";

    const spec_inc = b.path(b.pathJoin(&.{ spec_dir, "include" }));
    const platform_inc = b.path(b.pathJoin(&.{ platform_dir, "include" }));
    const core_inc = b.path(b.pathJoin(&.{ core_dir, "include" }));
    const components_inc = b.path(b.pathJoin(&.{ components_dir, "include" }));
    const sdk_inc = b.path(b.pathJoin(&.{ sdk_dir, "include" }));
    const platform_root = b.path(platform_dir);
    const core_root = b.path(core_dir);
    const components_root = b.path(components_dir);

    // holo-ed25519 is Zig (ADR-0012 route B); the rest of the library is C.
    const ed25519_obj = b.addObject(.{
        .name = "holo_ed25519_cli",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path(b.pathJoin(&.{ components_dir, "src/ed25519.zig" })),
        }),
    });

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
        .files = &.{ "src/json.c", "src/sha256.c", "src/zip.c", "src/sig.c", "src/set.c", "src/table.c", "src/io.c", "src/store.c", "src/sql.c", "src/align.c", "src/object_refs.c", "src/region_map.c", "src/composition.c" },
        .flags = &.{ "-fno-sanitize=all", "-std=c99" },
    });

    module.addObject(ed25519_obj);

    // Shared byte-order primitives (SDK). This pulls in the translated
    // contract for the *plugin* side only as types/static inline helpers; no
    // plugin symbol is referenced, so plugins remain runtime-only.
    const translate = b.addTranslateC(.{
        .root_source_file = b.path(b.pathJoin(&.{ sdk_dir, "include/holotheca/sdk.h" })),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    translate.addIncludePath(sdk_inc);
    translate.addIncludePath(spec_inc);
    const holo_c = translate.createModule();
    const sdk_module = b.createModule(.{
        .root_source_file = b.path(b.pathJoin(&.{ sdk_dir, "src/holo_sdk.zig" })),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    sdk_module.addImport("holo_c", holo_c);
    module.addImport("holo_sdk", sdk_module);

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

    // The search record decoder is pure Zig and has its own frame tests
    // (v1 multi-block totals, v2 per-block counts, malformed frames).
    const record_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/records.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_record_tests = b.addRunArtifact(record_tests);
    test_step.dependOn(&smoke.step);
    test_step.dependOn(&run_record_tests.step);
}
