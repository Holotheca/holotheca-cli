const std = @import("std");

// holotheca-cli: Zig 主程序 + C 内核（core/platform）静态编译进同一个可执行文件。
// 插件始终是运行时加载，不参与链接。
// 依赖路径可用 -Dspec / -Dplatform / -Dcore 覆盖。
// 自测：zig build；端到端用 zig build run -- demo <unit> <paged.dll> <text.dll>。
// Component C/Zig sources, include paths, flags and the vendored zstd set come
// from holotheca-components-base/build-manifest.json.

const ComponentInputs = struct {
    sources: []const []const u8,
    zstd_root: []const u8,
    zstd_sources: []const []const u8,
    include_paths: []const []const u8,
    flags: []const []const u8,
    zig_objects: []const []const u8,
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const spec_dir = b.option([]const u8, "spec", "path to holotheca-spec") orelse "../holotheca-spec";
    const platform_dir = b.option([]const u8, "platform", "path to holotheca-platform") orelse "../holotheca-platform";
    const core_dir = b.option([]const u8, "core", "path to holotheca-core") orelse "../holotheca-core";
    const components_dir = b.option([]const u8, "components", "path to holotheca-components-base") orelse "../holotheca-components-base";
    const sdk_dir = b.option([]const u8, "sdk", "path to holotheca-sdk") orelse "../holotheca-sdk";
    const component_inputs = loadComponentInputs(b, target, components_dir);

    const spec_inc = b.path(b.pathJoin(&.{ spec_dir, "include" }));
    const platform_inc = b.path(b.pathJoin(&.{ platform_dir, "include" }));
    const core_inc = b.path(b.pathJoin(&.{ core_dir, "include" }));
    const sdk_inc = b.path(b.pathJoin(&.{ sdk_dir, "include" }));
    const platform_root = b.path(platform_dir);
    const core_root = b.path(core_dir);
    const components_root = b.path(components_dir);

    // Zig translation units declared by the component manifest (ed25519 is the
    // current one) are linked into the CLI module.
    var zig_objects = std.ArrayList(*std.Build.Step.Compile).empty;
    for (component_inputs.zig_objects, 0..) |source, i| {
        zig_objects.append(b.allocator, b.addObject(.{
            .name = b.fmt("holo_zig_cli_{d}", .{i}),
            .root_module = b.createModule(.{
                .target = target,
                .optimize = optimize,
                .root_source_file = b.path(b.pathJoin(&.{ components_dir, source })),
            }),
        })) catch @panic("out of memory");
    }

    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    module.addIncludePath(spec_inc);
    module.addIncludePath(platform_inc);
    module.addIncludePath(core_inc);
    for (component_inputs.include_paths) |path| module.addIncludePath(b.path(b.pathJoin(&.{ components_dir, path })));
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
        .files = component_inputs.sources,
        .flags = component_inputs.flags,
    });

    module.addCSourceFiles(.{
        .root = b.path(b.pathJoin(&.{ components_dir, component_inputs.zstd_root })),
        .files = component_inputs.zstd_sources,
        .flags = component_inputs.flags,
    });
    module.addCSourceFiles(.{
        .root = b.path("src"),
        .files = &.{ "pilot.c", "pilot_store.c", "pilot_table.c" },
        .flags = &.{ "-fno-sanitize=all", "-std=c99" },
    });
    for (zig_objects.items) |object| module.addObject(object);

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

fn manifestPath(b: *std.Build, components_dir: []const u8) []const u8 {
    const joined = b.pathJoin(&.{ components_dir, "build-manifest.json" });
    if (std.fs.path.isAbsolute(joined)) return joined;
    const root_path = b.root.toString(b.allocator) catch @panic("out of memory");
    return b.pathJoin(&.{ root_path, joined });
}

fn loadComponentInputs(b: *std.Build, target: std.Build.ResolvedTarget, components_dir: []const u8) ComponentInputs {
    // build.zig reads the manifest at configure time; make it a configure
    // dependency so a changed/deleted manifest cannot silently reuse an old
    // cached source graph.
    b.dependOnFileContents(b.path(b.pathJoin(&.{ components_dir, "build-manifest.json" })));
    const path = manifestPath(b, components_dir);
    const bytes = std.Io.Dir.cwd().readFileAlloc(b.graph.io, path, b.allocator, .limited(1024 * 1024)) catch |err| {
        std.process.fatal("error: component manifest '{s}' is missing or unreadable: {s}", .{ path, @errorName(err) });
    };
    const root = std.json.parseFromSliceLeaky(std.json.Value, b.allocator, bytes, .{}) catch |err| {
        std.process.fatal("error: component manifest '{s}' is not valid JSON: {s}", .{ path, @errorName(err) });
    };
    if (root != .object) std.process.fatal("error: component manifest '{s}' is not an object", .{path});
    return decodeComponentInputs(b, target, root.object) catch |err| {
        std.process.fatal("error: component manifest '{s}' is invalid: {s}", .{ path, @errorName(err) });
    };
}

fn manifestArray(allocator: std.mem.Allocator, obj: std.json.ObjectMap, key: []const u8, required: bool) ![]const []const u8 {
    const value = obj.get(key) orelse {
        if (required) return error.MissingManifestField;
        return &.{};
    };
    if (value != .array) return error.InvalidManifestField;
    var out = std.ArrayList([]const u8).empty;
    for (value.array.items) |item| {
        if (item != .string or item.string.len == 0) return error.InvalidManifestField;
        try out.append(allocator, item.string);
    }
    return out.toOwnedSlice(allocator);
}

fn concatLists(allocator: std.mem.Allocator, base: []const []const u8, extra: []const []const u8) ![]const []const u8 {
    if (extra.len == 0) return base;
    var out = std.ArrayList([]const u8).empty;
    try out.appendSlice(allocator, base);
    try out.appendSlice(allocator, extra);
    return out.toOwnedSlice(allocator);
}

fn decodeComponentInputs(b: *std.Build, target: std.Build.ResolvedTarget, obj: std.json.ObjectMap) !ComponentInputs {
    const a = b.allocator;
    const zstd_value = obj.get("zstd") orelse return error.MissingManifestField;
    if (zstd_value != .object) return error.InvalidManifestField;
    const zstd_root_value = zstd_value.object.get("root") orelse return error.MissingManifestField;
    if (zstd_root_value != .string or zstd_root_value.string.len == 0) return error.InvalidManifestField;

    var sources = try manifestArray(a, obj, "sources", true);
    var zstd_sources = try manifestArray(a, zstd_value.object, "sources", true);
    var include_paths = try manifestArray(a, obj, "include_paths", true);
    var flags = try manifestArray(a, obj, "flags", true);
    const zig_objects = try manifestArray(a, obj, "zig_objects", true);
    if (sources.len == 0 or zstd_sources.len == 0 or zig_objects.len == 0) return error.EmptyRequiredList;

    const platforms_value = obj.get("platforms") orelse return error.MissingManifestField;
    if (platforms_value != .object) return error.InvalidManifestField;
    const platform_value = platforms_value.object.get(@tagName(target.result.os.tag)) orelse
        platforms_value.object.get("default") orelse return error.MissingDefaultPlatform;
    if (platform_value != .object) return error.InvalidManifestField;
    sources = try concatLists(a, sources, try manifestArray(a, platform_value.object, "sources", false));
    zstd_sources = try concatLists(a, zstd_sources, try manifestArray(a, platform_value.object, "zstd_sources", false));
    include_paths = try concatLists(a, include_paths, try manifestArray(a, platform_value.object, "include_paths", false));
    flags = try concatLists(a, flags, try manifestArray(a, platform_value.object, "flags", false));

    return .{
        .sources = sources,
        .zstd_root = zstd_root_value.string,
        .zstd_sources = zstd_sources,
        .include_paths = include_paths,
        .flags = flags,
        .zig_objects = zig_objects,
    };
}
