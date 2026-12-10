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
extern fn holo_registry_plugin_id(registry: ?*anyopaque, index: c_int) ?[*:0]const u8;

// Responses go to stdout (pipeable); diagnostics stay on stderr.
var g_io: std.Io = undefined;

fn emitResponse(text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(g_io, text) catch return;
    std.Io.File.stdout().writeStreamingAll(g_io, "\n") catch return;
}

fn usage() void {
    std.debug.print(
        \\Holotheca CLI
        \\  holotheca demo <unit-root> <paged.dll> <text.dll>
        \\  holotheca unit <unit-root> <plugin.dll>...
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
    if (args.len < 5) {
        usage();
        return false;
    }
    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);
    _ = holo_registry_set_unit_root(registry, args[2].ptr);
    if (!load(registry, args[3])) return false;
    if (!load(registry, args[4])) return false;
    if (!openUnit(registry, args[2])) return false;

    const count = holo_registry_count(registry);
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
        if (!load(registry, args[i])) return false;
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
        if (!load(registry, args[index])) return false;
    }
    if (!openUnit(registry, args[2])) return false;

    const allocator = std.heap.page_allocator;
    const id = holo_registry_unit_id(registry);
    const driver = holo_registry_unit_driver(registry);
    const out = std.fmt.allocPrint(allocator, "{{\"unit\":\"{s}\",\"driver\":\"{s}\"}}", .{
        if (id) |value| std.mem.span(value) else "",
        if (driver) |value| std.mem.span(value) else "",
    }) catch return false;
    defer allocator.free(out);
    emitResponse(out);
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
