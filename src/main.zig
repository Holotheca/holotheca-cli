// SPDX-License-Identifier: Apache-2.0
// Holotheca CLI: thin shell over the C core. Plugins are loaded at runtime.

const std = @import("std");

extern fn holo_registry_new() ?*anyopaque;
extern fn holo_registry_free(registry: ?*anyopaque) void;
extern fn holo_registry_set_unit_root(registry: ?*anyopaque, root: [*:0]const u8) c_int;
extern fn holo_registry_add(registry: ?*anyopaque, path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_registry_count(registry: ?*anyopaque) c_int;
extern fn holo_registry_describe(registry: ?*anyopaque, index: c_int) ?[*:0]const u8;
extern fn holo_registry_query(
    registry: ?*anyopaque,
    index: c_int,
    request: [*:0]const u8,
    response: *?[*:0]u8,
    error_out: [*]u8,
    error_len: usize,
) c_int;
extern fn holo_registry_free_response(response: ?[*:0]u8) void;
extern fn holo_registry_open_unit(registry: ?*anyopaque, unit_root: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_registry_unit_id(registry: ?*anyopaque) ?[*:0]const u8;
extern fn holo_registry_unit_driver(registry: ?*anyopaque) ?[*:0]const u8;
extern fn holo_registry_unit_generation(registry: ?*anyopaque) ?[*:0]const u8;
extern fn holo_unit_switch(unit_root: [*:0]const u8, generation: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_unit_verify(unit_root: [*:0]const u8, out_checked: *usize, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_unit_pack(unit_root: [*:0]const u8, out_path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_unit_pack_ex(unit_root: [*:0]const u8, out_path: [*:0]const u8, force_zip64: c_int, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_unit_unpack(holo_path: [*:0]const u8, dest_dir: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_unit_level(registry: ?*anyopaque, unit_root: [*:0]const u8, out_level: *c_int, out_checksums: *usize, out_has_checksums: *c_int, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_registry_plugin_id(registry: ?*anyopaque, index: c_int) ?[*:0]const u8;
extern fn holo_registry_plugin_kind(registry: ?*anyopaque, index: c_int) ?[*:0]const u8;
extern fn holo_registry_plugin_capability_count(registry: ?*anyopaque, index: c_int) usize;
extern fn holo_registry_plugin_capability(registry: ?*anyopaque, index: c_int, capability_index: usize) ?[*:0]const u8;
extern fn holo_registry_plugin_observed_verified(registry: ?*anyopaque, index: c_int) c_int;
extern fn holo_validate_plugin_manifest_file(path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_validate_unit_manifest_file(path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_registry_load_lock(registry: ?*anyopaque, lock_path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;

// Responses go to stdout (pipeable); diagnostics stay on stderr.
var g_io: std.Io = undefined;

fn emitRaw(text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(g_io, text) catch return;
}

fn emitResponse(text: []const u8) void {
    emitRaw(text);
    emitRaw("\n");
}

fn appendJsonString(list: *std.ArrayList(u8), allocator: std.mem.Allocator, text: []const u8) void {
    list.append(allocator, '"') catch return;
    for (text) |byte| {
        switch (byte) {
            '"' => list.appendSlice(allocator, "\\\"") catch return,
            '\\' => list.appendSlice(allocator, "\\\\") catch return,
            '\n' => list.appendSlice(allocator, "\\n") catch return,
            '\r' => list.appendSlice(allocator, "\\r") catch return,
            '\t' => list.appendSlice(allocator, "\\t") catch return,
            else => list.append(allocator, byte) catch return,
        }
    }
    list.append(allocator, '"') catch return;
}

fn usage() void {
    std.debug.print(
        \\Holotheca CLI
        \\  holotheca demo <unit-root> <plugin.dll>...|<plugins.lock>
        \\  holotheca unit <unit-root> <plugin.dll>...|<plugins.lock>
        \\  holotheca health <unit-root> <plugin.dll>...|<plugins.lock>
        \\  holotheca validate <plugin|unit> <manifest.json>
        \\  holotheca lock <plugins.lock>
        \\  holotheca inspect <plugin.dll>
        \\  holotheca switch <unit-root> <generation>
        \\  holotheca verify <unit-root>
        \\  holotheca level <unit-root> [plugin.dll|plugins.lock]...
        \\  holotheca pack <unit-root> <out.holo> [--zip64]
        \\  holotheca unpack <file.holo> <dest-dir>
        \\  holotheca plugins <plugin.dll>...
        \\  holotheca query <plugin.dll> <unit-root> <json-request>
        \\
    , .{});
}

fn openUnit(registry: ?*anyopaque, unit_root: [:0]const u8) bool {
    var error_buf: [1024]u8 = undefined;
    const rc = holo_registry_open_unit(registry, unit_root.ptr, &error_buf, error_buf.len);
    if (rc != 0) {
        std.debug.print("unit {s} rejected ({d}): {s}\n", .{
            unit_root,
            rc,
            std.mem.sliceTo(&error_buf, 0),
        });
        return false;
    }
    const id = holo_registry_unit_id(registry);
    const driver = holo_registry_unit_driver(registry);
    std.debug.print("unit {s} bound to driver {s}\n", .{
        if (id) |value| std.mem.span(value) else "?",
        if (driver) |value| std.mem.span(value) else "?",
    });
    return true;
}

fn load(registry: ?*anyopaque, path: [:0]const u8) bool {
    var error_buf: [1024]u8 = undefined;
    const rc = holo_registry_add(registry, path.ptr, &error_buf, error_buf.len);
    if (rc != 0) {
        std.debug.print("load {s} failed ({d}): {s}\n", .{
            path,
            rc,
            std.mem.sliceTo(&error_buf, 0),
        });
        return false;
    }
    return true;
}

// Every command that takes plugin paths also accepts a plugins.lock file.
fn loadSource(registry: ?*anyopaque, path: [:0]const u8) bool {
    if (std.mem.endsWith(u8, path, ".lock")) {
        var error_buf: [1024]u8 = undefined;
        const rc = holo_registry_load_lock(registry, path.ptr, &error_buf, error_buf.len);
        if (rc != 0) {
            std.debug.print("load {s} failed ({d}): {s}\n", .{
                path,
                rc,
                std.mem.sliceTo(&error_buf, 0),
            });
            return false;
        }
        return true;
    }
    return load(registry, path);
}

fn call(registry: ?*anyopaque, index: c_int, request: [:0]const u8) bool {
    var response: ?[*:0]u8 = null;
    var error_buf: [1024]u8 = undefined;
    const rc = holo_registry_query(
        registry,
        index,
        request.ptr,
        &response,
        &error_buf,
        error_buf.len,
    );
    if (rc != 0) {
        std.debug.print("query failed ({d}): {s}\n", .{
            rc,
            std.mem.sliceTo(&error_buf, 0),
        });
        return false;
    }
    if (response) |value| {
        emitResponse(std.mem.span(value));
        holo_registry_free_response(value);
    }
    return true;
}

fn cmdDemo(args: []const [:0]const u8) bool {
    if (args.len < 4) {
        usage();
        return false;
    }
    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);
    _ = holo_registry_set_unit_root(registry, args[2].ptr);
    var source_index: usize = 3;
    while (source_index < args.len) : (source_index += 1) {
        if (!loadSource(registry, args[source_index])) return false;
    }
    if (!openUnit(registry, args[2])) return false;

    const count = holo_registry_count(registry);
    if (count < 2) {
        std.debug.print("demo needs at least 2 plugins, loaded {d}\n", .{count});
        return false;
    }
    std.debug.print("loaded {d} plugins\n", .{count});
    var index: c_int = 0;
    while (index < count) : (index += 1) {
        const described = holo_registry_describe(registry, index);
        if (described) |value| {
            std.debug.print("plugin[{d}] {s}\n", .{ index, std.mem.span(value) });
        }
    }
    if (!call(registry, 0, "{\"op\":\"get_page\",\"page\":2}")) return false;
    if (!call(registry, 1, "{\"op\":\"filter\",\"text\":\"abcabc\",\"needle\":\"abc\"}")) return false;
    return true;
}

fn cmdPlugins(args: []const [:0]const u8) bool {
    if (args.len < 3) {
        usage();
        return false;
    }
    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);
    var i: usize = 2;
    while (i < args.len) : (i += 1) {
        if (!loadSource(registry, args[i])) return false;
    }
    const count = holo_registry_count(registry);
    std.debug.print("loaded {d} plugins\n", .{count});
    var index: c_int = 0;
    while (index < count) : (index += 1) {
        const described = holo_registry_describe(registry, index);
        if (described) |value| {
            std.debug.print("plugin[{d}] {s}\n", .{ index, std.mem.span(value) });
        }
    }
    return true;
}

fn cmdQuery(args: []const [:0]const u8) bool {
    if (args.len < 5) {
        usage();
        return false;
    }
    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);
    _ = holo_registry_set_unit_root(registry, args[3].ptr);
    if (!load(registry, args[2])) return false;
    return call(registry, 0, args[4]);
}

fn cmdInspect(args: []const [:0]const u8) bool {
    if (args.len < 3) {
        usage();
        return false;
    }
    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);
    if (!load(registry, args[2])) return false;
    const manifest = holo_registry_describe(registry, 0) orelse return false;
    emitResponse(std.mem.span(manifest));
    return true;
}

fn cmdLock(args: []const [:0]const u8) bool {
    if (args.len < 3) {
        usage();
        return false;
    }
    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);

    var error_buf: [1024]u8 = undefined;
    const rc = holo_registry_load_lock(registry, args[2].ptr, &error_buf, error_buf.len);
    if (rc != 0) {
        std.debug.print("lock rejected ({d}): {s}\n", .{ rc, std.mem.sliceTo(&error_buf, 0) });
        return false;
    }

    const allocator = std.heap.page_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);

    const count = holo_registry_count(registry);
    var header: [48]u8 = undefined;
    const header_text = std.fmt.bufPrint(&header, "{{\"loaded\":{d},\"ids\":[", .{count}) catch return false;
    out.appendSlice(allocator, header_text) catch return false;

    var index: c_int = 0;
    while (index < count) : (index += 1) {
        if (index > 0) {
            out.append(allocator, ',') catch return false;
        }
        const id = holo_registry_plugin_id(registry, index);
        appendJsonString(&out, allocator, if (id) |value| std.mem.span(value) else "");
    }
    out.appendSlice(allocator, "]}") catch return false;
    emitResponse(out.items);
    return true;
}

fn cmdValidate(args: []const [:0]const u8) bool {
    if (args.len < 4) {
        usage();
        return false;
    }
    const kind = std.mem.span(args[2].ptr);
    const path = args[3];
    var error_buf: [1024]u8 = undefined;

    var rc: c_int = 0;
    if (std.mem.eql(u8, kind, "plugin")) {
        rc = holo_validate_plugin_manifest_file(path.ptr, &error_buf, error_buf.len);
    } else if (std.mem.eql(u8, kind, "unit")) {
        rc = holo_validate_unit_manifest_file(path.ptr, &error_buf, error_buf.len);
    } else {
        std.debug.print("validate: kind must be 'plugin' or 'unit'\n", .{});
        return false;
    }

    if (rc != 0) {
        std.debug.print("invalid ({d}): {s}\n", .{ rc, std.mem.sliceTo(&error_buf, 0) });
        return false;
    }
    emitResponse("{\"ok\":true}");
    return true;
}

fn cmdHealth(args: []const [:0]const u8) bool {
    if (args.len < 3) {
        usage();
        return false;
    }
    const unit_root = args[2];
    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);
    _ = holo_registry_set_unit_root(registry, unit_root.ptr);

    var loaded_ok = true;
    var arg_index: usize = 3;
    while (arg_index < args.len) : (arg_index += 1) {
        if (!loadSource(registry, args[arg_index])) loaded_ok = false;
    }
    const unit_ok = openUnit(registry, unit_root);
    const healthy = loaded_ok and unit_ok;

    const allocator = std.heap.page_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);

    out.appendSlice(allocator, if (healthy) "{\"healthy\":true" else "{\"healthy\":false") catch return false;

    out.appendSlice(allocator, ",\"unit\":{") catch return false;
    if (unit_ok) {
        const id = holo_registry_unit_id(registry);
        const driver = holo_registry_unit_driver(registry);
        const generation = holo_registry_unit_generation(registry);
        out.appendSlice(allocator, "\"id\":") catch return false;
        appendJsonString(&out, allocator, if (id) |value| std.mem.span(value) else "");
        out.appendSlice(allocator, ",\"driver\":") catch return false;
        appendJsonString(&out, allocator, if (driver) |value| std.mem.span(value) else "");
        out.appendSlice(allocator, ",\"generation\":") catch return false;
        if (generation) |value| {
            appendJsonString(&out, allocator, std.mem.span(value));
        } else {
            out.appendSlice(allocator, "null") catch return false;
        }
        out.appendSlice(allocator, ",\"status\":\"bound\"") catch return false;
    } else {
        out.appendSlice(allocator, "\"status\":\"unbound\"") catch return false;
    }
    out.appendSlice(allocator, "},\"plugins\":[") catch return false;

    const count = holo_registry_count(registry);
    var index: c_int = 0;
    while (index < count) : (index += 1) {
        if (index > 0) {
            out.append(allocator, ',') catch return false;
        }
        out.appendSlice(allocator, "{\"id\":") catch return false;
        const id = holo_registry_plugin_id(registry, index);
        appendJsonString(&out, allocator, if (id) |value| std.mem.span(value) else "");

        out.appendSlice(allocator, ",\"kind\":") catch return false;
        const kind = holo_registry_plugin_kind(registry, index);
        appendJsonString(&out, allocator, if (kind) |value| std.mem.span(value) else "");

        out.appendSlice(allocator, ",\"declared\":[") catch return false;
        const capability_count = holo_registry_plugin_capability_count(registry, index);
        var capability_index: usize = 0;
        while (capability_index < capability_count) : (capability_index += 1) {
            if (capability_index > 0) {
                out.append(allocator, ',') catch return false;
            }
            const capability = holo_registry_plugin_capability(registry, index, capability_index);
            appendJsonString(&out, allocator, if (capability) |value| std.mem.span(value) else "");
        }
        out.appendSlice(allocator, "]") catch return false;

        // ADR-0010: without a driver-side probe, nothing is observed. Report
        // "unverified" instead of pretending declared == observed.
        const verified = holo_registry_plugin_observed_verified(registry, index) != 0;
        if (verified) {
            out.appendSlice(allocator, ",\"observed\":\"verified\",\"effective\":\"pending\"") catch return false;
        } else {
            out.appendSlice(allocator, ",\"observed\":\"unverified\",\"effective\":\"unverified\"") catch return false;
        }
        out.appendSlice(allocator, "}") catch return false;
    }
    out.appendSlice(allocator, "]}") catch return false;

    emitResponse(out.items);
    return healthy;
}

fn cmdUnit(args: []const [:0]const u8) bool {
    if (args.len < 4) {
        usage();
        return false;
    }
    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);
    _ = holo_registry_set_unit_root(registry, args[2].ptr);
    var index: usize = 3;
    while (index < args.len) : (index += 1) {
        if (!loadSource(registry, args[index])) return false;
    }
    if (!openUnit(registry, args[2])) return false;

    const allocator = std.heap.page_allocator;
    const id = holo_registry_unit_id(registry);
    const driver = holo_registry_unit_driver(registry);
    const generation = holo_registry_unit_generation(registry);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    out.appendSlice(allocator, "{\"unit\":") catch return false;
    appendJsonString(&out, allocator, if (id) |value| std.mem.span(value) else "");
    out.appendSlice(allocator, ",\"driver\":") catch return false;
    appendJsonString(&out, allocator, if (driver) |value| std.mem.span(value) else "");
    out.appendSlice(allocator, ",\"generation\":") catch return false;
    if (generation) |value| {
        appendJsonString(&out, allocator, std.mem.span(value));
    } else {
        out.appendSlice(allocator, "null") catch return false;
    }
    out.appendSlice(allocator, "}") catch return false;
    emitResponse(out.items);
    return true;
}

fn cmdLevel(args: []const [:0]const u8) bool {
    if (args.len < 3) {
        usage();
        return false;
    }
    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);
    var source_index: usize = 3;
    while (source_index < args.len) : (source_index += 1) {
        if (!loadSource(registry, args[source_index])) return false;
    }

    var level: c_int = 0;
    var checksums: usize = 0;
    var has_checksums: c_int = 0;
    var error_buf: [1024]u8 = undefined;
    const rc = holo_unit_level(registry, args[2].ptr, &level, &checksums, &has_checksums, &error_buf, error_buf.len);
    if (rc != 0) {
        std.debug.print("level failed (reached {d}): {s}\n", .{ level, std.mem.sliceTo(&error_buf, 0) });
        return false;
    }
    var buffer: [128]u8 = undefined;
    const text = std.fmt.bufPrint(
        &buffer,
        "{{\"level\":{d},\"has_checksums\":{s},\"checksums\":{d},\"driver_loaded\":{s}}}",
        .{ level, if (has_checksums != 0) "true" else "false", checksums, if (level >= 3) "true" else "false" },
    ) catch return false;
    emitResponse(text);
    return true;
}

fn cmdVerify(args: []const [:0]const u8) bool {
    if (args.len < 3) {
        usage();
        return false;
    }
    var checked: usize = 0;
    var error_buf: [1024]u8 = undefined;
    const rc = holo_unit_verify(args[2].ptr, &checked, &error_buf, error_buf.len);
    if (rc != 0) {
        std.debug.print("verify failed ({d}): {s}\n", .{ rc, std.mem.sliceTo(&error_buf, 0) });
        return false;
    }
    var buffer: [64]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{{\"verified\":true,\"checksums\":{d}}}", .{checked}) catch return false;
    emitResponse(text);
    return true;
}

fn cmdPack(args: []const [:0]const u8) bool {
    if (args.len < 4) {
        usage();
        return false;
    }
    var force_zip64: c_int = 0;
    var arg_index: usize = 4;
    while (arg_index < args.len) : (arg_index += 1) {
        if (std.mem.eql(u8, args[arg_index], "--zip64")) {
            force_zip64 = 1;
        } else {
            std.debug.print("pack: unknown option {s}\n", .{args[arg_index]});
            return false;
        }
    }
    var error_buf: [1024]u8 = undefined;
    const rc = holo_unit_pack_ex(args[2].ptr, args[3].ptr, force_zip64, &error_buf, error_buf.len);
    if (rc != 0) {
        std.debug.print("pack failed ({d}): {s}\n", .{ rc, std.mem.sliceTo(&error_buf, 0) });
        return false;
    }
    emitResponse("{\"packed\":true}");
    return true;
}

fn cmdUnpack(args: []const [:0]const u8) bool {
    if (args.len < 4) {
        usage();
        return false;
    }
    var error_buf: [1024]u8 = undefined;
    const rc = holo_unit_unpack(args[2].ptr, args[3].ptr, &error_buf, error_buf.len);
    if (rc != 0) {
        std.debug.print("unpack failed ({d}): {s}\n", .{ rc, std.mem.sliceTo(&error_buf, 0) });
        return false;
    }
    emitResponse("{\"unpacked\":true}");
    return true;
}

fn cmdSwitch(args: []const [:0]const u8) bool {
    if (args.len < 4) {
        usage();
        return false;
    }
    var error_buf: [1024]u8 = undefined;
    const rc = holo_unit_switch(args[2].ptr, args[3].ptr, &error_buf, error_buf.len);
    if (rc != 0) {
        std.debug.print("switch rejected ({d}): {s}\n", .{ rc, std.mem.sliceTo(&error_buf, 0) });
        return false;
    }
    emitResponse("{\"switched\":true}");
    return true;
}

pub fn main(init: std.process.Init) !void {
    g_io = init.io;
    const allocator = std.heap.page_allocator;
    var iterator = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer iterator.deinit();
    var args: std.ArrayList([:0]const u8) = .empty;
    defer args.deinit(allocator);
    while (iterator.next()) |arg| {
        try args.append(allocator, arg);
    }
    const items = args.items;
    if (items.len < 2) {
        usage();
        return;
    }
    const command = std.mem.span(items[1].ptr);
    const ok = if (std.mem.eql(u8, command, "demo"))
        cmdDemo(items)
    else if (std.mem.eql(u8, command, "unit"))
        cmdUnit(items)
    else if (std.mem.eql(u8, command, "health"))
        cmdHealth(items)
    else if (std.mem.eql(u8, command, "validate"))
        cmdValidate(items)
    else if (std.mem.eql(u8, command, "lock"))
        cmdLock(items)
    else if (std.mem.eql(u8, command, "inspect"))
        cmdInspect(items)
    else if (std.mem.eql(u8, command, "switch"))
        cmdSwitch(items)
    else if (std.mem.eql(u8, command, "verify"))
        cmdVerify(items)
    else if (std.mem.eql(u8, command, "level"))
        cmdLevel(items)
    else if (std.mem.eql(u8, command, "pack"))
        cmdPack(items)
    else if (std.mem.eql(u8, command, "unpack"))
        cmdUnpack(items)
    else if (std.mem.eql(u8, command, "plugins"))
        cmdPlugins(items)
    else if (std.mem.eql(u8, command, "query"))
        cmdQuery(items)
    else blk: {
        usage();
        break :blk false;
    };
    if (!ok) {
        std.process.exit(1);
    }
}
