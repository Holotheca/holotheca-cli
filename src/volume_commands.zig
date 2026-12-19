// SPDX-License-Identifier: Apache-2.0
// WP02 B06/B07: `holotheca volume ...` command surface over the C volume
// component (holo/volume.h): create a set from a JSON spec, append, inspect
// availability, verify, read, search, repack and reclaim.
//
// Exit codes: 0 success; 2 usage; otherwise 10 + HOLO_VOLUME_* code
// (e.g. 12 not found, 14 offline, 15 corrupt, 16 untrusted, 17 incomplete,
//  18 locked, 19 no space, 20 oversize, 22 read-only/conflict).
const std = @import("std");

extern fn holo_fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern fn fseek(stream: ?*anyopaque, offset: c_long, whence: c_int) c_int;
extern fn ftell(stream: ?*anyopaque) c_long;
extern fn fread(ptr: [*]u8, size: usize, count: usize, stream: ?*anyopaque) usize;
extern fn fwrite(ptr: [*]const u8, size: usize, count: usize, stream: ?*anyopaque) usize;
extern fn fclose(stream: ?*anyopaque) c_int;

const SEEK_SET: c_int = 0;
const SEEK_END: c_int = 2;

const HoloVolumeInput = extern struct {
    name: [*:0]const u8,
    purpose: ?[*:0]const u8,
    kind: ?[*:0]const u8,
    group: ?[*:0]const u8,
    names: ?[*]const [*:0]const u8,
    name_count: usize,
    data: ?[*]const u8,
    len: usize,
    deps: ?[*]const [*:0]const u8,
    dep_count: usize,
};

const HoloVolumePlanOptions = extern struct {
    set_id: ?[*:0]const u8,
    strategy: c_int,
    capacity: usize,
    block_limit: usize,
    codec: c_int,
    next_volume: c_int,
    space_budget: usize,
    kill_at: ?[*:0]const u8,
};

const HoloVolumeCommitResult = extern struct {
    generation: c_int,
    new_volumes: c_uint,
    volumes: c_uint,
    objects: c_uint,
    bytes: c_ulonglong,
    catalog_sha256: [65]u8,
};

const HoloVolumeReclaimResult = extern struct {
    generation: c_int,
    removed_volumes: c_uint,
    removed_files: c_uint,
    removed_bytes: c_ulonglong,
    catalog_sha256: [65]u8,
};

extern fn holo_volume_create(set_dir: [*:0]const u8, inputs: [*]const HoloVolumeInput, count: usize, options: *const HoloVolumePlanOptions, result: ?*HoloVolumeCommitResult, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_volume_append(set_dir: [*:0]const u8, inputs: [*]const HoloVolumeInput, count: usize, options: *const HoloVolumePlanOptions, result: ?*HoloVolumeCommitResult, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_volume_status(set_dir: [*:0]const u8, json: *?[*]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_volume_verify(set_dir: [*:0]const u8, deep: c_int, json: *?[*]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_volume_read(set_dir: [*:0]const u8, object_ref: [*:0]const u8, data: *?[*]u8, out_len: *usize, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_volume_check_available(set_dir: [*:0]const u8, object_ref: [*:0]const u8, json: *?[*]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_volume_search(set_dir: [*:0]const u8, needle: [*:0]const u8, json: *?[*]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_volume_repack(set_dir: [*:0]const u8, options: *const HoloVolumePlanOptions, result: ?*HoloVolumeCommitResult, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_volume_reclaim(set_dir: [*:0]const u8, result: ?*HoloVolumeReclaimResult, json: *?[*]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_volume_free(pointer: ?*anyopaque) void;

var g_io: std.Io = undefined;
var g_alloc: std.mem.Allocator = undefined;

const USAGE =
    \\holotheca volume <subcommand> ...
    \\  holotheca volume pack <set-dir> <spec.json> [--set-id <id>] [--strategy capacity|purpose|object-set]
    \\        [--capacity <bytes>] [--block-limit <bytes>] [--codec 0|1] [--space-budget <bytes>] [--kill-at <stage>]
    \\  holotheca volume append <set-dir> <spec.json> [--strategy ...] [--capacity ...] [--block-limit ...]
    \\        [--codec 0|1] [--space-budget <bytes>] [--kill-at <stage>]
    \\  holotheca volume status <set-dir>
    \\  holotheca volume verify <set-dir> [--deep]
    \\  holotheca volume read <set-dir> <object-id-or-name> [--out <file>] [--check-deps]
    \\        (--check-deps: the object and its transitive dependency closure must be available;
    \\         offline/corrupt/untrusted dependencies are refused before any byte is returned)
    \\  holotheca volume search <set-dir> <needle>
    \\  holotheca volume repack <set-dir> [--strategy ...] [--capacity ...] [--block-limit ...]
    \\        [--codec 0|1] [--space-budget <bytes>] [--kill-at lock|after-volume-1|after-volumes|before-swap|after-swap]
    \\  holotheca volume reclaim <set-dir>
    \\  holotheca volume help
    \\
    \\spec.json: {"set_id":"...","strategy":"purpose","capacity":4096,"block_limit":256,"codec":0,
    \\  "objects":[{"name":"texts/a.txt","purpose":"text","kind":"text","file":"a.txt"|"text":"inline",
    \\              "group":"","deps":["<64-hex-content-id>"]}]}
    \\  `file` is relative to the spec file's directory. Object identity is the sha256 of the bytes.
    \\  `--capacity`/`--block-limit`/`--codec`/`--strategy` override the spec.
    \\Exit codes: 0 ok; 2 usage; otherwise 10 + volume code (12 not found, 14 offline, 15 corrupt,
    \\  16 untrusted, 17 incomplete, 18 locked, 19 no space, 20 oversize, 22 read-only/conflict).
    \\
;

fn emitRaw(text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(g_io, text) catch return;
}

fn emitResponse(text: []const u8) void {
    emitRaw(text);
    emitRaw("\n");
}

fn readFileAlloc(alloc: std.mem.Allocator, path: [:0]const u8, limit: usize) ?[]u8 {
    const handle = holo_fopen(path.ptr, "rb") orelse return null;
    defer _ = fclose(handle);
    if (fseek(handle, 0, SEEK_END) != 0) return null;
    const size = ftell(handle);
    if (size < 0 or @as(usize, @intCast(size)) > limit) return null;
    if (fseek(handle, 0, SEEK_SET) != 0) return null;
    const buffer = alloc.alloc(u8, @intCast(size)) catch return null;
    const read = fread(buffer.ptr, 1, buffer.len, handle);
    if (read != buffer.len) {
        alloc.free(buffer);
        return null;
    }
    return buffer;
}

fn writeFile(path: [:0]const u8, data: []const u8) bool {
    const handle = holo_fopen(path.ptr, "wb") orelse return false;
    var ok = true;
    if (data.len > 0) {
        ok = fwrite(data.ptr, 1, data.len, handle) == data.len;
    }
    if (fclose(handle) != 0) ok = false;
    return ok;
}

fn z(alloc: std.mem.Allocator, text: []const u8) ?[:0]u8 {
    const buffer = alloc.allocSentinel(u8, text.len, 0) catch return null;
    @memcpy(buffer[0..text.len], text);
    return buffer;
}

fn jsonStr(value: std.json.Value, key: []const u8) ?[]const u8 {
    if (value != .object) return null;
    const found = value.object.get(key) orelse return null;
    if (found != .string) return null;
    return found.string;
}

fn jsonInt(value: std.json.Value, key: []const u8) ?i64 {
    if (value != .object) return null;
    const found = value.object.get(key) orelse return null;
    if (found != .integer) return null;
    return found.integer;
}

fn parseStrategy(text: []const u8) ?c_int {
    if (std.mem.eql(u8, text, "capacity")) return 0;
    if (std.mem.eql(u8, text, "purpose")) return 1;
    if (std.mem.eql(u8, text, "object-set") or std.mem.eql(u8, text, "object_set")) return 2;
    return null;
}

fn parseCodec(text: []const u8) ?c_int {
    if (std.mem.eql(u8, text, "0") or std.mem.eql(u8, text, "none") or std.mem.eql(u8, text, "stored")) return 0;
    if (std.mem.eql(u8, text, "1") or std.mem.eql(u8, text, "zstd")) return 1;
    return null;
}

const Spec = struct {
    set_id: ?[]const u8 = null,
    strategy: c_int = 1,
    capacity: usize = 0,
    block_limit: usize = 0,
    codec: c_int = 0,
    space_budget: usize = 0,
    objects: ?[]const std.json.Value = null,
};

const Built = struct {
    inputs: []HoloVolumeInput,
    values: []std.json.Value,
    parsed: std.json.Parsed(std.json.Value),
};

fn loadSpec(alloc: std.mem.Allocator, spec_path: [:0]const u8, spec: *Spec, built: *Built, error_buf: *[1024]u8) bool {
    const bytes = readFileAlloc(alloc, spec_path, 64 * 1024 * 1024) orelse {
        std.debug.print("volume: cannot read spec {s}\n", .{spec_path});
        return false;
    };
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, bytes, .{}) catch {
        std.debug.print("volume: spec {s} is not valid JSON\n", .{spec_path});
        return false;
    };
    built.parsed = parsed;
    const root = parsed.value;
    if (root != .object) {
        std.debug.print("volume: spec must be a JSON object\n", .{});
        return false;
    }
    if (jsonStr(root, "set_id")) |v| spec.set_id = v;
    if (jsonStr(root, "strategy")) |v| {
        spec.strategy = parseStrategy(v) orelse {
            std.debug.print("volume: unknown strategy {s}\n", .{v});
            return false;
        };
    }
    if (jsonInt(root, "capacity")) |v| spec.capacity = @intCast(v);
    if (jsonInt(root, "block_limit")) |v| spec.block_limit = @intCast(v);
    if (jsonStr(root, "codec")) |v| {
        spec.codec = parseCodec(v) orelse {
            std.debug.print("volume: unknown codec {s}\n", .{v});
            return false;
        };
    } else if (jsonInt(root, "codec")) |v| spec.codec = @intCast(v);
    if (jsonInt(root, "space_budget")) |v| spec.space_budget = @intCast(v);
    const objs_value = root.object.get("objects") orelse {
        std.debug.print("volume: spec has no objects array\n", .{});
        return false;
    };
    if (objs_value != .array) {
        std.debug.print("volume: spec objects is not an array\n", .{});
        return false;
    }
    spec.objects = objs_value.array.items;

    const spec_dir = std.fs.path.dirname(spec_path) orelse ".";
    const items = spec.objects.?;
    built.values = alloc.alloc(std.json.Value, items.len) catch return false;
    const inputs = alloc.alloc(HoloVolumeInput, items.len) catch return false;
    built.inputs = inputs;
    _ = error_buf;
    for (items, 0..) |item, i| {
        if (item != .object) {
            std.debug.print("volume: spec object {d} is not an object\n", .{i});
            return false;
        }
        const name = jsonStr(item, "name") orelse {
            std.debug.print("volume: spec object {d} has no name\n", .{i});
            return false;
        };
        const name_z = z(alloc, name) orelse return false;
        const purpose_z = if (jsonStr(item, "purpose")) |v| z(alloc, v) else null;
        const kind_z = if (jsonStr(item, "kind")) |v| z(alloc, v) else null;
        const group_z = if (jsonStr(item, "group")) |v| z(alloc, v) else null;
        var data: []const u8 = "";
        if (jsonStr(item, "file")) |rel| {
            const joined = std.fs.path.join(alloc, &.{ spec_dir, rel }) catch return false;
            const joined_z = z(alloc, joined) orelse return false;
            data = readFileAlloc(alloc, joined_z, 64 * 1024 * 1024) orelse {
                std.debug.print("volume: cannot read object file {s}\n", .{joined});
                return false;
            };
        } else if (jsonStr(item, "text")) |text| {
            data = alloc.dupe(u8, text) catch return false;
        } else {
            std.debug.print("volume: spec object {d} needs file or text\n", .{i});
            return false;
        }
        var deps_ptr: ?[*]const [*:0]const u8 = null;
        var dep_count: usize = 0;
        if (item.object.get("deps")) |deps| {
            if (deps == .string) {
                const dep_arr = alloc.alloc([*:0]const u8, 1) catch return false;
                const dz = z(alloc, deps.string) orelse return false;
                dep_arr[0] = dz.ptr;
                deps_ptr = dep_arr.ptr;
                dep_count = 1;
            } else if (deps == .array and deps.array.items.len > 0) {
                const dep_arr = alloc.alloc([*:0]const u8, deps.array.items.len) catch return false;
                var d: usize = 0;
                for (deps.array.items) |dv| {
                    if (dv != .string) {
                        std.debug.print("volume: dep of {s} is not a string\n", .{name});
                        return false;
                    }
                    const dz = z(alloc, dv.string) orelse return false;
                    dep_arr[d] = dz.ptr;
                    d += 1;
                }
                deps_ptr = dep_arr.ptr;
                dep_count = d;
            }
        }
        inputs[i] = .{
            .name = name_z.ptr,
            .purpose = if (purpose_z) |p| p.ptr else null,
            .kind = if (kind_z) |k| k.ptr else null,
            .group = if (group_z) |g| g.ptr else null,
            .names = null,
            .name_count = 0,
            .data = data.ptr,
            .len = data.len,
            .deps = deps_ptr,
            .dep_count = dep_count,
        };
    }
    return true;
}

const CliOverrides = struct {
    set_id: ?[]const u8 = null,
    strategy: ?c_int = null,
    capacity: ?usize = null,
    block_limit: ?usize = null,
    codec: ?c_int = null,
    space_budget: ?usize = null,
    kill_at: ?[]const u8 = null,
    deep: bool = false,
    check_deps: bool = false,
    out: ?[]const u8 = null,
};

fn nextValue(args: []const [:0]const u8, i: *usize, flag: []const u8) ?[]const u8 {
    if (i.* + 1 >= args.len) {
        std.debug.print("volume: {s} needs a value\n", .{flag});
        return null;
    }
    i.* += 1;
    return args[i.*];
}

fn parseFlags(args: []const [:0]const u8, over: *CliOverrides, positionals: *std.ArrayList([:0]const u8)) bool {
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--strategy")) {
            const v = nextValue(args, &i, arg) orelse return false;
            over.strategy = parseStrategy(v) orelse {
                std.debug.print("volume: unknown strategy {s}\n", .{v});
                return false;
            };
        } else if (std.mem.eql(u8, arg, "--capacity")) {
            const v = nextValue(args, &i, arg) orelse return false;
            over.capacity = std.fmt.parseInt(usize, v, 10) catch {
                std.debug.print("volume: bad --capacity\n", .{});
                return false;
            };
        } else if (std.mem.eql(u8, arg, "--block-limit")) {
            const v = nextValue(args, &i, arg) orelse return false;
            over.block_limit = std.fmt.parseInt(usize, v, 10) catch {
                std.debug.print("volume: bad --block-limit\n", .{});
                return false;
            };
        } else if (std.mem.eql(u8, arg, "--codec")) {
            const v = nextValue(args, &i, arg) orelse return false;
            over.codec = parseCodec(v) orelse {
                std.debug.print("volume: bad --codec\n", .{});
                return false;
            };
        } else if (std.mem.eql(u8, arg, "--space-budget")) {
            const v = nextValue(args, &i, arg) orelse return false;
            over.space_budget = std.fmt.parseInt(usize, v, 10) catch {
                std.debug.print("volume: bad --space-budget\n", .{});
                return false;
            };
        } else if (std.mem.eql(u8, arg, "--kill-at")) {
            over.kill_at = nextValue(args, &i, arg) orelse return false;
        } else if (std.mem.eql(u8, arg, "--set-id")) {
            over.set_id = nextValue(args, &i, arg) orelse return false;
        } else if (std.mem.eql(u8, arg, "--out")) {
            over.out = nextValue(args, &i, arg) orelse return false;
        } else if (std.mem.eql(u8, arg, "--deep")) {
            over.deep = true;
        } else if (std.mem.eql(u8, arg, "--check-deps")) {
            over.check_deps = true;
        } else if (std.mem.startsWith(u8, arg, "--")) {
            std.debug.print("volume: unknown option {s}\n", .{arg});
            return false;
        } else {
            positionals.append(g_alloc, arg) catch return false;
        }
    }
    return true;
}

fn buildOptions(alloc: std.mem.Allocator, spec: Spec, over: CliOverrides) HoloVolumePlanOptions {
    var opts = HoloVolumePlanOptions{
        .set_id = null,
        .strategy = spec.strategy,
        .capacity = spec.capacity,
        .block_limit = spec.block_limit,
        .codec = spec.codec,
        .next_volume = 0,
        .space_budget = spec.space_budget,
        .kill_at = null,
    };
    if (over.set_id) |v| {
        if (z(alloc, v)) |s| opts.set_id = s.ptr;
    } else if (spec.set_id) |v| {
        if (z(alloc, v)) |s| opts.set_id = s.ptr;
    }
    if (over.strategy) |v| opts.strategy = v;
    if (over.capacity) |v| opts.capacity = v;
    if (over.block_limit) |v| opts.block_limit = v;
    if (over.codec) |v| opts.codec = v;
    if (over.space_budget) |v| opts.space_budget = v;
    if (over.kill_at) |v| {
        if (z(alloc, v)) |s| opts.kill_at = s.ptr;
    }
    return opts;
}

fn printCommit(verb: []const u8, result: HoloVolumeCommitResult) void {
    var buf: [512]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{{\"{s}\":true,\"generation\":{d},\"new_volumes\":{d},\"volumes\":{d},\"objects\":{d},\"bytes\":{d},\"catalog_sha256\":\"{s}\"}}", .{
        verb,
        result.generation,
        result.new_volumes,
        result.volumes,
        result.objects,
        result.bytes,
        result.catalog_sha256[0..64],
    }) catch return;
    emitResponse(text);
}

fn printJson(ptr: ?[*]u8) void {
    if (ptr) |p| {
        const slice = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(p)), 0);
        emitResponse(slice);
        holo_volume_free(@ptrCast(p));
    }
}

fn failCode(what: []const u8, rc: c_int, error_buf: *[1024]u8) c_int {
    std.debug.print("volume {s}: rejected ({d}): {s}\n", .{ what, rc, std.mem.sliceTo(error_buf, 0) });
    return 10 + rc;
}

fn exitFor(rc: c_int) c_int {
    if (rc == 0) return 0;
    return 10 + rc;
}

pub fn run(items: []const [:0]const u8, io: std.Io) c_int {
    g_io = io;
    g_alloc = std.heap.page_allocator;
    if (items.len < 3) {
        std.debug.print("{s}", .{USAGE});
        return 2;
    }
    const sub = items[2];
    const args = items[3..];
    if (std.mem.eql(u8, sub, "help") or std.mem.eql(u8, sub, "--help") or std.mem.eql(u8, sub, "-h")) {
        std.debug.print("{s}", .{USAGE});
        return 0;
    }
    var over = CliOverrides{};
    var positionals: std.ArrayList([:0]const u8) = .empty;
    defer positionals.deinit(g_alloc);
    if (!parseFlags(args, &over, &positionals)) {
        return 2;
    }
    var error_buf: [1024]u8 = undefined;
    error_buf[0] = 0;

    if (std.mem.eql(u8, sub, "status")) {
        if (positionals.items.len != 1) {
            std.debug.print("{s}", .{USAGE});
            return 2;
        }
        var json: ?[*]u8 = null;
        const rc = holo_volume_status(positionals.items[0].ptr, &json, &error_buf, error_buf.len);
        printJson(json);
        if (rc != 0) {
            std.debug.print("volume status: rejected ({d}): {s}\n", .{ rc, std.mem.sliceTo(&error_buf, 0) });
        }
        return exitFor(rc);
    }
    if (std.mem.eql(u8, sub, "verify")) {
        if (positionals.items.len != 1) {
            std.debug.print("{s}", .{USAGE});
            return 2;
        }
        var json: ?[*]u8 = null;
        const rc = holo_volume_verify(positionals.items[0].ptr, if (over.deep) 1 else 0, &json, &error_buf, error_buf.len);
        printJson(json);
        if (rc != 0) {
            std.debug.print("volume verify: rejected ({d}): {s}\n", .{ rc, std.mem.sliceTo(&error_buf, 0) });
        }
        return exitFor(rc);
    }
    if (std.mem.eql(u8, sub, "read")) {
        if (positionals.items.len != 2) {
            std.debug.print("{s}", .{USAGE});
            return 2;
        }
        if (over.check_deps) {
            var check_json: ?[*]u8 = null;
            const check_rc = holo_volume_check_available(positionals.items[0].ptr, positionals.items[1].ptr, &check_json, &error_buf, error_buf.len);
            if (check_rc != 0) {
                printJson(check_json);
                return failCode("read", check_rc, &error_buf);
            }
            if (check_json) |p| holo_volume_free(@ptrCast(p));
        }
        var data: ?[*]u8 = null;
        var out_len: usize = 0;
        const rc = holo_volume_read(positionals.items[0].ptr, positionals.items[1].ptr, &data, &out_len, &error_buf, error_buf.len);
        if (rc != 0) {
            if (data) |p| holo_volume_free(@ptrCast(p));
            return failCode("read", rc, &error_buf);
        }
        var ok = true;
        if (over.out) |out_path| {
            const out_z = z(g_alloc, out_path) orelse return 1;
            const bytes: []const u8 = if (data) |p| p[0..out_len] else "";
            ok = writeFile(out_z, bytes);
            if (!ok) std.debug.print("volume read: cannot write {s}\n", .{out_path});
        } else {
            if (data) |p| emitRaw(p[0..out_len]);
        }
        if (data) |p| holo_volume_free(@ptrCast(p));
        return if (ok) 0 else 1;
    }
    if (std.mem.eql(u8, sub, "search")) {
        if (positionals.items.len != 2) {
            std.debug.print("{s}", .{USAGE});
            return 2;
        }
        var json: ?[*]u8 = null;
        const rc = holo_volume_search(positionals.items[0].ptr, positionals.items[1].ptr, &json, &error_buf, error_buf.len);
        printJson(json);
        if (rc != 0) {
            std.debug.print("volume search: rejected ({d}): {s}\n", .{ rc, std.mem.sliceTo(&error_buf, 0) });
        }
        return exitFor(rc);
    }
    if (std.mem.eql(u8, sub, "reclaim")) {
        if (positionals.items.len != 1) {
            std.debug.print("{s}", .{USAGE});
            return 2;
        }
        var result: HoloVolumeReclaimResult = undefined;
        var json: ?[*]u8 = null;
        const rc = holo_volume_reclaim(positionals.items[0].ptr, &result, &json, &error_buf, error_buf.len);
        printJson(json);
        if (rc != 0) {
            std.debug.print("volume reclaim: rejected ({d}): {s}\n", .{ rc, std.mem.sliceTo(&error_buf, 0) });
        }
        return exitFor(rc);
    }
    if (std.mem.eql(u8, sub, "repack")) {
        if (positionals.items.len != 1) {
            std.debug.print("{s}", .{USAGE});
            return 2;
        }
        const spec = Spec{};
        const opts = buildOptions(g_alloc, spec, over);
        var result: HoloVolumeCommitResult = undefined;
        const rc = holo_volume_repack(positionals.items[0].ptr, &opts, &result, &error_buf, error_buf.len);
        if (rc != 0) return failCode("repack", rc, &error_buf);
        printCommit("repacked", result);
        return 0;
    }
    if (std.mem.eql(u8, sub, "pack") or std.mem.eql(u8, sub, "append")) {
        if (positionals.items.len != 2) {
            std.debug.print("{s}", .{USAGE});
            return 2;
        }
        var spec = Spec{};
        var built: Built = undefined;
        if (!loadSpec(g_alloc, positionals.items[1], &spec, &built, &error_buf)) {
            return 2;
        }
        if (over.strategy == null) spec.strategy = if (std.mem.eql(u8, sub, "append")) 1 else spec.strategy;
        const opts = buildOptions(g_alloc, spec, over);
        var result: HoloVolumeCommitResult = undefined;
        const rc = if (std.mem.eql(u8, sub, "pack"))
            holo_volume_create(positionals.items[0].ptr, built.inputs.ptr, built.inputs.len, &opts, &result, &error_buf, error_buf.len)
        else
            holo_volume_append(positionals.items[0].ptr, built.inputs.ptr, built.inputs.len, &opts, &result, &error_buf, error_buf.len);
        if (rc != 0) return failCode(sub, rc, &error_buf);
        printCommit(if (std.mem.eql(u8, sub, "pack")) "packed" else "appended", result);
        return 0;
    }
    std.debug.print("volume: unknown subcommand {s}\n{s}", .{ sub, USAGE });
    return 2;
}
