// SPDX-License-Identifier: Apache-2.0
// A05 "object" command module: region image access (A03), compositions (A04),
// explicit external import and single plugin invocation over one shared
// registration path, and read-only provenance queries.
//
// main.zig only dispatches `holotheca object <subcommand> ...` here. This
// module is a plain consumer of the pinned C APIs (object_refs.h, region_map.h,
// composition.h, core plugin registry); it does not modify any upstream
// component.
//
// Registration model (the single K1 section 8 path shared by external import
// and a single plugin call):
//   * an explicit operation creates ONE A02 object `der-NNNN` whose facets are:
//       - `enhanced-image` (the produced RGB888 bytes; default facet), and
//       - `note` (the canonical `holo.derivation.v1` record: output, inputs,
//         operation kind/name/model/params, actor, recorded_at, provenance
//         edge reference);
//   * every input of the record is pinned to a fixed snapshot reference with a
//     content digest (region-image crop, region text, and the matched text
//     bytes selected with `utf8-bytes`);
//   * one `holo_objref_register_object` call commits the object, both facets,
//     the content blobs and the record in one A02 atomic replacement; then
//     one `holo_comp_put_provenance_edge` call per input appends the
//     `derived_from` source edges to the A04 composition store (the store
//     manifest is replaced atomically). If any A04 edge write fails, the CLI
//     restores the pre-registration bytes of both A02 files and the A04
//     manifest, so in-process failures leave no half record and no orphan;
//   * a process crash between the two stores can leave a record without its
//     edges (or, on a failed rollback, the reverse); readers detect that
//     state and return INCOMPLETE_DERIVATION_RECORD (60) instead of bytes.
//     There is no automatic repair on open/read;
//   * the derivation ledger is the `der-0001`, `der-0002`, ... object
//     namespace, enumerated read-only by probing. Only objects carrying a
//     complete, verified `holo.derivation.v1` record (record fields + output
//     bytes + resolvable inputs + matching source edges) are counted;
//   * reads (show/provenance/ops/stats/locate/compose/traverse) never mutate
//     the registry/store, never load a plugin and never increment a count.
//
// The A04 pagination cursor is treated as untrusted input. A cursor is only
// continued when it is the exact cursor this CLI session issued for the
// previous page; any other HMAC-valid cursor (for example a later-page cursor
// replayed by a key holder) is detected as a session mismatch and the
// traversal restarts from the head. A CURSOR_INVALID from A04 also restarts
// from the head. The session file is a local sidecar under the caller's
// control: a caller who can edit both the store and the session file is
// outside this protection (the store key holder is fully trusted by A04).

const std = @import("std");
const abi = @import("object_abi.zig");

const Allocator = std.mem.Allocator;

var g_io: std.Io = undefined;
var g_alloc: Allocator = undefined;

const RESP_FORMAT = "holo.object-action.v1";
const DER_FORMAT = "holo.derivation.v1";
const DER_PREFIX = "der-";
const DER_MAX_SEQ: usize = 10000;
const DER_TRAILING_GAPS: usize = 32;
const MAX_FILE_BYTES: usize = 64 * 1024 * 1024;

const DEFAULT_REPO: [:0]const u8 = "repo-src";
const DEFAULT_SNAPSHOT: [:0]const u8 = "snap-0003";
const DEFAULT_SRC_REPO: [:0]const u8 = "repo-src";
const DEFAULT_SRC_SNAPSHOT: [:0]const u8 = "snap-0003";
const DEFAULT_SRC_UNIT: [:0]const u8 = "unit-docs";
const DEFAULT_SRC_GENERATION: [:0]const u8 = "gen-0003";

const OBJECT_USAGE =
    \\Holotheca object commands (A05: region image, composition, import, single plugin call)
    \\  holotheca object registry-init <registry-dir>
    \\  holotheca object add-repo <registry-dir> --repo <id> [--kind local|external] [--status mounted|offline|unmounted]
    \\  holotheca object add-snapshot <registry-dir> --repo <repo> --snapshot <id> [--unit <unit>@<gen>]... [--retention <variant>]
    \\  holotheca object register-file <registry-dir> --repo <repo> --snapshot <snap> --object <id> --kind <kind>
    \\        --role note|text-file|page-image|region-image|enhanced-image --file <path> [--width <n> --height <n>]
    \\        [--note-file <path>]
    \\        [--unit <unit> --generation <gen>] [--missing] [--space <name>] [--precision block] [--page <n> --doc <d> --region <r>]
    \\        Note: --note-file attaches an extra `note` facet verbatim (for half-state
    \\        and forged-record tests); the note is NOT validated on registration.
    \\  holotheca object map-register <registry-dir> --table <region-table.json> --unit-root <gen-dir> --snapshot <snap>
    \\        [--repo-kind local|external] [--repo-status mounted|offline|unmounted]
    \\        (repo_kind defaults to the table's JSON `repo_kind`; external defaults to offline)
    \\  holotheca object locate --table <region-table.json> --unit-root <gen-dir> [--registry <dir> --registry-snapshot <snap>]
    \\        --unit <unit> --generation <gen> [--snapshot <snap>] --page <n> --line-offset <n> --match-offset <n> --match-len <n>
    \\        [--needle <text> | --needle-hex <hex>] [--region <id>] [--precision block|line|word|char]
    \\        [--want mapping|region-image|page-image] [--crop-out <file>] [--page-out <file>]
    \\  holotheca object import-image <registry-dir> --comp-store <store-dir> [--repo <repo>] [--snapshot <snap>]
    \\        --file <enhanced.rgb> --width <n> --height <n> --src-crop <crop.rgb> [--src-crop-sha256 <hex>]
    \\        --src-table <region-table.json> --src-unit-root <gen-dir>
    \\        [--src-repo <repo> --src-snapshot <snap> --src-unit <unit> --src-generation <gen>
    \\         --src-region <id> --src-page <n> --src-line-offset <n> --src-match-offset <n> --src-match-len <n>
    \\         --src-text-sha256 <hex> --src-table-sha256 <hex>]
    \\        [--src-needle <text> | --src-needle-hex <hex>]
    \\        [--source-label <text>] [--recorded-at <text>] [--actor <text>] [--operation-name <text>]
    \\        [--derivation-id <der-NNNN>] [--params <json-object|json-file>] [--model-name <n> --model-version <v>]
    \\  holotheca object call-plugin <registry-dir> --comp-store <store-dir> [--repo <repo>] [--snapshot <snap>]
    \\        --plugin <dll> --require <capability> --op <op-name> --src-crop <crop.rgb> --width <n> --height <n>
    \\        --src-table <region-table.json> --src-unit-root <gen-dir>
    \\        [--src-crop-sha256 <hex>] [--src-repo ... --src-snapshot ... --src-unit ... --src-generation ...
    \\         --src-region ... --src-page ... --src-line-offset ... --src-match-offset ... --src-match-len ...
    \\         --src-text-sha256 ... --src-table-sha256 ...]
    \\        [--src-needle <text> | --src-needle-hex <hex>]
    \\        [--recorded-at <text>] [--actor <text>] [--operation-name <text>] [--derivation-id <der-NNNN>]
    \\        [--params <json-object|json-file>] [--model-name <n> --model-version <v>]
    \\  holotheca object show <registry-dir> [--comp-store <store-dir>] --repo <repo> --snapshot <snap> --object <id> [--facet <role>]
    \\        [--rect <x,y,w,h> [--precision block]] [--check <sha256>] [--out <file>]
    \\        (an enhanced-image read requires --comp-store to verify the derivation record
    \\         and its derived_from edges; incomplete state is 60 INCOMPLETE_DERIVATION_RECORD)
    \\  holotheca object provenance <registry-dir> --comp-store <store-dir> --repo <repo> --snapshot <snap>
    \\        --object <derivation-id> [--out-record <file>]
    \\  holotheca object ops <registry-dir> --comp-store <store-dir> --repo <repo> --snapshot <snap>
    \\  holotheca object stats <registry-dir> [--comp-store <store-dir>] [--repo <repo>] [--snapshot <snap>]
    \\  holotheca object comp-init <store-dir>
    \\  holotheca object comp-put <store-dir> <composition.json>
    \\  holotheca object dep-put <store-dir> <dependency.json>
    \\  holotheca object compose <store-dir> --registry <registry-dir> --comp <composition-id>
    \\  holotheca object traverse <store-dir> --registry <registry-dir> --comp <composition-id>
    \\        [--max-depth <n>] [--max-nodes <n>] [--page-nodes <n>] [--page-bytes <n>]
    \\        [--cursor <token>] [--session <file>] [--restart]
    \\  holotheca object help
    \\
    \\Derivation records (K1 section 8): format "holo.derivation.v1", id, output{object,facet,
    \\content_sha256,width,height}, inputs[{ref,content_sha256}], operation{kind,name,model,
    \\params}, actor, recorded_at, provenance_edge, provenance_edges, registration_path.
    \\Output objects and derivation ids share the der-NNNN namespace; only complete records
    \\count in the ledger. K1 codes: 60 INCOMPLETE_DERIVATION_RECORD, 61 DERIVATION_CONFLICT,
    \\62 AUTO_TRIGGER_FORBIDDEN, 63 ORCHESTRATION_FORBIDDEN, 64 PLUGIN_NOT_INSTALLED.
    \\
;

// ===========================================================================
// Small utilities
// ===========================================================================

fn emitRaw(text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(g_io, text) catch return;
}

fn emitResponse(text: []const u8) void {
    emitRaw(text);
    emitRaw("\n");
}

fn eptr(buf: *[1024]u8) [*]u8 {
    return @ptrCast(buf);
}

fn cstr(ptr: ?[*:0]const u8) []const u8 {
    if (ptr) |value| return std.mem.span(value);
    return "";
}

fn cs(arr: anytype) []const u8 {
    return std.mem.sliceTo(arr, 0);
}

fn bytesOf(ptr: ?[*]u8, len: usize) []const u8 {
    if (ptr) |p| {
        if (len > 0) return p[0..len];
    }
    return "";
}

fn allocZ(alloc: Allocator, text: []const u8) ?[:0]u8 {
    const buffer = alloc.allocSentinel(u8, text.len, 0) catch return null;
    @memcpy(buffer[0..text.len], text);
    return buffer;
}

fn joinZ(alloc: Allocator, a: []const u8, b: []const u8) ?[:0]u8 {
    const buffer = alloc.allocSentinel(u8, a.len + b.len, 0) catch return null;
    @memcpy(buffer[0..a.len], a);
    @memcpy(buffer[a.len..], b);
    return buffer;
}

fn oom() bool {
    std.debug.print("object: out of memory\n", .{});
    return false;
}

fn argError(comptime format: []const u8, values: anytype) bool {
    std.debug.print("object: " ++ format ++ "\n", values);
    return false;
}

fn apiFail(what: []const u8, code: c_int, name: []const u8, err: *const [1024]u8) void {
    std.debug.print("object {s} failed ({d} {s}): {s}\n", .{ what, code, name, std.mem.sliceTo(err, 0) });
}

fn sha256Hex(data: []const u8) [64]u8 {
    var out: [64]u8 = undefined;
    abi.holo_sha256_hex(data.ptr, data.len, &out);
    return out;
}

fn hexVal(c: u8) ?u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}

fn hexDecodeZ(alloc: Allocator, text: []const u8) ?[:0]u8 {
    if (text.len % 2 != 0) return null;
    const out = alloc.allocSentinel(u8, text.len / 2, 0) catch return null;
    var i: usize = 0;
    while (i < out.len) : (i += 1) {
        const hi = hexVal(text[i * 2]) orelse return null;
        const lo = hexVal(text[i * 2 + 1]) orelse return null;
        out[i] = (hi << 4) | lo;
    }
    return out;
}

fn readFileAlloc(alloc: Allocator, path: [:0]const u8, limit: usize) ?[]u8 {
    const handle = abi.holo_fopen(path.ptr, "rb") orelse return null;
    defer _ = abi.fclose(handle);
    if (abi.fseek(handle, 0, abi.SEEK_END) != 0) return null;
    const size = abi.ftell(handle);
    if (size < 0) return null;
    const usize_size: usize = @intCast(size);
    if (usize_size > limit) return null;
    if (abi.fseek(handle, 0, abi.SEEK_SET) != 0) return null;
    const buffer = alloc.alloc(u8, usize_size) catch return null;
    if (usize_size > 0) {
        const got = abi.fread(buffer.ptr, 1, buffer.len, handle);
        if (got != buffer.len) return null;
    }
    return buffer;
}

fn writeFileAll(path: [:0]const u8, data: []const u8) bool {
    const handle = abi.holo_fopen(path.ptr, "wb") orelse return false;
    defer _ = abi.fclose(handle);
    if (data.len > 0) {
        const put = abi.fwrite(data.ptr, 1, data.len, handle);
        if (put != data.len) return false;
    }
    return true;
}

fn writeFileAtomic(alloc: Allocator, path: [:0]const u8, data: []const u8) bool {
    const tmp = joinZ(alloc, path, ".tmp") orelse return false;
    if (!writeFileAll(tmp, data)) {
        _ = abi.holo_remove(tmp.ptr);
        return false;
    }
    var err: [1024]u8 = undefined;
    err[0] = 0;
    const rc = abi.holo_file_replace_atomic(tmp.ptr, path.ptr, eptr(&err), err.len);
    if (rc != 0) {
        _ = abi.holo_remove(tmp.ptr);
        std.debug.print("object: atomic replace {s} failed: {s}\n", .{ path, std.mem.sliceTo(&err, 0) });
        return false;
    }
    return true;
}

// A02 permits an unreferenced (orphan) blob to remain in blobs.chunk when a
// commit fails between the chunk write and the manifest replacement. A05's
// acceptance is stricter ("no half record, no orphan, registry bytes
// identical"), so the single registration call is wrapped in a best-effort
// snapshot/restore of the two registry files that A02 may have touched. Only
// files whose bytes actually changed are restored, so a read-only target that
// A02 refused to replace is never rewritten.
fn rollbackRegistryFile(path: [:0]const u8, original: ?[]const u8) bool {
    if (original) |before| {
        const current = readFileAlloc(g_alloc, path, MAX_FILE_BYTES) orelse return writeFileAtomic(g_alloc, path, before);
        if (std.mem.eql(u8, current, before)) return true;
        return writeFileAtomic(g_alloc, path, before);
    }
    if (abi.holo_path_state(path.ptr) == 1) {
        _ = abi.holo_remove(path.ptr);
    }
    return true;
}

fn isFlag(arg: []const u8) bool {
    return arg.len >= 2 and arg[0] == '-';
}

fn isOneOf(value: []const u8, options: []const []const u8) bool {
    for (options) |option| {
        if (std.mem.eql(u8, value, option)) return true;
    }
    return false;
}

fn takeValue(args: []const [:0]const u8, index: *usize, flag: []const u8) ?[:0]const u8 {
    if (index.* + 1 >= args.len) {
        std.debug.print("object: {s} needs a value\n", .{flag});
        return null;
    }
    index.* += 1;
    return args[index.*];
}

// ===========================================================================
// JSON output helpers
// ===========================================================================

fn appendJsonString(list: *std.ArrayList(u8), allocator: Allocator, text: []const u8) void {
    list.append(allocator, '"') catch return;
    for (text) |byte| {
        switch (byte) {
            '"' => list.appendSlice(allocator, "\\\"") catch return,
            '\\' => list.appendSlice(allocator, "\\\\") catch return,
            '\n' => list.appendSlice(allocator, "\\n") catch return,
            '\r' => list.appendSlice(allocator, "\\r") catch return,
            '\t' => list.appendSlice(allocator, "\\t") catch return,
            0x08 => list.appendSlice(allocator, "\\b") catch return,
            0x0c => list.appendSlice(allocator, "\\f") catch return,
            else => {
                if (byte < 0x20) {
                    const hex = "0123456789abcdef";
                    var esc = [6]u8{ '\\', 'u', '0', '0', '0', '0' };
                    esc[4] = hex[(byte >> 4) & 0x0f];
                    esc[5] = hex[byte & 0x0f];
                    list.appendSlice(allocator, &esc) catch return;
                } else {
                    list.append(allocator, byte) catch return;
                }
            },
        }
    }
    list.append(allocator, '"') catch return;
}

const Json = struct {
    buf: std.ArrayList(u8) = .empty,
    alloc: Allocator,

    fn init(alloc: Allocator) Json {
        return .{ .alloc = alloc };
    }

    fn raw(self: *Json, text: []const u8) void {
        self.buf.appendSlice(self.alloc, text) catch {};
    }

    fn string(self: *Json, text: []const u8) void {
        appendJsonString(&self.buf, self.alloc, text);
    }

    fn cstr(self: *Json, ptr: ?[*:0]const u8) void {
        if (ptr) |p| self.string(std.mem.span(p)) else self.raw("null");
    }

    fn int(self: *Json, value: anytype) void {
        var buffer: [48]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "{d}", .{value}) catch return;
        self.raw(text);
    }

    fn boolean(self: *Json, value: bool) void {
        self.raw(if (value) "true" else "false");
    }
};

const Fields = struct {
    j: *Json,
    first: bool = true,

    fn key(self: *Fields, name: []const u8) void {
        if (!self.first) self.j.raw(",");
        self.first = false;
        self.j.string(name);
        self.j.raw(":");
    }

    fn str(self: *Fields, name: []const u8, value: []const u8) void {
        self.key(name);
        self.j.string(value);
    }

    fn raw(self: *Fields, name: []const u8, value: []const u8) void {
        self.key(name);
        self.j.raw(value);
    }

    fn int(self: *Fields, name: []const u8, value: anytype) void {
        self.key(name);
        self.j.int(value);
    }

    fn boolean(self: *Fields, name: []const u8, value: bool) void {
        self.key(name);
        self.j.boolean(value);
    }

    fn cstr(self: *Fields, name: []const u8, value: ?[*:0]const u8) void {
        self.key(name);
        self.j.cstr(value);
    }
};

fn extractJsonString(record: []const u8, key_prefix: []const u8) []const u8 {
    const at = std.mem.indexOf(u8, record, key_prefix) orelse return "";
    const start = at + key_prefix.len;
    var i = start;
    while (i < record.len) : (i += 1) {
        if (record[i] == '\\') {
            i += 1;
            continue;
        }
        if (record[i] == '"') return record[start..i];
    }
    return "";
}

fn roleMedia(role: []const u8) []const u8 {
    if (std.mem.eql(u8, role, "ocr-text") or std.mem.eql(u8, role, "text-file") or std.mem.eql(u8, role, "note")) {
        return "text/plain; charset=utf-8";
    }
    return "image/rgb888";
}

fn regionImageStateName(state: c_int) []const u8 {
    return switch (state) {
        1 => "available",
        2 => "unavailable",
        else => "not_requested",
    };
}

// Reads `repo_kind` from the region table JSON as data (never as a raw byte
// substring): a pretty-printed, reordered or nested-whitespace table must
// still classify external repos as offline.  Returns null when the table has
// no valid string repo_kind; a non-local/non-external value is left to the
// caller to reject.
fn tableRepoKind(table_bytes: []const u8) ?[:0]const u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, g_alloc, table_bytes, .{}) catch return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const value = parsed.value.object.get("repo_kind") orelse return null;
    if (value != .string) return null;
    return allocZ(g_alloc, value.string);
}

// ===========================================================================
// Reference / operation helpers
// ===========================================================================

fn buildRefZ(
    alloc: Allocator,
    repo: []const u8,
    object: []const u8,
    snapshot: []const u8,
    role: ?[]const u8,
    selector_json: ?[]const u8,
    check_sha256: ?[]const u8,
) ?[:0]u8 {
    // K1 section 2.3 canonical encoding: keys sorted by code point, no
    // whitespace.  Top-level order: check, facet, format, object, repo,
    // selector, version; version order: id, kind.
    var j = Json.init(alloc);
    j.raw("{");
    if (check_sha256) |value| {
        j.raw("\"check\":{\"content_sha256\":");
        j.string(value);
        j.raw("},");
    }
    if (role) |value| {
        j.raw("\"facet\":{\"role\":");
        j.string(value);
        j.raw("},");
    }
    j.raw("\"format\":\"holo.object-ref.v1\",\"object\":");
    j.string(object);
    j.raw(",\"repo\":");
    j.string(repo);
    if (selector_json) |value| {
        j.raw(",\"selector\":");
        j.raw(value);
    }
    j.raw(",\"version\":{\"id\":");
    j.string(snapshot);
    j.raw(",\"kind\":\"snapshot\"}}");
    return allocZ(alloc, j.buf.items);
}

fn resolveRef(
    reg: *abi.HoloObjRefRegistry,
    repo: []const u8,
    object: []const u8,
    snapshot: []const u8,
    role: ?[]const u8,
    selector_json: ?[]const u8,
    check_sha256: ?[]const u8,
    res: *abi.HoloObjRefResult,
    err: *[1024]u8,
) c_int {
    res.* = std.mem.zeroes(abi.HoloObjRefResult);
    err[0] = 0;
    const ref = buildRefZ(g_alloc, repo, object, snapshot, role, selector_json, check_sha256) orelse return 106;
    return abi.holo_objref_resolve(reg, ref.ptr, res, eptr(err), err.len);
}

fn derIdFor(seq: usize) ?[:0]u8 {
    var buffer: [40]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "der-{d:0>4}", .{seq}) catch return null;
    return allocZ(g_alloc, text);
}

fn provEdgeIdFor(alloc: Allocator, der_id: []const u8, index: usize) ?[:0]u8 {
    var buffer: [192]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "prov-{s}-{d}", .{ der_id, index }) catch return null;
    return allocZ(alloc, text);
}

fn isDerId(text: []const u8) bool {
    if (!std.mem.startsWith(u8, text, DER_PREFIX)) return false;
    const rest = text[DER_PREFIX.len..];
    if (rest.len < 4 or rest.len > 16) return false;
    for (rest) |c| {
        if (c < '0' or c > '9') return false;
    }
    return true;
}

// ===========================================================================
// K1 section 8 derivation records (holo.derivation.v1)
// ===========================================================================

const DerivationStatus = enum { ok, not_record, incomplete, auto_trigger, orchestration, conflict };

const DerivationCheck = struct {
    status: DerivationStatus = .not_record,
    code: c_int = 0,
    detail: []const u8 = "",
    derivation_id: []const u8 = "",
    operation_kind: []const u8 = "",
    operation_name: []const u8 = "",
    output_sha256: []const u8 = "",
    actor: []const u8 = "",
    recorded_at: []const u8 = "",
    input_count: usize = 0,
    edge_count: usize = 0,
    edges_verified: bool = false,
    record: []const u8 = "",
    input_refs: [8][]const u8 = .{ "", "", "", "", "", "", "", "" },
    input_shas: [8][]const u8 = .{ "", "", "", "", "", "", "", "" },
    edge_ids: [8][]const u8 = .{ "", "", "", "", "", "", "", "" },
};

fn mkCheck(status: DerivationStatus, code: c_int, detail: []const u8) DerivationCheck {
    return .{ .status = status, .code = code, .detail = detail };
}

fn incompleteCheck(detail: []const u8) DerivationCheck {
    return mkCheck(.incomplete, 60, detail);
}

fn jsonStrField(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = obj.get(key) orelse return null;
    if (value != .string) return null;
    return value.string;
}

fn jsonIntField(obj: std.json.ObjectMap, key: []const u8) ?i64 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .integer => |i| i,
        else => null,
    };
}

fn isLowerHex64(text: []const u8) bool {
    if (text.len != 64) return false;
    for (text) |c| {
        const ok = (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f');
        if (!ok) return false;
    }
    return true;
}

fn isPlainIdent(text: []const u8, max: usize) bool {
    if (text.len == 0 or text.len > max) return false;
    const first = text[0];
    const first_ok = (first >= 'A' and first <= 'Z') or (first >= 'a' and first <= 'z') or (first >= '0' and first <= '9');
    if (!first_ok) return false;
    for (text[1..]) |c| {
        const ok = (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '.' or c == '_' or c == '-';
        if (!ok) return false;
    }
    return true;
}

fn keysAllowed(obj: std.json.ObjectMap, allowed: []const []const u8) ?[]const u8 {
    var it = obj.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        var found = false;
        for (allowed) |candidate| {
            if (std.mem.eql(u8, candidate, key)) {
                found = true;
                break;
            }
        }
        if (!found) return key;
    }
    return null;
}

const ForbiddenKind = enum { none, auto, orchestration };

fn forbiddenKey(key: []const u8) ForbiddenKind {
    const auto_keys = [_][]const u8{ "trigger", "on_open", "auto", "automatic", "auto_trigger", "schedule" };
    for (auto_keys) |k| {
        if (std.mem.eql(u8, k, key)) return .auto;
    }
    const orchestration_keys = [_][]const u8{ "pipeline", "steps", "workflow", "orchestration" };
    for (orchestration_keys) |k| {
        if (std.mem.eql(u8, k, key)) return .orchestration;
    }
    return .none;
}

fn scanForbidden(value: std.json.Value) ForbiddenKind {
    switch (value) {
        .object => |obj| {
            var it = obj.iterator();
            while (it.next()) |entry| {
                const kind = forbiddenKey(entry.key_ptr.*);
                if (kind != .none) return kind;
                const inner = scanForbidden(entry.value_ptr.*);
                if (inner != .none) return inner;
            }
        },
        .array => |arr| {
            for (arr.items) |item| {
                const inner = scanForbidden(item);
                if (inner != .none) return inner;
            }
        },
        else => {},
    }
    return .none;
}

fn appendCanonicalValue(out: *std.ArrayList(u8), alloc: Allocator, value: std.json.Value) void {
    switch (value) {
        .null => out.appendSlice(alloc, "null") catch {},
        .bool => |b| out.appendSlice(alloc, if (b) "true" else "false") catch {},
        .integer => |i| {
            var buffer: [48]u8 = undefined;
            const text = std.fmt.bufPrint(&buffer, "{d}", .{i}) catch return;
            out.appendSlice(alloc, text) catch {};
        },
        .float => |f| {
            var buffer: [64]u8 = undefined;
            const text = std.fmt.bufPrint(&buffer, "{d}", .{f}) catch return;
            out.appendSlice(alloc, text) catch {};
        },
        .number_string => |s| out.appendSlice(alloc, s) catch {},
        .string => |s| appendJsonString(out, alloc, s),
        .array => |arr| {
            out.append(alloc, '[') catch return;
            for (arr.items, 0..) |item, i| {
                if (i > 0) out.append(alloc, ',') catch return;
                appendCanonicalValue(out, alloc, item);
            }
            out.append(alloc, ']') catch return;
        },
        .object => |obj| {
            var keys: std.ArrayList([]const u8) = .empty;
            var it = obj.iterator();
            while (it.next()) |entry| keys.append(alloc, entry.key_ptr.*) catch return;
            std.mem.sort([]const u8, keys.items, {}, struct {
                fn lt(_: void, a: []const u8, b: []const u8) bool {
                    return std.mem.lessThan(u8, a, b);
                }
            }.lt);
            out.append(alloc, '{') catch return;
            for (keys.items, 0..) |key, i| {
                if (i > 0) out.append(alloc, ',') catch return;
                appendJsonString(out, alloc, key);
                out.append(alloc, ':') catch return;
                appendCanonicalValue(out, alloc, obj.get(key).?);
            }
            out.append(alloc, '}') catch return;
        },
    }
}

fn canonicalValueZ(alloc: Allocator, value: std.json.Value) ?[:0]u8 {
    var out: std.ArrayList(u8) = .empty;
    appendCanonicalValue(&out, alloc, value);
    return allocZ(alloc, out.items);
}

const DerivationEntry = struct {
    object: []const u8,
    check: DerivationCheck,
};

const SkippedEntry = struct {
    object: []const u8,
    reason: []const u8,
};

const DerivationScan = struct {
    ok: bool = true,
    error_code: c_int = 0,
    entries: std.ArrayList(DerivationEntry) = .empty,
    problems: std.ArrayList(DerivationEntry) = .empty,
    skipped: std.ArrayList(SkippedEntry) = .empty,
    next_id: ?[:0]u8 = null,
    next_seq: usize = 0,
    highest: usize = 0,
};

fn scanCount(scan: *const DerivationScan, kind: []const u8) usize {
    var count: usize = 0;
    for (scan.entries.items) |entry| {
        if (std.mem.eql(u8, entry.check.operation_kind, kind)) count += 1;
    }
    return count;
}

fn emitScanError(what: []const u8, scan: *const DerivationScan) bool {
    const name = std.mem.span(abi.holo_objref_error_name(scan.error_code));
    std.debug.print("object {s}: derivation ledger probe failed ({d} {s})\n", .{ what, scan.error_code, name });
    return false;
}

fn resolveRefJson(
    reg: *abi.HoloObjRefRegistry,
    ref_z: [:0]const u8,
    res: *abi.HoloObjRefResult,
    err: *[1024]u8,
) c_int {
    res.* = std.mem.zeroes(abi.HoloObjRefResult);
    err[0] = 0;
    return abi.holo_objref_resolve(reg, ref_z.ptr, res, eptr(err), err.len);
}

fn refExistsName(name: []const u8) bool {
    return std.mem.eql(u8, name, "OBJECT_NOT_FOUND") or
        std.mem.eql(u8, name, "OBJECT_NOT_IN_VERSION") or
        std.mem.eql(u8, name, "FACET_NOT_FOUND");
}

fn inputRefParts(ref_obj: std.json.ObjectMap, out_repo: *[]const u8, out_object: *[]const u8, out_facet: *[]const u8, out_snapshot: *[]const u8, has_snapshot: *bool) bool {
    out_repo.* = jsonStrField(ref_obj, "repo") orelse return false;
    out_object.* = jsonStrField(ref_obj, "object") orelse return false;
    out_facet.* = "";
    if (ref_obj.get("facet")) |facet_value| {
        if (facet_value != .object) return false;
        out_facet.* = jsonStrField(facet_value.object, "role") orelse "";
    }
    out_snapshot.* = "";
    has_snapshot.* = false;
    const version = ref_obj.get("version") orelse return false;
    if (version != .object) return false;
    const kind = jsonStrField(version.object, "kind") orelse return false;
    if (std.mem.eql(u8, kind, "snapshot")) {
        out_snapshot.* = jsonStrField(version.object, "id") orelse return false;
        has_snapshot.* = true;
    }
    return true;
}

// Validates one note facet as a complete holo.derivation.v1 record for
// `object_id`.  Checks: canonical field set + forbidden fields, output
// object/facet/digest/dimensions against A02, every input ref resolves to its
// declared content digest, and (when require_edges) the A04 store holds exactly
// the expected derived_from edges.  No writes and no repair.
fn validateDerivation(
    reg: *abi.HoloObjRefRegistry,
    store: ?*abi.HoloCompositionStore,
    repo: []const u8,
    snapshot: []const u8,
    object_id: []const u8,
    record_bytes: []const u8,
    require_edges: bool,
) DerivationCheck {
    const rec_dup = g_alloc.dupe(u8, record_bytes) catch return incompleteCheck("out of memory reading derivation record");
    const parsed = std.json.parseFromSlice(std.json.Value, g_alloc, rec_dup, .{}) catch {
        // A truncated / non-JSON note that claims to be a derivation record is
        // an incomplete derivation, not an unrelated note.  A prefix match on
        // the literal format string is only used to distinguish the two; the
        // actual fields are still parsed and validated below.
        if (std.mem.startsWith(u8, record_bytes, "{\"format\":\"holo.derivation") or
            std.mem.indexOf(u8, record_bytes, "holo.derivation.v1") != null)
        {
            return incompleteCheck("derivation record is not valid JSON");
        }
        return mkCheck(.not_record, 0, "note facet is not a holo.derivation.v1 derivation record");
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        return mkCheck(.not_record, 0, "note facet is not a holo.derivation.v1 derivation record");
    }
    const root = parsed.value.object;
    const fmt_value = root.get("format");
    const fmt: []const u8 = if (fmt_value) |v| switch (v) {
        .string => |s| s,
        else => "",
    } else "";
    const derivation_ish = std.mem.startsWith(u8, fmt, "holo.derivation") or
        (root.get("id") != null and (root.get("output") != null or root.get("inputs") != null or root.get("operation") != null));
    if (!derivation_ish) {
        return mkCheck(.not_record, 0, "note facet is not a holo.derivation.v1 derivation record");
    }
    // K1 section 8.2: automatic-trigger / orchestration fields are forbidden
    // anywhere in a derivation request or record.
    switch (scanForbidden(parsed.value)) {
        .auto => return mkCheck(.auto_trigger, 62, "auto-trigger field in derivation record (K1 section 8.2)"),
        .orchestration => return mkCheck(.orchestration, 63, "orchestration field in derivation record (K1 section 8.2)"),
        .none => {},
    }
    if (!std.mem.eql(u8, fmt, DER_FORMAT)) {
        if (fmt.len > 0) {
            const detail = std.fmt.allocPrint(g_alloc, "unsupported derivation format '{s}' (expected {s})", .{ fmt, DER_FORMAT }) catch "unsupported derivation format";
            return incompleteCheck(detail);
        }
        return incompleteCheck("derivation record is missing format");
    }
    const top_allowed = [_][]const u8{ "format", "id", "output", "inputs", "operation", "actor", "recorded_at", "registration_path", "provenance_edge", "provenance_edges" };
    if (keysAllowed(root, &top_allowed)) |bad| {
        const detail = std.fmt.allocPrint(g_alloc, "derivation record has unknown field '{s}'", .{bad}) catch "unknown derivation field";
        return incompleteCheck(detail);
    }
    const id = jsonStrField(root, "id") orelse return incompleteCheck("derivation record is missing string id");
    if (!isPlainIdent(id, 128)) return incompleteCheck("derivation id is not a valid object id");
    const actor = jsonStrField(root, "actor") orelse return incompleteCheck("derivation record is missing string actor");
    if (actor.len == 0) return incompleteCheck("derivation record actor is empty");
    const recorded_at = jsonStrField(root, "recorded_at") orelse return incompleteCheck("derivation record is missing string recorded_at");
    if (recorded_at.len == 0) return incompleteCheck("derivation record recorded_at is empty");
    const provenance_edge = jsonStrField(root, "provenance_edge") orelse return incompleteCheck("derivation record is missing string provenance_edge");
    if (provenance_edge.len == 0) return incompleteCheck("derivation record provenance_edge is empty");
    if (root.get("registration_path")) |rp| {
        if (rp != .string or rp.string.len == 0) return incompleteCheck("derivation registration_path must be a non-empty string");
    }

    const output_value = root.get("output") orelse return incompleteCheck("derivation record is missing output");
    if (output_value != .object) return incompleteCheck("derivation output must be an object");
    const output = output_value.object;
    const output_allowed = [_][]const u8{ "object", "facet", "content_sha256", "width", "height", "source" };
    if (keysAllowed(output, &output_allowed)) |bad| {
        const detail = std.fmt.allocPrint(g_alloc, "derivation output has unknown field '{s}'", .{bad}) catch "unknown derivation output field";
        return incompleteCheck(detail);
    }
    const out_object = jsonStrField(output, "object") orelse return incompleteCheck("derivation output is missing string object");
    const out_facet = jsonStrField(output, "facet") orelse return incompleteCheck("derivation output is missing string facet");
    const out_sha = jsonStrField(output, "content_sha256") orelse return incompleteCheck("derivation output is missing content_sha256");
    if (!isLowerHex64(out_sha)) return incompleteCheck("derivation output content_sha256 is not 64 lowercase hex");
    const out_w = jsonIntField(output, "width") orelse return incompleteCheck("derivation output is missing integer width");
    const out_h = jsonIntField(output, "height") orelse return incompleteCheck("derivation output is missing integer height");
    if (out_w <= 0 or out_h <= 0) return incompleteCheck("derivation output width/height must be > 0");
    if (!std.mem.eql(u8, out_object, object_id)) {
        const detail = std.fmt.allocPrint(g_alloc, "derivation output.object '{s}' does not name this object '{s}'", .{ out_object, object_id }) catch "derivation output object mismatch";
        return incompleteCheck(detail);
    }
    if (!std.mem.eql(u8, out_facet, "enhanced-image")) return incompleteCheck("derivation output.facet is not enhanced-image");

    const inputs_value = root.get("inputs") orelse return incompleteCheck("derivation record is missing inputs");
    if (inputs_value != .array) return incompleteCheck("derivation inputs must be an array");
    const inputs = inputs_value.array.items;
    if (inputs.len == 0) return incompleteCheck("derivation inputs must contain at least one input");
    if (inputs.len > 8) return incompleteCheck("derivation inputs exceed the supported limit (8)");

    const operation_value = root.get("operation") orelse return incompleteCheck("derivation record is missing operation");
    if (operation_value != .object) return incompleteCheck("derivation operation must be an object");
    const operation = operation_value.object;
    const op_allowed = [_][]const u8{ "kind", "name", "model", "params" };
    if (keysAllowed(operation, &op_allowed)) |bad| {
        const detail = std.fmt.allocPrint(g_alloc, "derivation operation has unknown field '{s}'", .{bad}) catch "unknown derivation operation field";
        return incompleteCheck(detail);
    }
    const op_kind = jsonStrField(operation, "kind") orelse return incompleteCheck("derivation operation is missing string kind");
    if (!std.mem.eql(u8, op_kind, "external_import") and !std.mem.eql(u8, op_kind, "plugin_single_call")) {
        const detail = std.fmt.allocPrint(g_alloc, "derivation operation.kind '{s}' is not external_import or plugin_single_call", .{op_kind}) catch "bad operation kind";
        return incompleteCheck(detail);
    }
    const op_name = jsonStrField(operation, "name") orelse return incompleteCheck("derivation operation is missing string name");
    if (op_name.len == 0) return incompleteCheck("derivation operation.name is empty");
    const model_value = operation.get("model") orelse return incompleteCheck("derivation operation is missing model (use null when there is no model)");
    if (model_value != .null and model_value != .string) return incompleteCheck("derivation operation.model must be a string or null");
    const params_value = operation.get("params") orelse return incompleteCheck("derivation operation is missing params");
    if (params_value != .object) return incompleteCheck("derivation operation.params must be the original params object");

    // Resolve the output object/facet and compare it with the record.
    var ores: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = resolveRef(reg, repo, object_id, snapshot, "enhanced-image", null, null, &ores, &err);
    if (rc != 0 or ores.outcome != 0) {
        const code: c_int = if (rc != 0) rc else ores.err_code;
        const detail = std.fmt.allocPrint(g_alloc, "derivation output object/facet is not readable ({d} {s})", .{ code, std.mem.span(abi.holo_objref_error_name(code)) }) catch "derivation output object/facet is not readable";
        abi.holo_objref_result_clear(&ores);
        return incompleteCheck(detail);
    }
    if (!std.mem.eql(u8, cs(&ores.content_sha256), out_sha) or !std.mem.eql(u8, cs(&ores.selected_sha256), out_sha)) {
        abi.holo_objref_result_clear(&ores);
        return incompleteCheck("derivation output digest does not match the live output bytes");
    }
    if (ores.image_width != out_w or ores.image_height != out_h) {
        abi.holo_objref_result_clear(&ores);
        return incompleteCheck("derivation output width/height do not match the live image facet");
    }
    abi.holo_objref_result_clear(&ores);

    var check = DerivationCheck{
        .status = .ok,
        .code = 0,
        .derivation_id = g_alloc.dupe(u8, id) catch "",
        .operation_kind = g_alloc.dupe(u8, op_kind) catch "",
        .operation_name = g_alloc.dupe(u8, op_name) catch "",
        .output_sha256 = g_alloc.dupe(u8, out_sha) catch "",
        .actor = g_alloc.dupe(u8, actor) catch "",
        .recorded_at = g_alloc.dupe(u8, recorded_at) catch "",
        .input_count = inputs.len,
        .record = rec_dup,
    };

    // Every input must be a pinned reference that resolves to its declared
    // content digest.  The canonical ref bytes are kept for the source-edge
    // comparison.
    var in_repo: [8][]const u8 = .{ "", "", "", "", "", "", "", "" };
    var in_object: [8][]const u8 = .{ "", "", "", "", "", "", "", "" };
    var in_facet: [8][]const u8 = .{ "", "", "", "", "", "", "", "" };
    var in_snap: [8][]const u8 = .{ "", "", "", "", "", "", "", "" };
    var in_has_snap: [8]bool = .{ false, false, false, false, false, false, false, false };
    var i: usize = 0;
    while (i < inputs.len) : (i += 1) {
        if (inputs[i] != .object) return incompleteCheck("derivation input is not an object");
        const input = inputs[i].object;
        const in_allowed = [_][]const u8{ "ref", "content_sha256" };
        if (keysAllowed(input, &in_allowed)) |bad| {
            const detail = std.fmt.allocPrint(g_alloc, "derivation input has unknown field '{s}'", .{bad}) catch "unknown derivation input field";
            return incompleteCheck(detail);
        }
        const ref_value = input.get("ref") orelse return incompleteCheck("derivation input is missing ref");
        if (ref_value != .object) return incompleteCheck("derivation input ref must be an object");
        const in_sha = jsonStrField(input, "content_sha256") orelse return incompleteCheck("derivation input is missing content_sha256");
        if (!isLowerHex64(in_sha)) return incompleteCheck("derivation input content_sha256 is not 64 lowercase hex");
        if (!inputRefParts(ref_value.object, &in_repo[i], &in_object[i], &in_facet[i], &in_snap[i], &in_has_snap[i])) {
            return incompleteCheck("derivation input ref is missing repo/object/version");
        }
        const ref_z = canonicalValueZ(g_alloc, ref_value) orelse return incompleteCheck("out of memory");
        var ires: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
        err[0] = 0;
        rc = resolveRefJson(reg, ref_z, &ires, &err);
        if (rc != 0 or ires.outcome != 0) {
            const code: c_int = if (rc != 0) rc else ires.err_code;
            const detail = std.fmt.allocPrint(g_alloc, "derivation input {d} does not resolve ({d} {s})", .{ i, code, std.mem.span(abi.holo_objref_error_name(code)) }) catch "derivation input does not resolve";
            abi.holo_objref_result_clear(&ires);
            return incompleteCheck(detail);
        }
        if (!std.mem.eql(u8, cs(&ires.selected_sha256), in_sha)) {
            const detail = std.fmt.allocPrint(g_alloc, "derivation input {d} digest does not match its resolved content", .{i}) catch "derivation input digest mismatch";
            abi.holo_objref_result_clear(&ires);
            return incompleteCheck(detail);
        }
        abi.holo_objref_result_clear(&ires);
        check.input_refs[i] = g_alloc.dupe(u8, ref_z) catch "";
        check.input_shas[i] = g_alloc.dupe(u8, in_sha) catch "";
    }

    // Expected source-edge ids: provenance_edges[] when recorded, otherwise
    // provenance_edge for input 0 and the deterministic prov-<id>-N ids.
    var expected: [8][]const u8 = .{ "", "", "", "", "", "", "", "" };
    const expected_count: usize = inputs.len;
    if (root.get("provenance_edges")) |pe| {
        if (pe != .array) return incompleteCheck("provenance_edges must be an array");
        if (pe.array.items.len != inputs.len) return incompleteCheck("provenance_edges must have one edge per input");
        for (pe.array.items, 0..) |item, k| {
            if (item != .string or item.string.len == 0) return incompleteCheck("provenance_edges entries must be non-empty strings");
            expected[k] = item.string;
        }
        if (!std.mem.eql(u8, expected[0], provenance_edge)) return incompleteCheck("provenance_edge does not match provenance_edges[0]");
    } else {
        expected[0] = provenance_edge;
        var k: usize = 1;
        while (k < inputs.len) : (k += 1) {
            const eid = provEdgeIdFor(g_alloc, id, k + 1) orelse return incompleteCheck("out of memory");
            expected[k] = eid;
        }
    }
    // Edge ids must be unique.
    var a: usize = 0;
    while (a < expected_count) : (a += 1) {
        var b: usize = a + 1;
        while (b < expected_count) : (b += 1) {
            if (std.mem.eql(u8, expected[a], expected[b])) return incompleteCheck("provenance_edges must have distinct edge ids");
        }
    }
    check.edge_count = expected_count;
    var k: usize = 0;
    while (k < expected_count) : (k += 1) {
        check.edge_ids[k] = g_alloc.dupe(u8, expected[k]) catch "";
    }
    check.edges_verified = false;

    if (require_edges) {
        const st = store orelse return incompleteCheck("source-edge verification requires --comp-store");
        const start_ref = buildRefZ(g_alloc, repo, object_id, snapshot, "enhanced-image", null, out_sha) orelse return incompleteCheck("out of memory");
        var trace: abi.HoloCompProvenanceResult = std.mem.zeroes(abi.HoloCompProvenanceResult);
        err[0] = 0;
        const trc = abi.holo_comp_provenance_trace(st, reg, start_ref.ptr, &trace, eptr(&err), err.len);
        if (trc != 0) {
            const detail = std.fmt.allocPrint(g_alloc, "provenance trace failed ({d} {s})", .{ trc, std.mem.span(abi.holo_comp_error_name(trc)) }) catch "provenance trace failed";
            abi.holo_comp_provenance_result_clear(&trace);
            return incompleteCheck(detail);
        }
        var seen: [8]bool = .{ false, false, false, false, false, false, false, false };
        var extras: usize = 0;
        if (trace.edges) |edges| {
            var ei: usize = 0;
            while (ei < trace.edge_count) : (ei += 1) {
                const view = &edges[ei];
                if (!std.mem.eql(u8, cs(&view.operation_ref), id)) continue;
                var matched = false;
                var kk: usize = 0;
                while (kk < expected_count) : (kk += 1) {
                    if (std.mem.eql(u8, cs(&view.edge_id), expected[kk])) {
                        matched = true;
                        if (seen[kk]) {
                            abi.holo_comp_provenance_result_clear(&trace);
                            return incompleteCheck("duplicate source edge id in provenance store");
                        }
                        if (!std.mem.eql(u8, cs(&view.kind), "derived_from") or
                            !std.mem.eql(u8, cs(&view.from_repo), repo) or
                            !std.mem.eql(u8, cs(&view.from_object), object_id) or
                            !std.mem.eql(u8, cs(&view.from_facet), "enhanced-image") or
                            !std.mem.eql(u8, cs(&view.to_repo), in_repo[kk]) or
                            !std.mem.eql(u8, cs(&view.to_object), in_object[kk]) or
                            !std.mem.eql(u8, cs(&view.to_facet), in_facet[kk]) or
                            !std.mem.eql(u8, cs(&view.to_sha256), check.input_shas[kk]) or
                            (in_has_snap[kk] and !std.mem.eql(u8, cs(&view.to_snapshot), in_snap[kk])))
                        {
                            const detail = std.fmt.allocPrint(g_alloc, "source edge {s} does not match derivation input {d}", .{ expected[kk], kk }) catch "source edge mismatch";
                            abi.holo_comp_provenance_result_clear(&trace);
                            return incompleteCheck(detail);
                        }
                        seen[kk] = true;
                        break;
                    }
                }
                if (!matched) extras += 1;
            }
        }
        abi.holo_comp_provenance_result_clear(&trace);
        var kk: usize = 0;
        while (kk < expected_count) : (kk += 1) {
            if (!seen[kk]) {
                const detail = std.fmt.allocPrint(g_alloc, "source edge '{s}' for derivation input {d} is missing from the provenance store", .{ expected[kk], kk }) catch "source edge missing";
                return incompleteCheck(detail);
            }
        }
        if (extras != 0) return incompleteCheck("provenance store has unexpected extra derived_from edges for this derivation id");
        check.edges_verified = true;
    }
    return check;
}

fn probeDerivationScan(
    reg: *abi.HoloObjRefRegistry,
    store: ?*abi.HoloCompositionStore,
    repo: []const u8,
    snapshot: []const u8,
    require_edges: bool,
) DerivationScan {
    var scan = DerivationScan{};
    var seq: usize = 1;
    var highest: usize = 0;
    var trailing: usize = 0;
    var first_free: ?usize = null;
    while (seq <= DER_MAX_SEQ) : (seq += 1) {
        const id = derIdFor(seq) orelse {
            scan.ok = false;
            scan.error_code = 106;
            break;
        };
        var res: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
        var err: [1024]u8 = undefined;
        err[0] = 0;
        const rc = resolveRef(reg, repo, id, snapshot, "note", null, null, &res, &err);
        const note_ok = rc == 0 and res.outcome == 0;
        const code: c_int = if (rc != 0) rc else res.err_code;
        const name = std.mem.span(abi.holo_objref_error_name(code));
        const absent = !note_ok and (std.mem.eql(u8, name, "OBJECT_NOT_FOUND") or std.mem.eql(u8, name, "OBJECT_NOT_IN_VERSION"));
        if (absent) {
            abi.holo_objref_result_clear(&res);
            if (first_free == null) first_free = seq;
            if (seq > highest) {
                trailing += 1;
                if (trailing >= DER_TRAILING_GAPS) break;
            }
            continue;
        }
        if (!note_ok and !std.mem.eql(u8, name, "FACET_NOT_FOUND")) {
            scan.ok = false;
            scan.error_code = code;
            abi.holo_objref_result_clear(&res);
            break;
        }
        if (seq > highest) {
            highest = seq;
            trailing = 0;
        }
        if (note_ok) {
            const record = bytesOf(res.selected, res.selected_len);
            const chk = validateDerivation(reg, store, repo, snapshot, id, record, require_edges);
            abi.holo_objref_result_clear(&res);
            const object_copy = g_alloc.dupe(u8, id) catch "";
            switch (chk.status) {
                .ok => scan.entries.append(g_alloc, .{ .object = object_copy, .check = chk }) catch {
                    scan.ok = false;
                    scan.error_code = 106;
                },
                .not_record => scan.skipped.append(g_alloc, .{ .object = object_copy, .reason = "note facet is not a holo.derivation.v1 record" }) catch {},
                else => scan.problems.append(g_alloc, .{ .object = object_copy, .check = chk }) catch {
                    scan.ok = false;
                    scan.error_code = 106;
                },
            }
        } else {
            // FACET_NOT_FOUND: the object exists but has no note facet.
            abi.holo_objref_result_clear(&res);
            var dres: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
            var derr: [1024]u8 = undefined;
            derr[0] = 0;
            const drc = resolveRef(reg, repo, id, snapshot, null, null, null, &dres, &derr);
            const d_ok = drc == 0 and dres.outcome == 0;
            const is_enh = d_ok and std.mem.eql(u8, cs(&dres.facet), "enhanced-image");
            abi.holo_objref_result_clear(&dres);
            const object_copy = g_alloc.dupe(u8, id) catch "";
            if (is_enh) {
                scan.problems.append(g_alloc, .{
                    .object = object_copy,
                    .check = .{ .status = .incomplete, .code = 60, .detail = "enhanced-image object has no note facet / derivation record", .derivation_id = object_copy },
                }) catch {
                    scan.ok = false;
                    scan.error_code = 106;
                };
            } else {
                scan.skipped.append(g_alloc, .{ .object = object_copy, .reason = "object has no note facet; not a derivation record" }) catch {};
            }
        }
    }
    if (scan.ok) {
        if (first_free) |free| {
            scan.next_seq = free;
            scan.next_id = derIdFor(free);
        } else if (highest < DER_MAX_SEQ) {
            scan.next_seq = highest + 1;
            scan.next_id = derIdFor(highest + 1);
        } else {
            scan.ok = false;
            scan.error_code = 106;
        }
    }
    scan.highest = highest;
    return scan;
}

// ===========================================================================
// Registry setup commands
// ===========================================================================

fn cmdRegistryInit(args: []const [:0]const u8) bool {
    if (args.len != 1 or isFlag(args[0])) return argError("registry-init needs exactly <registry-dir>", .{});
    const dir = args[0];
    const format_path = joinZ(g_alloc, dir, "/FORMAT") orelse return oom();
    const existed = abi.holo_path_state(format_path.ptr) == 1;
    var reg: ?*abi.HoloObjRefRegistry = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    const rc = abi.holo_objref_open(dir.ptr, 1, &reg, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("registry-init", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    abi.holo_objref_close(reg);
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "registry-init");
    f.str("registry", dir);
    f.boolean("created", !existed);
    f.boolean("ok", true);
    j.raw("}");
    emitResponse(j.buf.items);
    return true;
}

fn cmdAddRepo(args: []const [:0]const u8) bool {
    var registry: ?[:0]const u8 = null;
    var repo: ?[:0]const u8 = null;
    var kind: ?[:0]const u8 = null;
    var status: ?[:0]const u8 = null;
    var mounted: ?[:0]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--repo")) {
            repo = takeValue(args, &i, "--repo") orelse return false;
        } else if (std.mem.eql(u8, arg, "--kind")) {
            kind = takeValue(args, &i, "--kind") orelse return false;
        } else if (std.mem.eql(u8, arg, "--status")) {
            status = takeValue(args, &i, "--status") orelse return false;
        } else if (std.mem.eql(u8, arg, "--mounted")) {
            mounted = takeValue(args, &i, "--mounted") orelse return false;
        } else if (isFlag(arg)) {
            return argError("add-repo: unknown option {s}", .{arg});
        } else if (registry == null) {
            registry = arg;
        } else {
            return argError("add-repo: unexpected argument {s}", .{arg});
        }
    }
    const reg_dir = registry orelse return argError("add-repo: <registry-dir> is required", .{});
    const repo_id = repo orelse return argError("add-repo: --repo is required", .{});
    const kind_text: []const u8 = if (kind) |v| v else "local";
    if (!isOneOf(kind_text, &.{ "local", "external" })) return argError("add-repo: --kind must be local or external", .{});
    const status_text: []const u8 = if (status) |v| v else if (std.mem.eql(u8, kind_text, "external")) "offline" else "mounted";
    if (!isOneOf(status_text, &.{ "mounted", "unmounted", "offline" })) return argError("add-repo: --status must be mounted, unmounted or offline", .{});
    var reg: ?*abi.HoloObjRefRegistry = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_objref_open(reg_dir.ptr, 0, &reg, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("add-repo open", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_objref_close(reg);
    const kind_z: [*:0]const u8 = if (std.mem.eql(u8, kind_text, "external")) "external" else "local";
    const status_z: [*:0]const u8 = if (std.mem.eql(u8, status_text, "offline")) "offline" else if (std.mem.eql(u8, status_text, "unmounted")) "unmounted" else "mounted";
    var spec = std.mem.zeroes(abi.HoloObjRefRepoSpec);
    spec.repo = repo_id.ptr;
    spec.kind = kind_z;
    spec.status = status_z;
    spec.mounted = if (mounted) |v| v.ptr else null;
    err[0] = 0;
    rc = abi.holo_objref_add_repo(reg.?, &spec, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("add-repo", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "add-repo");
    f.boolean("ok", true);
    f.str("repo", repo_id);
    f.str("kind", kind_text);
    f.str("status", status_text);
    j.raw("}");
    emitResponse(j.buf.items);
    return true;
}

fn cmdAddSnapshot(args: []const [:0]const u8) bool {
    var registry: ?[:0]const u8 = null;
    var repo: ?[:0]const u8 = null;
    var snapshot: ?[:0]const u8 = null;
    var retention: ?[:0]const u8 = null;
    var status: ?[:0]const u8 = null;
    var unit_args: std.ArrayList([:0]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--repo")) {
            repo = takeValue(args, &i, "--repo") orelse return false;
        } else if (std.mem.eql(u8, arg, "--snapshot")) {
            snapshot = takeValue(args, &i, "--snapshot") orelse return false;
        } else if (std.mem.eql(u8, arg, "--retention")) {
            retention = takeValue(args, &i, "--retention") orelse return false;
        } else if (std.mem.eql(u8, arg, "--status")) {
            status = takeValue(args, &i, "--status") orelse return false;
        } else if (std.mem.eql(u8, arg, "--unit")) {
            const value = takeValue(args, &i, "--unit") orelse return false;
            unit_args.append(g_alloc, value) catch return oom();
        } else if (isFlag(arg)) {
            return argError("add-snapshot: unknown option {s}", .{arg});
        } else if (registry == null) {
            registry = arg;
        } else {
            return argError("add-snapshot: unexpected argument {s}", .{arg});
        }
    }
    const reg_dir = registry orelse return argError("add-snapshot: <registry-dir> is required", .{});
    const repo_id = repo orelse return argError("add-snapshot: --repo is required", .{});
    const snap_id = snapshot orelse return argError("add-snapshot: --snapshot is required", .{});
    var units: std.ArrayList(abi.HoloObjRefUnitSpec) = .empty;
    for (unit_args.items) |pair| {
        const at = std.mem.indexOfScalar(u8, pair, '@') orelse return argError("add-snapshot: --unit expects <unit>@<gen>", .{});
        const unit_z = allocZ(g_alloc, pair[0..at]) orelse return oom();
        const gen_z = allocZ(g_alloc, pair[at + 1 ..]) orelse return oom();
        units.append(g_alloc, .{ .unit = unit_z.ptr, .generation = gen_z.ptr }) catch return oom();
    }
    var reg: ?*abi.HoloObjRefRegistry = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_objref_open(reg_dir.ptr, 0, &reg, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("add-snapshot open", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_objref_close(reg);
    var spec = std.mem.zeroes(abi.HoloObjRefSnapshotSpec);
    spec.repo = repo_id.ptr;
    spec.id = snap_id.ptr;
    spec.status = if (status) |v| v.ptr else "committed";
    spec.retention = if (retention) |v| v.ptr else null;
    spec.units = if (units.items.len > 0) units.items.ptr else null;
    spec.unit_count = units.items.len;
    err[0] = 0;
    rc = abi.holo_objref_add_snapshot(reg.?, &spec, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("add-snapshot", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "add-snapshot");
    f.boolean("ok", true);
    f.str("repo", repo_id);
    f.str("snapshot", snap_id);
    f.int("units", units.items.len);
    j.raw("}");
    emitResponse(j.buf.items);
    return true;
}

fn cmdRegisterFile(args: []const [:0]const u8) bool {
    var registry: ?[:0]const u8 = null;
    var repo: ?[:0]const u8 = null;
    var snapshot: ?[:0]const u8 = null;
    var object: ?[:0]const u8 = null;
    var kind: ?[:0]const u8 = null;
    var role: ?[:0]const u8 = null;
    var file: ?[:0]const u8 = null;
    var note_file: ?[:0]const u8 = null;
    var unit: ?[:0]const u8 = null;
    var generation: ?[:0]const u8 = null;
    var space: ?[:0]const u8 = null;
    var precision: ?[:0]const u8 = null;
    var doc: ?[:0]const u8 = null;
    var region: ?[:0]const u8 = null;
    var width: ?i64 = null;
    var height: ?i64 = null;
    var page: ?i64 = null;
    var missing = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--repo")) {
            repo = takeValue(args, &i, "--repo") orelse return false;
        } else if (std.mem.eql(u8, arg, "--snapshot")) {
            snapshot = takeValue(args, &i, "--snapshot") orelse return false;
        } else if (std.mem.eql(u8, arg, "--object")) {
            object = takeValue(args, &i, "--object") orelse return false;
        } else if (std.mem.eql(u8, arg, "--kind")) {
            kind = takeValue(args, &i, "--kind") orelse return false;
        } else if (std.mem.eql(u8, arg, "--role")) {
            role = takeValue(args, &i, "--role") orelse return false;
        } else if (std.mem.eql(u8, arg, "--file")) {
            file = takeValue(args, &i, "--file") orelse return false;
        } else if (std.mem.eql(u8, arg, "--note-file")) {
            note_file = takeValue(args, &i, "--note-file") orelse return false;
        } else if (std.mem.eql(u8, arg, "--unit")) {
            unit = takeValue(args, &i, "--unit") orelse return false;
        } else if (std.mem.eql(u8, arg, "--generation")) {
            generation = takeValue(args, &i, "--generation") orelse return false;
        } else if (std.mem.eql(u8, arg, "--space")) {
            space = takeValue(args, &i, "--space") orelse return false;
        } else if (std.mem.eql(u8, arg, "--precision")) {
            precision = takeValue(args, &i, "--precision") orelse return false;
        } else if (std.mem.eql(u8, arg, "--doc")) {
            doc = takeValue(args, &i, "--doc") orelse return false;
        } else if (std.mem.eql(u8, arg, "--region")) {
            region = takeValue(args, &i, "--region") orelse return false;
        } else if (std.mem.eql(u8, arg, "--width")) {
            const value = takeValue(args, &i, "--width") orelse return false;
            width = std.fmt.parseInt(i64, value, 10) catch return argError("register-file: --width must be an integer", .{});
        } else if (std.mem.eql(u8, arg, "--height")) {
            const value = takeValue(args, &i, "--height") orelse return false;
            height = std.fmt.parseInt(i64, value, 10) catch return argError("register-file: --height must be an integer", .{});
        } else if (std.mem.eql(u8, arg, "--page")) {
            const value = takeValue(args, &i, "--page") orelse return false;
            page = std.fmt.parseInt(i64, value, 10) catch return argError("register-file: --page must be an integer", .{});
        } else if (std.mem.eql(u8, arg, "--missing")) {
            missing = true;
        } else if (isFlag(arg)) {
            return argError("register-file: unknown option {s}", .{arg});
        } else if (registry == null) {
            registry = arg;
        } else {
            return argError("register-file: unexpected argument {s}", .{arg});
        }
    }
    const reg_dir = registry orelse return argError("register-file: <registry-dir> is required", .{});
    const repo_id = repo orelse return argError("register-file: --repo is required", .{});
    const snap_id = snapshot orelse return argError("register-file: --snapshot is required", .{});
    const object_id = object orelse return argError("register-file: --object is required", .{});
    const kind_text = kind orelse return argError("register-file: --kind is required", .{});
    const role_text = role orelse return argError("register-file: --role is required", .{});
    const is_text = std.mem.eql(u8, role_text, "note") or std.mem.eql(u8, role_text, "text-file") or std.mem.eql(u8, role_text, "ocr-text");
    const is_image = std.mem.eql(u8, role_text, "page-image") or std.mem.eql(u8, role_text, "region-image") or std.mem.eql(u8, role_text, "enhanced-image");
    if (!is_text and !is_image) return argError("register-file: unsupported --role {s}", .{role_text});
    if ((unit == null) != (generation == null)) return argError("register-file: --unit and --generation must be given together", .{});
    if (missing and file != null) return argError("register-file: --missing and --file are mutually exclusive", .{});
    if (!missing and file == null) return argError("register-file: --file is required unless --missing", .{});
    if (is_text and (width != null or height != null)) return argError("register-file: --width/--height are only valid for image roles", .{});
    if (std.mem.eql(u8, role_text, "note") and space != null) return argError("register-file: a note facet has its own logical space (no --space)", .{});
    if (std.mem.eql(u8, role_text, "ocr-text") and space != null) return argError("register-file: ocr-text with a shared space needs a span; not supported by this convenience command", .{});
    if (note_file != null and std.mem.eql(u8, role_text, "note")) return argError("register-file: --note-file cannot be combined with --role note", .{});
    var content: ?[]u8 = null;
    if (!missing) {
        const path_z = file.?;
        content = readFileAlloc(g_alloc, path_z, MAX_FILE_BYTES) orelse {
            std.debug.print("object register-file: cannot read {s} (missing or over 64 MiB)\n", .{path_z});
            return false;
        };
    }
    var note_content: ?[]u8 = null;
    if (note_file) |path_z| {
        note_content = readFileAlloc(g_alloc, path_z, MAX_FILE_BYTES) orelse {
            std.debug.print("object register-file: cannot read --note-file {s} (over 64 MiB?)\n", .{path_z});
            return false;
        };
    }
    if (is_image) {
        if (missing) {
            if (width != null or height != null) return argError("register-file: --missing page-image takes no --width/--height", .{});
        } else {
            const w = width orelse return argError("register-file: image roles need --width", .{});
            const h = height orelse return argError("register-file: image roles need --height", .{});
            if (w <= 0 or h <= 0) return argError("register-file: --width/--height must be > 0", .{});
            const expected: u64 = @as(u64, @intCast(w)) * @as(u64, @intCast(h)) * 3;
            if (expected != content.?.len) return argError("register-file: image bytes {d} != width*height*3 {d}", .{ content.?.len, expected });
        }
    }
    var reg: ?*abi.HoloObjRefRegistry = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_objref_open(reg_dir.ptr, 0, &reg, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("register-file open", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_objref_close(reg);
    var facet = std.mem.zeroes(abi.HoloObjRefFacetSpec);
    facet.role = role_text.ptr;
    if (content) |bytes| {
        facet.content = bytes.ptr;
        facet.content_len = bytes.len;
    }
    if (is_text) {
        if (std.mem.eql(u8, role_text, "text-file") and space != null) {
            facet.space = space.?.ptr;
            facet.space_bytes = if (content) |bytes| bytes.ptr else null;
            facet.space_len = if (content) |bytes| bytes.len else 0;
        }
    } else {
        if (missing) {
            facet.content = null;
            facet.content_len = 0;
        } else {
            facet.width = width.?;
            facet.height = height.?;
        }
        facet.precision = if (precision) |v| v.ptr else "block";
        if (page) |v| facet.page = v;
        if (doc) |v| facet.doc = v.ptr;
        if (region) |v| facet.region = v.ptr;
    }
    // Optional note facet attached verbatim.  This is the documented way to
    // construct a half-state / forged-record fixture: the note is NOT
    // validated here; `show`/`provenance`/`ops` reject an incomplete record.
    var facets_buf: [2]abi.HoloObjRefFacetSpec = .{ std.mem.zeroes(abi.HoloObjRefFacetSpec), std.mem.zeroes(abi.HoloObjRefFacetSpec) };
    facets_buf[0] = facet;
    var facet_count: usize = 1;
    if (note_content) |note_bytes| {
        var note_facet = std.mem.zeroes(abi.HoloObjRefFacetSpec);
        note_facet.role = "note";
        note_facet.content = note_bytes.ptr;
        note_facet.content_len = note_bytes.len;
        facets_buf[1] = note_facet;
        facet_count = 2;
    }
    var spec = std.mem.zeroes(abi.HoloObjRefObjectSpec);
    spec.repo = repo_id.ptr;
    spec.object = object_id.ptr;
    spec.kind = kind_text.ptr;
    spec.default_facet = role_text.ptr;
    spec.facets = @ptrCast(&facets_buf);
    spec.facet_count = facet_count;
    if (unit) |u| {
        spec.unit = u.ptr;
        spec.generation = generation.?.ptr;
        const intro = [_]?[*:0]const u8{snap_id.ptr};
        spec.introduced = @ptrCast(&intro);
        spec.introduced_count = 1;
    }
    err[0] = 0;
    rc = abi.holo_objref_register_object(reg.?, &spec, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("register-file", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "register-file");
    f.boolean("ok", true);
    f.str("repo", repo_id);
    f.str("snapshot", snap_id);
    f.str("object", object_id);
    f.str("kind", kind_text);
    f.str("role", role_text);
    f.boolean("missing", missing);
    if (content) |bytes| {
        const sha = sha256Hex(bytes);
        f.str("content_sha256", &sha);
        f.int("bytes", bytes.len);
    } else {
        f.raw("content_sha256", "null");
        f.int("bytes", 0);
    }
    if (unit) |u| {
        f.str("unit", u);
        f.str("generation", generation.?);
    }
    if (note_content) |note_bytes| {
        const note_sha = sha256Hex(note_bytes);
        f.str("note_sha256", &note_sha);
        f.int("note_bytes", note_bytes.len);
    }
    j.raw("}");
    emitResponse(j.buf.items);
    return true;
}

fn cmdMapRegister(args: []const [:0]const u8) bool {
    var registry: ?[:0]const u8 = null;
    var table: ?[:0]const u8 = null;
    var unit_root: ?[:0]const u8 = null;
    var snapshot: ?[:0]const u8 = null;
    var repo_kind: ?[:0]const u8 = null;
    var repo_status: ?[:0]const u8 = null;
    var retention: ?[:0]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--table")) {
            table = takeValue(args, &i, "--table") orelse return false;
        } else if (std.mem.eql(u8, arg, "--unit-root")) {
            unit_root = takeValue(args, &i, "--unit-root") orelse return false;
        } else if (std.mem.eql(u8, arg, "--snapshot")) {
            snapshot = takeValue(args, &i, "--snapshot") orelse return false;
        } else if (std.mem.eql(u8, arg, "--repo-kind")) {
            repo_kind = takeValue(args, &i, "--repo-kind") orelse return false;
        } else if (std.mem.eql(u8, arg, "--repo-status")) {
            repo_status = takeValue(args, &i, "--repo-status") orelse return false;
        } else if (std.mem.eql(u8, arg, "--retention")) {
            retention = takeValue(args, &i, "--retention") orelse return false;
        } else if (isFlag(arg)) {
            return argError("map-register: unknown option {s}", .{arg});
        } else if (registry == null) {
            registry = arg;
        } else {
            return argError("map-register: unexpected argument {s}", .{arg});
        }
    }
    const reg_dir = registry orelse return argError("map-register: <registry-dir> is required", .{});
    const table_path = table orelse return argError("map-register: --table is required", .{});
    const root = unit_root orelse return argError("map-register: --unit-root is required", .{});
    const table_bytes = readFileAlloc(g_alloc, table_path, MAX_FILE_BYTES) orelse {
        std.debug.print("object map-register: cannot read region table {s}\n", .{table_path});
        return false;
    };
    // Registration uses the online import view; the repo's recorded runtime
    // status (offline for an external repo by default) is applied to the
    // registry so later resolution/composition reports the offline state.
    var map_cfg = std.mem.zeroes(abi.HoloRegionMapConfig);
    map_cfg.table_path = table_path.ptr;
    map_cfg.root_dir = root.ptr;
    map_cfg.repo_status = "mounted";
    var map: ?*abi.HoloRegionMap = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_region_map_open(&map_cfg, &map, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("map-register map open", rc, std.mem.span(abi.holo_region_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_region_map_close(map);
    const repo = allocZ(g_alloc, cstr(abi.holo_region_map_repo(map.?))) orelse return oom();
    const unit = allocZ(g_alloc, cstr(abi.holo_region_map_unit(map.?))) orelse return oom();
    const generation = allocZ(g_alloc, cstr(abi.holo_region_map_generation(map.?))) orelse return oom();
    const table_snapshot = cstr(abi.holo_region_map_snapshot(map.?));
    const map_retention = cstr(abi.holo_region_map_image_retention(map.?));
    const table_sha = cstr(abi.holo_region_map_table_sha256(map.?));
    const snap_id: [:0]const u8 = if (snapshot) |v| v else if (table_snapshot.len > 0) allocZ(g_alloc, table_snapshot) orelse return oom() else return argError("map-register: --snapshot is required (table pins no snapshot)", .{});
    const detected_kind = tableRepoKind(table_bytes);
    if (repo_kind == null) {
        if (detected_kind) |d| {
            if (!isOneOf(d, &.{ "local", "external" })) return argError("map-register: table repo_kind must be local or external", .{});
        }
    }
    const kind_text: []const u8 = if (repo_kind) |v| v else if (detected_kind) |d| d else "local";
    if (!isOneOf(kind_text, &.{ "local", "external" })) return argError("map-register: --repo-kind must be local or external", .{});
    const status_text: []const u8 = if (repo_status) |v| v else if (std.mem.eql(u8, kind_text, "external")) "offline" else "mounted";
    if (!isOneOf(status_text, &.{ "mounted", "unmounted", "offline" })) return argError("map-register: --repo-status must be mounted, unmounted or offline", .{});
    const retention_text: []const u8 = if (retention) |v| v else map_retention;
    const retention_z = allocZ(g_alloc, retention_text) orelse return oom();
    var reg: ?*abi.HoloObjRefRegistry = null;
    err[0] = 0;
    rc = abi.holo_objref_open(reg_dir.ptr, 1, &reg, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("map-register registry open", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_objref_close(reg);
    var repo_spec = std.mem.zeroes(abi.HoloObjRefRepoSpec);
    repo_spec.repo = repo.ptr;
    repo_spec.kind = if (std.mem.eql(u8, kind_text, "external")) "external" else "local";
    repo_spec.status = if (std.mem.eql(u8, status_text, "offline")) "offline" else if (std.mem.eql(u8, status_text, "unmounted")) "unmounted" else "mounted";
    err[0] = 0;
    rc = abi.holo_objref_add_repo(reg.?, &repo_spec, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("map-register add-repo", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    var unit_spec = abi.HoloObjRefUnitSpec{ .unit = unit.ptr, .generation = generation.ptr };
    var snap_spec = std.mem.zeroes(abi.HoloObjRefSnapshotSpec);
    snap_spec.repo = repo.ptr;
    snap_spec.id = snap_id.ptr;
    snap_spec.status = "committed";
    snap_spec.retention = if (retention_text.len > 0) retention_z.ptr else null;
    snap_spec.units = @ptrCast(&unit_spec);
    snap_spec.unit_count = 1;
    err[0] = 0;
    rc = abi.holo_objref_add_snapshot(reg.?, &snap_spec, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("map-register add-snapshot", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    err[0] = 0;
    rc = abi.holo_region_map_register_objects(map.?, reg.?, snap_id.ptr, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("map-register register_objects", rc, std.mem.span(abi.holo_region_error_name(rc)), &err);
        return false;
    }
    var stats = std.mem.zeroes(abi.HoloObjRefStats);
    _ = abi.holo_objref_stats(reg.?, &stats);
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "map-register");
    f.boolean("ok", true);
    f.str("registry", reg_dir);
    f.str("repo", repo);
    f.str("kind", kind_text);
    f.str("status", status_text);
    f.str("unit", unit);
    f.str("generation", generation);
    f.str("snapshot", snap_id);
    f.str("image_retention", map_retention);
    f.str("table_sha256", table_sha);
    f.int("regions", abi.holo_region_map_region_count(map.?));
    f.int("page_images", abi.holo_region_map_page_image_count(map.?));
    f.raw("stats", "{\"repos\":");
    j.int(stats.repos);
    j.raw(",\"snapshots\":");
    j.int(stats.snapshots);
    j.raw(",\"spaces\":");
    j.int(stats.spaces);
    j.raw(",\"objects\":");
    j.int(stats.objects);
    j.raw(",\"bindings\":");
    j.int(stats.bindings);
    j.raw(",\"blobs\":");
    j.int(stats.blobs);
    j.raw("}");
    j.raw("}");
    emitResponse(j.buf.items);
    return true;
}

// ===========================================================================
// A03 locate
// ===========================================================================

fn cmdLocate(args: []const [:0]const u8) bool {
    var table: ?[:0]const u8 = null;
    var unit_root: ?[:0]const u8 = null;
    var registry: ?[:0]const u8 = null;
    var registry_snapshot: ?[:0]const u8 = null;
    var unit: ?[:0]const u8 = null;
    var generation: ?[:0]const u8 = null;
    var snapshot: ?[:0]const u8 = null;
    var text_sha256: ?[:0]const u8 = null;
    var needle: ?[:0]const u8 = null;
    var needle_hex: ?[:0]const u8 = null;
    var region: ?[:0]const u8 = null;
    var precision: ?[:0]const u8 = null;
    var want: ?[:0]const u8 = null;
    var crop_out: ?[:0]const u8 = null;
    var page_out: ?[:0]const u8 = null;
    var repo_status: ?[:0]const u8 = null;
    var page: ?i64 = null;
    var line_offset: ?i64 = null;
    var match_offset: ?i64 = null;
    var match_len: ?i64 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--table")) {
            table = takeValue(args, &i, "--table") orelse return false;
        } else if (std.mem.eql(u8, arg, "--unit-root")) {
            unit_root = takeValue(args, &i, "--unit-root") orelse return false;
        } else if (std.mem.eql(u8, arg, "--registry")) {
            registry = takeValue(args, &i, "--registry") orelse return false;
        } else if (std.mem.eql(u8, arg, "--registry-snapshot")) {
            registry_snapshot = takeValue(args, &i, "--registry-snapshot") orelse return false;
        } else if (std.mem.eql(u8, arg, "--repo-status")) {
            repo_status = takeValue(args, &i, "--repo-status") orelse return false;
        } else if (std.mem.eql(u8, arg, "--unit")) {
            unit = takeValue(args, &i, "--unit") orelse return false;
        } else if (std.mem.eql(u8, arg, "--generation")) {
            generation = takeValue(args, &i, "--generation") orelse return false;
        } else if (std.mem.eql(u8, arg, "--snapshot")) {
            snapshot = takeValue(args, &i, "--snapshot") orelse return false;
        } else if (std.mem.eql(u8, arg, "--text-sha256")) {
            text_sha256 = takeValue(args, &i, "--text-sha256") orelse return false;
        } else if (std.mem.eql(u8, arg, "--needle")) {
            needle = takeValue(args, &i, "--needle") orelse return false;
        } else if (std.mem.eql(u8, arg, "--needle-hex")) {
            needle_hex = takeValue(args, &i, "--needle-hex") orelse return false;
        } else if (std.mem.eql(u8, arg, "--region")) {
            region = takeValue(args, &i, "--region") orelse return false;
        } else if (std.mem.eql(u8, arg, "--precision")) {
            precision = takeValue(args, &i, "--precision") orelse return false;
        } else if (std.mem.eql(u8, arg, "--want")) {
            want = takeValue(args, &i, "--want") orelse return false;
        } else if (std.mem.eql(u8, arg, "--crop-out")) {
            crop_out = takeValue(args, &i, "--crop-out") orelse return false;
        } else if (std.mem.eql(u8, arg, "--page-out")) {
            page_out = takeValue(args, &i, "--page-out") orelse return false;
        } else if (std.mem.eql(u8, arg, "--page")) {
            const value = takeValue(args, &i, "--page") orelse return false;
            page = std.fmt.parseInt(i64, value, 10) catch return argError("locate: --page must be an integer", .{});
        } else if (std.mem.eql(u8, arg, "--line-offset")) {
            const value = takeValue(args, &i, "--line-offset") orelse return false;
            line_offset = std.fmt.parseInt(i64, value, 10) catch return argError("locate: --line-offset must be an integer", .{});
        } else if (std.mem.eql(u8, arg, "--match-offset")) {
            const value = takeValue(args, &i, "--match-offset") orelse return false;
            match_offset = std.fmt.parseInt(i64, value, 10) catch return argError("locate: --match-offset must be an integer", .{});
        } else if (std.mem.eql(u8, arg, "--match-len")) {
            const value = takeValue(args, &i, "--match-len") orelse return false;
            match_len = std.fmt.parseInt(i64, value, 10) catch return argError("locate: --match-len must be an integer", .{});
        } else if (isFlag(arg)) {
            return argError("locate: unknown option {s}", .{arg});
        } else {
            return argError("locate: unexpected argument {s} (use --table <file>)", .{arg});
        }
    }
    const table_path = table orelse return argError("locate: --table is required", .{});
    const root = unit_root orelse return argError("locate: --unit-root is required", .{});
    const unit_text = unit orelse return argError("locate: --unit is required", .{});
    const gen_text = generation orelse return argError("locate: --generation is required", .{});
    const page_value = page orelse return argError("locate: --page is required", .{});
    const line_value = line_offset orelse return argError("locate: --line-offset is required", .{});
    const match_value = match_offset orelse return argError("locate: --match-offset is required", .{});
    const len_value = match_len orelse return argError("locate: --match-len is required", .{});
    if (needle != null and needle_hex != null) return argError("locate: use only one of --needle and --needle-hex", .{});
    var want_code: c_int = 0;
    var want_name: []const u8 = "mapping";
    if (want) |value| {
        if (std.mem.eql(u8, value, "mapping")) {
            want_code = 0;
            want_name = "mapping";
        } else if (std.mem.eql(u8, value, "region-image")) {
            want_code = 1;
            want_name = "region-image";
        } else if (std.mem.eql(u8, value, "page-image")) {
            want_code = 2;
            want_name = "page-image";
        } else {
            return argError("locate: --want must be mapping, region-image or page-image", .{});
        }
    }
    var needle_z: ?[:0]const u8 = null;
    if (needle) |value| {
        needle_z = value;
    } else if (needle_hex) |value| {
        needle_z = hexDecodeZ(g_alloc, value) orelse return argError("locate: --needle-hex must be an even number of hex digits", .{});
    }
    if ((registry == null) != (registry_snapshot == null)) return argError("locate: --registry and --registry-snapshot must be given together", .{});
    var reg: ?*abi.HoloObjRefRegistry = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    if (registry) |reg_dir| {
        const rc = abi.holo_objref_open(reg_dir.ptr, 0, &reg, eptr(&err), err.len);
        if (rc != 0) {
            apiFail("locate registry open", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
            return false;
        }
    }
    defer if (reg != null) abi.holo_objref_close(reg);
    var map_cfg = std.mem.zeroes(abi.HoloRegionMapConfig);
    map_cfg.table_path = table_path.ptr;
    map_cfg.root_dir = root.ptr;
    map_cfg.registry = if (reg) |r| r else null;
    map_cfg.registry_snapshot = if (registry_snapshot) |v| v.ptr else null;
    map_cfg.repo_status = if (repo_status) |v| v.ptr else null;
    var map: ?*abi.HoloRegionMap = null;
    err[0] = 0;
    var rc = abi.holo_region_map_open(&map_cfg, &map, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("locate map open", rc, std.mem.span(abi.holo_region_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_region_map_close(map);
    var query = std.mem.zeroes(abi.HoloRegionQuery);
    query.unit = unit_text.ptr;
    query.generation = gen_text.ptr;
    query.snapshot = if (snapshot) |v| v.ptr else null;
    query.text_sha256 = if (text_sha256) |v| v.ptr else null;
    query.page = page_value;
    query.line_offset = line_value;
    query.match_offset = match_value;
    query.match_len = len_value;
    query.needle = if (needle_z) |v| v.ptr else null;
    query.region = if (region) |v| v.ptr else null;
    query.precision = if (precision) |v| v.ptr else null;
    query.want = want_code;
    var result: abi.HoloRegionResult = std.mem.zeroes(abi.HoloRegionResult);
    err[0] = 0;
    rc = abi.holo_region_locate(map.?, &query, &result, eptr(&err), err.len);
    const overall = result.err_code;
    const err_name = std.mem.span(abi.holo_region_error_name(overall));
    const outcome_name = std.mem.span(abi.holo_objref_outcome_name(result.outcome));
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "locate");
    f.str("mode", if (registry != null) "registry" else "files");
    f.str("outcome", outcome_name);
    f.int("error", overall);
    f.str("error_name", err_name);
    f.str("reason", cs(&result.reason));
    f.str("error_detail", cs(&result.error_detail));
    f.str("table_sha256", cstr(abi.holo_region_map_table_sha256(map.?)));
    f.str("image_retention", cstr(abi.holo_region_map_image_retention(map.?)));
    f.str("repo", cs(&result.repo));
    f.str("unit", cs(&result.unit));
    f.str("generation", cs(&result.generation));
    f.str("snapshot", cs(&result.snapshot));
    f.str("content_version", cs(&result.content_version));
    f.str("text_sha256", cs(&result.text_sha256));
    f.boolean("has_hit", result.has_hit != 0);
    f.int("page", result.page);
    f.int("line_offset", result.line_offset);
    f.int("match_offset", result.match_offset);
    f.int("match_len", result.match_len);
    f.int("row_start", result.row_start);
    f.int("row_end", result.row_end);
    f.int("text_start", result.text_start);
    f.int("text_end", result.text_end);
    f.str("doc", cs(&result.doc));
    f.boolean("has_region", result.has_region != 0);
    f.str("region", cs(&result.region));
    f.int("line_start", result.line_start);
    f.int("line_end", result.line_end);
    f.int("text_col_start", result.text_col_start);
    f.int("text_col_end", result.text_col_end);
    f.key("rect");
    j.raw("[");
    j.int(result.rect_x);
    j.raw(",");
    j.int(result.rect_y);
    j.raw(",");
    j.int(result.rect_w);
    j.raw(",");
    j.int(result.rect_h);
    j.raw("]");
    f.str("coordinate_space", cs(&result.coordinate_space));
    f.str("precision", cs(&result.precision));
    f.str("requested_precision", cs(&result.requested_precision));
    f.boolean("has_character_boxes", false);
    f.boolean("block_only", true);
    f.str("region_text_sha256", cs(&result.region_text_sha256));
    f.int("region_text_bytes", result.region_text_bytes);
    f.str("want", want_name);
    f.str("region_image_state", regionImageStateName(result.region_image_state));
    f.int("region_image_error", result.region_image_error);
    f.str("region_image_error_name", std.mem.span(abi.holo_region_error_name(result.region_image_error)));
    f.str("region_image_reason", cs(&result.region_image_reason));
    f.str("region_image_source", cs(&result.region_image_source));
    f.str("region_image_ref", cs(&result.region_image_ref));
    f.str("crop_rgb_sha256", cs(&result.crop_rgb_sha256));
    f.int("crop_bytes", result.crop_bytes);
    f.boolean("crop_rgb_available", result.crop_rgb != null and result.crop_rgb_len > 0);
    f.str("page_image_state", regionImageStateName(result.page_image_state));
    f.int("page_image_error", result.page_image_error);
    f.str("page_image_error_name", std.mem.span(abi.holo_region_error_name(result.page_image_error)));
    f.str("page_image_reason", cs(&result.page_image_reason));
    f.str("page_image_ref", cs(&result.page_image_ref));
    f.str("page_image_sha256", cs(&result.page_image_sha256));
    f.str("page_rgb_sha256", cs(&result.page_rgb_sha256));
    f.int("page_width", result.page_width);
    f.int("page_height", result.page_height);
    f.boolean("page_rgb_available", result.page_rgb != null and result.page_rgb_len > 0);
    j.raw("}");
    emitResponse(j.buf.items);
    var ok = result.outcome == 0;
    if (crop_out) |path| {
        if (result.crop_rgb != null and result.crop_rgb_len > 0) {
            if (!writeFileAll(path, result.crop_rgb.?[0..result.crop_rgb_len])) {
                std.debug.print("locate: cannot write crop file {s}\n", .{path});
                ok = false;
            }
        } else {
            std.debug.print("locate: --crop-out requested but no crop bytes are available ({s})\n", .{err_name});
            ok = false;
        }
    }
    if (page_out) |path| {
        if (result.page_rgb != null and result.page_rgb_len > 0) {
            if (!writeFileAll(path, result.page_rgb.?[0..result.page_rgb_len])) {
                std.debug.print("locate: cannot write page file {s}\n", .{path});
                ok = false;
            }
        } else {
            std.debug.print("locate: --page-out requested but no page bytes are available ({s})\n", .{err_name});
            ok = false;
        }
    }
    const reason_z = allocZ(g_alloc, cs(&result.reason)) orelse "";
    abi.holo_region_result_clear(&result);
    if (!ok) {
        std.debug.print("locate: outcome {s} ({d} {s}){s}{s}\n", .{
            outcome_name,
            overall,
            err_name,
            if (reason_z.len > 0) " reason=" else "",
            reason_z,
        });
        return false;
    }
    return true;
}

// ===========================================================================
// Shared derived-image registration path (external import + plugin call)
// ===========================================================================

const DerivedRequest = struct {
    registry: ?[:0]const u8 = null,
    comp_store: ?[:0]const u8 = null,
    repo: [:0]const u8 = DEFAULT_REPO,
    snapshot: [:0]const u8 = DEFAULT_SNAPSHOT,
    src_repo: [:0]const u8 = DEFAULT_SRC_REPO,
    src_snapshot: [:0]const u8 = DEFAULT_SRC_SNAPSHOT,
    src_unit: [:0]const u8 = DEFAULT_SRC_UNIT,
    src_generation: [:0]const u8 = DEFAULT_SRC_GENERATION,
    src_region: ?[:0]const u8 = null,
    src_page: ?i64 = null,
    src_line_offset: ?i64 = null,
    src_match_offset: ?i64 = null,
    src_match_len: ?i64 = null,
    src_text_sha256: ?[:0]const u8 = null,
    src_table_sha256: ?[:0]const u8 = null,
    src_table: ?[:0]const u8 = null,
    src_unit_root: ?[:0]const u8 = null,
    src_needle: ?[:0]const u8 = null,
    src_needle_hex: ?[:0]const u8 = null,
    src_crop: ?[:0]const u8 = null,
    src_crop_sha256: ?[:0]const u8 = null,
    width: ?i64 = null,
    height: ?i64 = null,
    recorded_at: ?[:0]const u8 = null,
    actor: ?[:0]const u8 = null,
    operation_name: ?[:0]const u8 = null,
    derivation_id: ?[:0]const u8 = null,
    params_json: ?[:0]const u8 = null,
    model_name: ?[:0]const u8 = null,
    model_version: ?[:0]const u8 = null,
    // external import only
    file: ?[:0]const u8 = null,
    source_label: ?[:0]const u8 = null,
    // single plugin call only
    plugin_path: ?[:0]const u8 = null,
    require_cap: ?[:0]const u8 = null,
    op_name: ?[:0]const u8 = null,
};

const DerivedMode = enum { import_image, plugin_call };

fn parseDerivedOrigin(args: []const [:0]const u8, req: *DerivedRequest, index: *usize, flag: []const u8) ?bool {
    // returns null when flag is not an origin flag; true/false after handling
    if (std.mem.eql(u8, flag, "--src-repo")) {
        req.src_repo = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--src-snapshot")) {
        req.src_snapshot = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--src-unit")) {
        req.src_unit = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--src-generation")) {
        req.src_generation = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--src-region")) {
        req.src_region = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--src-page")) {
        const value = takeValue(args, index, flag) orelse return false;
        req.src_page = std.fmt.parseInt(i64, value, 10) catch return argError("{s}: --src-page must be an integer", .{flag});
    } else if (std.mem.eql(u8, flag, "--src-line-offset")) {
        const value = takeValue(args, index, flag) orelse return false;
        req.src_line_offset = std.fmt.parseInt(i64, value, 10) catch return argError("{s}: --src-line-offset must be an integer", .{flag});
    } else if (std.mem.eql(u8, flag, "--src-match-offset")) {
        const value = takeValue(args, index, flag) orelse return false;
        req.src_match_offset = std.fmt.parseInt(i64, value, 10) catch return argError("{s}: --src-match-offset must be an integer", .{flag});
    } else if (std.mem.eql(u8, flag, "--src-match-len")) {
        const value = takeValue(args, index, flag) orelse return false;
        req.src_match_len = std.fmt.parseInt(i64, value, 10) catch return argError("{s}: --src-match-len must be an integer", .{flag});
    } else if (std.mem.eql(u8, flag, "--src-text-sha256")) {
        req.src_text_sha256 = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--src-table-sha256")) {
        req.src_table_sha256 = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--src-table")) {
        req.src_table = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--src-unit-root")) {
        req.src_unit_root = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--src-needle")) {
        req.src_needle = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--src-needle-hex")) {
        req.src_needle_hex = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--src-crop")) {
        req.src_crop = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--src-crop-sha256")) {
        req.src_crop_sha256 = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--width")) {
        const value = takeValue(args, index, flag) orelse return false;
        req.width = std.fmt.parseInt(i64, value, 10) catch return argError("{s}: --width must be an integer", .{flag});
    } else if (std.mem.eql(u8, flag, "--height")) {
        const value = takeValue(args, index, flag) orelse return false;
        req.height = std.fmt.parseInt(i64, value, 10) catch return argError("{s}: --height must be an integer", .{flag});
    } else if (std.mem.eql(u8, flag, "--recorded-at")) {
        req.recorded_at = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--actor") or std.mem.eql(u8, flag, "--recorded-by")) {
        req.actor = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--operation-name")) {
        req.operation_name = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--derivation-id")) {
        req.derivation_id = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--params")) {
        req.params_json = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--model-name")) {
        req.model_name = takeValue(args, index, flag) orelse return false;
    } else if (std.mem.eql(u8, flag, "--model-version")) {
        req.model_version = takeValue(args, index, flag) orelse return false;
    } else {
        return null;
    }
    return true;
}

fn parseDerivedArgs(args: []const [:0]const u8, req: *DerivedRequest, mode: DerivedMode) bool {
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--repo")) {
            req.repo = takeValue(args, &i, "--repo") orelse return false;
        } else if (std.mem.eql(u8, arg, "--snapshot")) {
            req.snapshot = takeValue(args, &i, "--snapshot") orelse return false;
        } else if (std.mem.eql(u8, arg, "--comp-store")) {
            req.comp_store = takeValue(args, &i, "--comp-store") orelse return false;
        } else if (mode == .import_image and std.mem.eql(u8, arg, "--file")) {
            req.file = takeValue(args, &i, "--file") orelse return false;
        } else if (mode == .import_image and std.mem.eql(u8, arg, "--source-label")) {
            req.source_label = takeValue(args, &i, "--source-label") orelse return false;
        } else if (mode == .plugin_call and std.mem.eql(u8, arg, "--plugin")) {
            req.plugin_path = takeValue(args, &i, "--plugin") orelse return false;
        } else if (mode == .plugin_call and std.mem.eql(u8, arg, "--require")) {
            req.require_cap = takeValue(args, &i, "--require") orelse return false;
        } else if (mode == .plugin_call and std.mem.eql(u8, arg, "--op")) {
            req.op_name = takeValue(args, &i, "--op") orelse return false;
        } else if (std.mem.eql(u8, arg, "--input-rgb")) {
            // accepted as an alias for --src-crop
            req.src_crop = takeValue(args, &i, "--input-rgb") orelse return false;
        } else if (isFlag(arg)) {
            const handled = parseDerivedOrigin(args, req, &i, arg) orelse return argError("unknown option {s}", .{arg});
            if (!handled) return false;
        } else if (req.registry == null) {
            req.registry = arg;
        } else {
            return argError("unexpected argument {s}", .{arg});
        }
    }
    if (req.model_version != null and req.model_name == null) return argError("--model-version requires --model-name", .{});
    return true;
}

fn modelString(req: *const DerivedRequest) ?[]const u8 {
    const name = req.model_name orelse return null;
    if (req.model_version) |version| {
        return std.fmt.allocPrint(g_alloc, "{s}@{s}", .{ name, version }) catch null;
    }
    return name;
}

fn buildUtf8Selector(start: i64, end: i64) ?[:0]u8 {
    var j = Json.init(g_alloc);
    j.raw("{\"end\":");
    j.int(end);
    j.raw(",\"kind\":\"utf8-bytes\",\"start\":");
    j.int(start);
    j.raw("}");
    return allocZ(g_alloc, j.buf.items);
}

const SourceFacts = struct {
    region_text_sha256: [64]u8,
    crop_sha256: [64]u8,
    hit_sha256: [64]u8,
    hit_bytes: usize,
    doc: [:0]u8,
    crop_bytes: usize,
    table_sha256: [64]u8,
    logical_text_sha256: [64]u8,
    line_offset: i64,
    match_offset: i64,
    match_len: i64,
    page: i64,
    rect_w: i64,
    rect_h: i64,
    needle_sha256: ?[64]u8,
};

fn setSourceErr(err_detail: *[512]u8, comptime format: []const u8, values: anytype) void {
    const text = std.fmt.bufPrint(err_detail, format, values) catch "source input validation failed";
    err_detail[text.len] = 0;
}

// Resolves and cross-checks the whole input version before any mutation.
// The hit and row mapping are validated by A03's own locate (table bytes,
// row head, match bounds, UTF-8 boundaries, optional exact needle), the
// region text and crop by A02 resolution, and the table by its actual sha256.
fn resolveSourceFacts(
    reg: *abi.HoloObjRefRegistry,
    req: *const DerivedRequest,
    crop_sha_hex: []const u8,
    crop_len: usize,
    err_detail: *[512]u8,
) ?SourceFacts {
    err_detail[0] = 0;
    const src_region = req.src_region orelse {
        setSourceErr(err_detail, "--src-region is required", .{});
        return null;
    };
    const src_page = req.src_page orelse {
        setSourceErr(err_detail, "--src-page is required", .{});
        return null;
    };
    const src_line = req.src_line_offset orelse {
        setSourceErr(err_detail, "--src-line-offset is required (never defaulted)", .{});
        return null;
    };
    const src_match = req.src_match_offset orelse {
        setSourceErr(err_detail, "--src-match-offset is required (never defaulted)", .{});
        return null;
    };
    const src_mlen = req.src_match_len orelse {
        setSourceErr(err_detail, "--src-match-len is required (never defaulted)", .{});
        return null;
    };
    const table_path = req.src_table orelse {
        setSourceErr(err_detail, "--src-table is required to validate the hit and row mapping", .{});
        return null;
    };
    const unit_root = req.src_unit_root orelse {
        setSourceErr(err_detail, "--src-unit-root is required to validate the hit and row mapping", .{});
        return null;
    };
    const w = req.width orelse return null;
    const h = req.height orelse return null;
    if (src_region.len == 0) {
        setSourceErr(err_detail, "--src-region must not be empty", .{});
        return null;
    }

    // --- A03: load the exact table and validate the hit through locate.
    const table_bytes = readFileAlloc(g_alloc, table_path, MAX_FILE_BYTES) orelse {
        setSourceErr(err_detail, "cannot read --src-table {s} (missing or over 64 MiB)", .{table_path});
        return null;
    };
    const table_sha_actual = sha256Hex(table_bytes);
    var map_cfg = std.mem.zeroes(abi.HoloRegionMapConfig);
    map_cfg.table_path = table_path.ptr;
    map_cfg.root_dir = unit_root.ptr;
    // Validate the mapping against the table as data; source availability is
    // enforced separately by the A02 snapshot resolution below.
    map_cfg.repo_status = "mounted";
    var map: ?*abi.HoloRegionMap = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_region_map_open(&map_cfg, &map, eptr(&err), err.len);
    if (rc != 0) {
        setSourceErr(err_detail, "--src-table cannot be opened ({d} {s}): {s}", .{ rc, std.mem.span(abi.holo_region_error_name(rc)), std.mem.sliceTo(&err, 0) });
        return null;
    }
    defer abi.holo_region_map_close(map);
    const map_sha = cstr(abi.holo_region_map_table_sha256(map.?));
    if (!std.mem.eql(u8, map_sha, &table_sha_actual)) {
        setSourceErr(err_detail, "loaded table digest ({s}) disagrees with the actual --src-table file digest ({s})", .{ map_sha, table_sha_actual });
        return null;
    }
    if (req.src_table_sha256) |pin| {
        if (!std.mem.eql(u8, pin, &table_sha_actual)) {
            setSourceErr(err_detail, "--src-table-sha256 ({s}) does not equal the actual --src-table sha256 ({s})", .{ pin, table_sha_actual });
            return null;
        }
    }
    if (!std.mem.eql(u8, cstr(abi.holo_region_map_repo(map.?)), req.src_repo) or
        !std.mem.eql(u8, cstr(abi.holo_region_map_unit(map.?)), req.src_unit) or
        !std.mem.eql(u8, cstr(abi.holo_region_map_generation(map.?)), req.src_generation))
    {
        setSourceErr(err_detail, "--src-table identity ({s}/{s}@{s}) does not match --src-repo/--src-unit/--src-generation ({s}/{s}@{s})", .{
            cstr(abi.holo_region_map_repo(map.?)),
            cstr(abi.holo_region_map_unit(map.?)),
            cstr(abi.holo_region_map_generation(map.?)),
            req.src_repo,
            req.src_unit,
            req.src_generation,
        });
        return null;
    }
    const table_snap = cstr(abi.holo_region_map_snapshot(map.?));
    if (table_snap.len > 0 and !std.mem.eql(u8, table_snap, req.src_snapshot)) {
        setSourceErr(err_detail, "--src-table is pinned to snapshot {s}, not --src-snapshot {s}", .{ table_snap, req.src_snapshot });
        return null;
    }
    if (req.src_needle != null and req.src_needle_hex != null) {
        setSourceErr(err_detail, "use only one of --src-needle and --src-needle-hex", .{});
        return null;
    }
    var needle_z: ?[:0]const u8 = null;
    if (req.src_needle) |value| {
        needle_z = value;
    } else if (req.src_needle_hex) |value| {
        needle_z = hexDecodeZ(g_alloc, value) orelse {
            setSourceErr(err_detail, "--src-needle-hex must be an even number of hex digits", .{});
            return null;
        };
    }
    var query = std.mem.zeroes(abi.HoloRegionQuery);
    query.unit = req.src_unit.ptr;
    query.generation = req.src_generation.ptr;
    query.snapshot = if (table_snap.len > 0) req.src_snapshot.ptr else null;
    query.page = src_page;
    query.line_offset = src_line;
    query.match_offset = src_match;
    query.match_len = src_mlen;
    query.needle = if (needle_z) |v| v.ptr else null;
    query.region = src_region.ptr;
    query.precision = "block";
    query.want = 0; // mapping only
    var loc: abi.HoloRegionResult = std.mem.zeroes(abi.HoloRegionResult);
    err[0] = 0;
    rc = abi.holo_region_locate(map.?, &query, &loc, eptr(&err), err.len);
    if (rc != 0 or loc.outcome != 0) {
        setSourceErr(err_detail, "A03 locate rejected the source hit ({d} {s} {s}): {s}", .{ if (rc != 0) rc else loc.err_code, std.mem.span(abi.holo_region_error_name(if (rc != 0) rc else loc.err_code)), cs(&loc.reason), std.mem.sliceTo(&err, 0) });
        abi.holo_region_result_clear(&loc);
        return null;
    }
    if (loc.has_hit == 0 or !std.mem.eql(u8, cs(&loc.region), src_region) or loc.page != src_page or
        loc.line_offset != src_line or loc.match_offset != src_match or loc.match_len != src_mlen)
    {
        setSourceErr(err_detail, "A03 locate resolved a different hit/region than requested (region {s}, line {d}, match [{d},{d}))", .{ cs(&loc.region), loc.line_offset, loc.match_offset, loc.match_offset + loc.match_len });
        abi.holo_region_result_clear(&loc);
        return null;
    }
    if (w != loc.rect_w or h != loc.rect_h) {
        setSourceErr(err_detail, "--width/--height ({d}x{d}) do not match the mapped region rect ({d}x{d}) for {s}", .{ w, h, loc.rect_w, loc.rect_h, src_region });
        abi.holo_region_result_clear(&loc);
        return null;
    }
    const a03_text_sha = cs(&loc.region_text_sha256);
    if (!isLowerHex64(a03_text_sha)) {
        setSourceErr(err_detail, "A03 locate did not return a region text digest", .{});
        abi.holo_region_result_clear(&loc);
        return null;
    }
    var fact_text: [64]u8 = undefined;
    @memcpy(&fact_text, a03_text_sha[0..64]);
    var fact_logical: [64]u8 = undefined;
    @memcpy(&fact_logical, cs(&loc.text_sha256)[0..64]);
    const fact_doc = allocZ(g_alloc, cs(&loc.doc)) orelse {
        abi.holo_region_result_clear(&loc);
        return null;
    };
    abi.holo_region_result_clear(&loc);

    // --- A02: the full region text facet (input version) must agree with A03.
    var res: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
    err[0] = 0;
    rc = resolveRef(reg, req.src_repo, src_region, req.src_snapshot, "ocr-text", null, null, &res, &err);
    if (rc != 0 or res.outcome != 0) {
        setSourceErr(err_detail, "source region text is not readable in the input version ({d} {s}): {s}", .{ if (rc != 0) rc else res.err_code, std.mem.span(abi.holo_objref_error_name(if (rc != 0) rc else res.err_code)), std.mem.sliceTo(&err, 0) });
        abi.holo_objref_result_clear(&res);
        return null;
    }
    if (!std.mem.eql(u8, cs(&res.unit), req.src_unit) or !std.mem.eql(u8, cs(&res.resolved_generation), req.src_generation)) {
        setSourceErr(err_detail, "source region version mismatch (resolved {s}@{s}, expected {s}@{s})", .{ cs(&res.unit), cs(&res.resolved_generation), req.src_unit, req.src_generation });
        abi.holo_objref_result_clear(&res);
        return null;
    }
    if (res.has_mapping == 0 or !std.mem.eql(u8, cs(&res.region), src_region) or res.page != src_page) {
        setSourceErr(err_detail, "source object {s} is not mapped to the requested region/page in the input version", .{src_region});
        abi.holo_objref_result_clear(&res);
        return null;
    }
    if (res.has_line_offset == 0 or res.line_offset != src_line) {
        setSourceErr(err_detail, "source region line_offset mismatch (resolved {d}, expected {d})", .{ res.line_offset, src_line });
        abi.holo_objref_result_clear(&res);
        return null;
    }
    if (!std.mem.eql(u8, cs(&res.content_sha256), &fact_text)) {
        setSourceErr(err_detail, "A02 region text digest ({s}) disagrees with A03 table text digest ({s})", .{ cs(&res.content_sha256), &fact_text });
        abi.holo_objref_result_clear(&res);
        return null;
    }
    if (req.src_text_sha256) |pin| {
        if (!std.mem.eql(u8, pin, &fact_text)) {
            setSourceErr(err_detail, "--src-text-sha256 ({s}) does not equal the region text digest ({s})", .{ pin, &fact_text });
            abi.holo_objref_result_clear(&res);
            return null;
        }
    }
    const a02_doc = cs(&res.doc);
    if (!std.mem.eql(u8, a02_doc, fact_doc)) {
        setSourceErr(err_detail, "A02 region doc ({s}) disagrees with A03 table doc ({s})", .{ a02_doc, fact_doc });
        abi.holo_objref_result_clear(&res);
        return null;
    }
    abi.holo_objref_result_clear(&res);

    // --- A02: selected hit bytes [match_offset, match_offset+match_len).
    const hit_selector = buildUtf8Selector(src_match, src_match + src_mlen) orelse return null;
    var hit_res: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
    err[0] = 0;
    rc = resolveRef(reg, req.src_repo, src_region, req.src_snapshot, "ocr-text", hit_selector, null, &hit_res, &err);
    if (rc != 0 or hit_res.outcome != 0) {
        setSourceErr(err_detail, "source hit [{d},{d}) is not a selectable utf8-bytes range of {s} ({d} {s}): {s}", .{ src_match, src_match + src_mlen, src_region, if (rc != 0) rc else hit_res.err_code, std.mem.span(abi.holo_objref_error_name(if (rc != 0) rc else hit_res.err_code)), std.mem.sliceTo(&err, 0) });
        abi.holo_objref_result_clear(&hit_res);
        return null;
    }
    if (hit_res.selected_len != @as(usize, @intCast(src_mlen)) or hit_res.selected_start != src_match or hit_res.selected_end != src_match + src_mlen) {
        setSourceErr(err_detail, "source hit selection length/range disagrees with --src-match-offset/--src-match-len", .{});
        abi.holo_objref_result_clear(&hit_res);
        return null;
    }
    const hit_bytes_sel = bytesOf(hit_res.selected, hit_res.selected_len);
    if (needle_z) |needle| {
        if (!std.mem.eql(u8, hit_bytes_sel, needle)) {
        setSourceErr(err_detail, "--src-needle/--src-needle-hex does not equal the bytes at the hit", .{});
            abi.holo_objref_result_clear(&hit_res);
            return null;
        }
    }
    const hit_sha_hex = cs(&hit_res.selected_sha256);
    var fact_hit: [64]u8 = undefined;
    @memcpy(&fact_hit, hit_sha_hex[0..64]);
    const hit_bytes: usize = hit_res.selected_len;
    abi.holo_objref_result_clear(&hit_res);

    // --- A02: the crop bytes must be the registered region-image content.
    var img: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
    err[0] = 0;
    rc = resolveRef(reg, req.src_repo, src_region, req.src_snapshot, "region-image", null, null, &img, &err);
    if (rc != 0 or img.outcome != 0) {
        setSourceErr(err_detail, "source region-image is not readable in the input version ({d} {s}): {s}", .{ if (rc != 0) rc else img.err_code, std.mem.span(abi.holo_objref_error_name(if (rc != 0) rc else img.err_code)), std.mem.sliceTo(&err, 0) });
        abi.holo_objref_result_clear(&img);
        return null;
    }
    if (!std.mem.eql(u8, cs(&img.content_sha256), crop_sha_hex) or !std.mem.eql(u8, cs(&img.selected_sha256), crop_sha_hex)) {
        setSourceErr(err_detail, "--src-crop bytes do not match the registered region-image ({s} vs {s})", .{ crop_sha_hex, cs(&img.content_sha256) });
        abi.holo_objref_result_clear(&img);
        return null;
    }
    if (img.has_mapping == 0 or !std.mem.eql(u8, cs(&img.region), src_region) or img.page != src_page or
        img.image_width != w or img.image_height != h or img.selected_len != crop_len)
    {
        setSourceErr(err_detail, "registered region-image does not match the requested region/page/rect/bytes for {s}", .{src_region});
        abi.holo_objref_result_clear(&img);
        return null;
    }
    if (req.src_crop_sha256) |pin| {
        if (!std.mem.eql(u8, pin, crop_sha_hex)) {
            setSourceErr(err_detail, "--src-crop-sha256 ({s}) does not equal the actual --src-crop bytes sha256 ({s})", .{ pin, crop_sha_hex });
            abi.holo_objref_result_clear(&img);
            return null;
        }
    }
    abi.holo_objref_result_clear(&img);

    var crop64: [64]u8 = undefined;
    @memcpy(&crop64, crop_sha_hex[0..64]);
    var needle_sha: ?[64]u8 = null;
    if (needle_z) |needle| {
        needle_sha = sha256Hex(needle);
    }
    return SourceFacts{
        .region_text_sha256 = fact_text,
        .crop_sha256 = crop64,
        .hit_sha256 = fact_hit,
        .hit_bytes = hit_bytes,
        .doc = fact_doc,
        .crop_bytes = crop_len,
        .table_sha256 = table_sha_actual,
        .logical_text_sha256 = fact_logical,
        .line_offset = src_line,
        .match_offset = src_match,
        .match_len = src_mlen,
        .page = src_page,
        .rect_w = w,
        .rect_h = h,
        .needle_sha256 = needle_sha,
    };
}

const PluginResult = struct {
    id: []const u8,
    kind: []const u8,
    version: []const u8,
    abi: ?i64,
    manifest_sha256: [64]u8,
    capability: []const u8,
    op: []const u8,
    args_sha256: [64]u8,
    args_bytes: usize,
    output_sha256: [64]u8,
    output: []u8,
};

const PluginCallOutcome = struct {
    result: ?PluginResult = null,
    not_installed: bool = false,
    detail: []const u8 = "",
};

fn manifestInfo(manifest: []const u8) struct { version: []const u8, abi: ?i64 } {
    var version: []const u8 = "unknown";
    var abi_value: ?i64 = null;
    const parsed = std.json.parseFromSlice(std.json.Value, g_alloc, manifest, .{}) catch {
        return .{ .version = version, .abi = abi_value };
    };
    defer parsed.deinit();
    if (parsed.value != .object) return .{ .version = version, .abi = abi_value };
    if (jsonStrField(parsed.value.object, "version")) |v| {
        if (v.len > 0) version = g_alloc.dupe(u8, v) catch "unknown";
    }
    if (jsonIntField(parsed.value.object, "abi")) |a| abi_value = a;
    return .{ .version = version, .abi = abi_value };
}

fn runSinglePluginCall(req: *const DerivedRequest, crop: []const u8, width: u32, height: u32) PluginCallOutcome {
    const plugin_path = req.plugin_path orelse {
        return .{ .detail = "--plugin is required" };
    };
    const cap = req.require_cap orelse {
        return .{ .detail = "--require <capability> is required" };
    };
    const op = req.op_name orelse {
        return .{ .detail = "--op is required" };
    };
    const pregs = abi.holo_registry_new() orelse return .{ .detail = "out of memory creating the plugin registry" };
    defer abi.holo_registry_free(pregs);
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_registry_add(pregs, plugin_path.ptr, eptr(&err), err.len);
    if (rc != 0) {
        const detail = std.fmt.allocPrint(g_alloc, "cannot load plugin {s} ({d}): {s}", .{ plugin_path, rc, std.mem.sliceTo(&err, 0) }) catch "cannot load plugin";
        return .{ .not_installed = true, .detail = detail };
    }
    if (abi.holo_registry_count(pregs) != 1) {
        const detail = std.fmt.allocPrint(g_alloc, "expected exactly one plugin, loaded {d}", .{abi.holo_registry_count(pregs)}) catch "expected exactly one plugin";
        return .{ .detail = detail };
    }
    // Build args: u32le width, u32le height, RGB888 bytes.
    const args = g_alloc.alloc(u8, 8 + crop.len) catch return .{ .detail = "out of memory" };
    args[0] = @intCast(width & 0xff);
    args[1] = @intCast((width >> 8) & 0xff);
    args[2] = @intCast((width >> 16) & 0xff);
    args[3] = @intCast((width >> 24) & 0xff);
    args[4] = @intCast(height & 0xff);
    args[5] = @intCast((height >> 8) & 0xff);
    args[6] = @intCast((height >> 16) & 0xff);
    args[7] = @intCast((height >> 24) & 0xff);
    @memcpy(args[8..], crop);
    // The single explicit plugin call: probe observes the capability, then
    // holo_registry_call_checked invokes the declared op with the required
    // capability. Both happen only here, only for this explicit command.
    err[0] = 0;
    rc = abi.holo_registry_probe(pregs, 0, eptr(&err), err.len);
    if (rc != 0) {
        const detail = std.fmt.allocPrint(g_alloc, "plugin probe failed ({d}): {s}", .{ rc, std.mem.sliceTo(&err, 0) }) catch "plugin probe failed";
        return .{ .detail = detail };
    }
    var out: ?[*]u8 = null;
    var out_len: usize = 0;
    err[0] = 0;
    rc = abi.holo_registry_call_checked(pregs, 0, op.ptr, cap.ptr, args.ptr, args.len, &out, &out_len, eptr(&err), err.len);
    if (rc != 0) {
        abi.holo_registry_free_response(out);
        const detail = std.fmt.allocPrint(g_alloc, "plugin call failed ({d}): {s}", .{ rc, std.mem.sliceTo(&err, 0) }) catch "plugin call failed";
        return .{ .detail = detail };
    }
    const plugin_id = allocZ(g_alloc, cstr(abi.holo_registry_plugin_id(pregs, 0))) orelse return .{ .detail = "out of memory" };
    const plugin_kind = allocZ(g_alloc, cstr(abi.holo_registry_plugin_kind(pregs, 0))) orelse return .{ .detail = "out of memory" };
    const manifest = cstr(abi.holo_registry_describe(pregs, 0));
    const info = manifestInfo(manifest);
    const plugin_version = allocZ(g_alloc, info.version) orelse return .{ .detail = "out of memory" };
    const cap_copy = allocZ(g_alloc, cap) orelse return .{ .detail = "out of memory" };
    const op_copy = allocZ(g_alloc, op) orelse return .{ .detail = "out of memory" };
    const output = g_alloc.dupe(u8, bytesOf(out, out_len)) catch {
        abi.holo_registry_free_response(out);
        return .{ .detail = "out of memory" };
    };
    abi.holo_registry_free_response(out);
    if (output.len != crop.len) {
        const detail = std.fmt.allocPrint(g_alloc, "plugin returned {d} bytes, expected {d} RGB bytes", .{ output.len, crop.len }) catch "plugin returned the wrong size";
        return .{ .detail = detail };
    }
    return .{ .result = PluginResult{
        .id = plugin_id,
        .kind = plugin_kind,
        .version = plugin_version,
        .abi = info.abi,
        .manifest_sha256 = sha256Hex(manifest),
        .capability = cap_copy,
        .op = op_copy,
        .args_sha256 = sha256Hex(args),
        .args_bytes = args.len,
        .output_sha256 = sha256Hex(output),
        .output = output,
    } };
}

// Builds the canonical `operation.params` object.  `caller_params_json` is the
// caller's --params object canonicalized (or null); the rest of the object is
// the reproducible description of the operation (source hit, plugin identity,
// args layout, imported file).
fn buildSourceParamsJson(req: *const DerivedRequest, facts: *const SourceFacts) ?[]const u8 {
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("crop_sha256", &facts.crop_sha256);
    f.str("doc", facts.doc);
    f.str("generation", req.src_generation);
    f.int("hit_bytes", facts.hit_bytes);
    f.str("hit_sha256", &facts.hit_sha256);
    f.int("line_offset", facts.line_offset);
    f.str("logical_text_sha256", &facts.logical_text_sha256);
    f.int("match_len", facts.match_len);
    f.int("match_offset", facts.match_offset);
    if (facts.needle_sha256) |nsha| {
        f.str("needle_sha256", &nsha);
    } else {
        f.raw("needle_sha256", "null");
    }
    f.int("page", facts.page);
    f.str("region", req.src_region orelse "");
    f.str("region_text_sha256", &facts.region_text_sha256);
    f.str("repo", req.src_repo);
    f.str("snapshot", req.src_snapshot);
    f.str("table_sha256", &facts.table_sha256);
    f.str("unit", req.src_unit);
    j.raw("}");
    return g_alloc.dupe(u8, j.buf.items) catch null;
}

fn buildParamsJson(
    req: *const DerivedRequest,
    facts: *const SourceFacts,
    plugin: ?*const PluginResult,
    import_file_sha: ?[]const u8,
    import_file_bytes: usize,
    args_sha: ?[]const u8,
    args_bytes: usize,
    caller_params_json: ?[]const u8,
) ?[]const u8 {
    const source_json = buildSourceParamsJson(req, facts) orelse return null;
    var j = Json.init(g_alloc);
    j.raw("{");
    if (plugin != null) {
        j.raw("\"args\":{\"bytes\":");
        j.int(args_bytes);
        j.raw(",\"encoding\":\"u32le(width)+u32le(height)+rgb888\",\"height\":");
        j.int(facts.rect_h);
        j.raw(",\"input_rgb_sha256\":");
        j.string(&facts.crop_sha256);
        j.raw(",\"sha256\":");
        j.string(args_sha orelse "");
        j.raw(",\"width\":");
        j.int(facts.rect_w);
        j.raw("},");
    }
    j.raw("\"caller_params\":");
    if (caller_params_json) |cp| {
        j.raw(cp);
    } else {
        j.raw("null");
    }
    if (plugin) |p| {
        j.raw(",\"capability\":");
        j.string(p.capability);
        j.raw(",\"op\":");
        j.string(p.op);
        j.raw(",\"plugin\":{\"abi\":");
        if (p.abi) |a| j.int(a) else j.raw("null");
        j.raw(",\"id\":");
        j.string(p.id);
        j.raw(",\"kind\":");
        j.string(p.kind);
        j.raw(",\"manifest_sha256\":");
        j.string(&p.manifest_sha256);
        j.raw(",\"version\":");
        j.string(p.version);
        j.raw("}");
    } else {
        j.raw(",\"import_file\":{\"bytes\":");
        j.int(import_file_bytes);
        j.raw(",\"sha256\":");
        j.string(import_file_sha orelse "");
        j.raw("}");
    }
    j.raw(",\"source\":");
    j.raw(source_json);
    j.raw("}");
    return g_alloc.dupe(u8, j.buf.items) catch null;
}

fn buildDerivationRecord(
    facts: *const SourceFacts,
    derivation_id: []const u8,
    op_kind: []const u8,
    op_name: []const u8,
    model: ?[]const u8,
    actor: []const u8,
    recorded_at: []const u8,
    out_sha: []const u8,
    params_json: []const u8,
    edge_ids: []const []const u8,
    input_refs: []const []const u8,
    input_shas: []const []const u8,
) ?[]const u8 {
    var j = Json.init(g_alloc);
    // Canonical key order: actor, format, id, inputs, operation, output,
    // provenance_edge, provenance_edges, recorded_at, registration_path.
    j.raw("{\"actor\":");
    j.string(actor);
    j.raw(",\"format\":");
    j.string(DER_FORMAT);
    j.raw(",\"id\":");
    j.string(derivation_id);
    j.raw(",\"inputs\":[");
    for (input_refs, 0..) |ref, i| {
        if (i > 0) j.raw(",");
        j.raw("{\"content_sha256\":");
        j.string(input_shas[i]);
        j.raw(",\"ref\":");
        j.raw(ref);
        j.raw("}");
    }
    j.raw("],\"operation\":{\"kind\":");
    j.string(op_kind);
    j.raw(",\"model\":");
    if (model) |m| {
        j.string(m);
    } else {
        j.raw("null");
    }
    j.raw(",\"name\":");
    j.string(op_name);
    j.raw(",\"params\":");
    j.raw(params_json);
    j.raw("},\"output\":{\"content_sha256\":");
    j.string(out_sha);
    j.raw(",\"facet\":\"enhanced-image\",\"height\":");
    j.int(facts.rect_h);
    j.raw(",\"object\":");
    j.string(derivation_id);
    j.raw(",\"width\":");
    j.int(facts.rect_w);
    j.raw("},\"provenance_edge\":");
    j.string(edge_ids[0]);
    j.raw(",\"provenance_edges\":[");
    for (edge_ids, 0..) |eid, i| {
        if (i > 0) j.raw(",");
        j.string(eid);
    }
    j.raw("],\"recorded_at\":");
    j.string(recorded_at);
    j.raw(",\"registration_path\":\"register_derived_v1\"}");
    return g_alloc.dupe(u8, j.buf.items) catch null;
}

fn emitDerivedError(op: []const u8, outcome: []const u8, code: c_int, name: []const u8, detail: []const u8) bool {
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", op);
    f.boolean("ok", false);
    f.str("outcome", outcome);
    f.int("error", code);
    f.str("error_name", name);
    f.str("error_detail", detail);
    j.raw("}");
    emitResponse(j.buf.items);
    std.debug.print("object {s}: {s} ({d} {s}): {s}\n", .{ op, outcome, code, name, detail });
    return false;
}

fn emitDerivationSummary(f: *Fields, j: *Json, derive_id: []const u8, chk: *const DerivationCheck) void {
    f.str("derivation", derive_id);
    f.str("derivation_id", if (chk.derivation_id.len > 0) chk.derivation_id else derive_id);
    f.key("provenance_edges");
    j.raw("[");
    var i: usize = 0;
    while (i < chk.edge_count and i < chk.edge_ids.len) : (i += 1) {
        if (i > 0) j.raw(",");
        j.string(chk.edge_ids[i]);
    }
    j.raw("]");
    f.str("provenance_edge", if (chk.edge_count > 0) chk.edge_ids[0] else "");
}

fn runDerived(req: *const DerivedRequest, mode: DerivedMode) bool {
    const op_name_out: []const u8 = if (mode == .import_image) "import-image" else "call-plugin";
    const reg_dir = req.registry orelse return argError("--registry / <registry-dir> is required", .{});
    const comp_dir = req.comp_store orelse return argError("--comp-store <store-dir> is required (source edges are stored in the A04 composition store)", .{});
    const src_region = req.src_region orelse return argError("--src-region is required", .{});
    _ = req.src_page orelse return argError("--src-page is required", .{});
    _ = req.src_line_offset orelse return argError("--src-line-offset is required", .{});
    _ = req.src_match_offset orelse return argError("--src-match-offset is required", .{});
    _ = req.src_match_len orelse return argError("--src-match-len is required", .{});
    _ = req.src_table orelse return argError("--src-table is required", .{});
    _ = req.src_unit_root orelse return argError("--src-unit-root is required", .{});
    const crop_path = req.src_crop orelse return argError("--src-crop is required", .{});
    const w = req.width orelse return argError("--width is required", .{});
    const h = req.height orelse return argError("--height is required", .{});
    if (w <= 0 or h <= 0) return argError("--width/--height must be > 0", .{});
    const expected_u64: u64 = @as(u64, @intCast(w)) * @as(u64, @intCast(h)) * 3;
    if (expected_u64 > MAX_FILE_BYTES) return argError("image dimensions are too large", .{});
    const expected_len: usize = @intCast(expected_u64);
    if (req.derivation_id) |explicit| {
        if (!isDerId(explicit)) return argError("--derivation-id must be der-NNNN (the derivation namespace)", .{});
    }

    // Optional caller params: must be a JSON object; stored verbatim
    // (canonicalized) as operation.params.caller_params, never only as a digest.
    var caller_params_json: ?[]const u8 = null;
    if (req.params_json) |text| {
        // Accept the JSON object inline, or a path to a JSON file (command
        // shells such as Windows PowerShell 5.1 strip embedded double quotes
        // from native arguments, so a file path is the portable form).
        var json_text: []const u8 = text;
        if (text.len == 0 or text[0] != '{') {
            json_text = readFileAlloc(g_alloc, text, MAX_FILE_BYTES) orelse return argError("--params must be a JSON object or a readable JSON file path", .{});
        }
        const parsed = std.json.parseFromSlice(std.json.Value, g_alloc, json_text, .{}) catch return argError("--params must be a JSON object or a readable JSON file path", .{});
        if (parsed.value != .object) return argError("--params must be a JSON object", .{});
        caller_params_json = canonicalValueZ(g_alloc, parsed.value) orelse return oom();
    }

    // 1. Read and check the source crop bytes (input image) before touching
    //    the registry or invoking a plugin.
    const crop = readFileAlloc(g_alloc, crop_path, MAX_FILE_BYTES) orelse {
        return emitDerivedError(op_name_out, "rejected", 0, "SOURCE_INPUT_INVALID", "cannot read --src-crop (missing or over 64 MiB)");
    };
    if (crop.len != expected_len) {
        const detail = std.fmt.allocPrint(g_alloc, "--src-crop is {d} bytes, expected width*height*3 = {d}", .{ crop.len, expected_len }) catch "crop length mismatch";
        return emitDerivedError(op_name_out, "rejected", 0, "SOURCE_INPUT_INVALID", detail);
    }
    const crop_sha = sha256Hex(crop);
    if (req.src_crop_sha256) |pin| {
        if (!std.mem.eql(u8, pin, &crop_sha)) {
            const detail = std.fmt.allocPrint(g_alloc, "input crop digest mismatch (crop {s}, --src-crop-sha256 {s})", .{ crop_sha, pin }) catch "crop digest mismatch";
            return emitDerivedError(op_name_out, "rejected", 0, "SOURCE_INPUT_INVALID", detail);
        }
    }

    // 2. Open the A02 registry and the A04 composition store read/write before
    //    any mutation; both must already exist.
    var reg: ?*abi.HoloObjRefRegistry = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_objref_open(reg_dir.ptr, 0, &reg, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("open registry", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return emitDerivedError(op_name_out, "rejected", rc, std.mem.span(abi.holo_objref_error_name(rc)), std.mem.sliceTo(&err, 0));
    }
    defer abi.holo_objref_close(reg);
    var store: ?*abi.HoloCompositionStore = null;
    err[0] = 0;
    rc = abi.holo_comp_open(comp_dir.ptr, 0, &store, eptr(&err), err.len);
    if (rc != 0) {
        const detail = std.fmt.allocPrint(g_alloc, "A04 composition store {s} is not available ({d} {s}): {s}", .{ comp_dir, rc, std.mem.span(abi.holo_comp_error_name(rc)), std.mem.sliceTo(&err, 0) }) catch "composition store unavailable";
        return emitDerivedError(op_name_out, "unavailable", 0, "COMP_STORE_UNAVAILABLE", detail);
    }
    defer abi.holo_comp_close(store);

    // 3. Validate the whole source version + hit before producing output.
    var src_err: [512]u8 = undefined;
    const facts = resolveSourceFacts(reg.?, req, &crop_sha, crop.len, &src_err) orelse {
        return emitDerivedError(op_name_out, "rejected", 0, "SOURCE_INPUT_INVALID", std.mem.sliceTo(&src_err, 0));
    };

    // 4. Produce the output bytes.  A plugin runs only here, only for an
    //    explicit call-plugin, after the inputs have been validated.
    var imported: ?[]u8 = null;
    var plugin_result: ?PluginResult = null;
    var source_label: []const u8 = "";
    if (mode == .import_image) {
        const file_path = req.file orelse return argError("--file is required for import-image", .{});
        const bytes = readFileAlloc(g_alloc, file_path, MAX_FILE_BYTES) orelse {
            return emitDerivedError(op_name_out, "rejected", 0, "IMPORT_FILE_INVALID", "cannot read --file (missing or over 64 MiB)");
        };
        if (bytes.len != expected_len) {
            const detail = std.fmt.allocPrint(g_alloc, "--file is {d} bytes, expected width*height*3 = {d}", .{ bytes.len, expected_len }) catch "file length mismatch";
            return emitDerivedError(op_name_out, "rejected", 0, "IMPORT_FILE_INVALID", detail);
        }
        imported = bytes;
        source_label = req.source_label orelse "external-user-file";
    } else {
        const call = runSinglePluginCall(req, crop, @intCast(w), @intCast(h));
        if (call.result == null) {
            if (call.not_installed) {
                return emitDerivedError(op_name_out, "unavailable", 64, "PLUGIN_NOT_INSTALLED", call.detail);
            }
            return emitDerivedError(op_name_out, "rejected", 0, "PLUGIN_CALL_FAILED", call.detail);
        }
        plugin_result = call.result;
    }
    var output: []const u8 = undefined;
    var output_sha_hex: []const u8 = undefined;
    var out_sha: [64]u8 = undefined;
    var import_file_sha: ?[]const u8 = null;
    var import_file_bytes: usize = 0;
    var args_sha: ?[]const u8 = null;
    var args_bytes: usize = 0;
    if (mode == .import_image) {
        output = imported.?;
        out_sha = sha256Hex(output);
        import_file_sha = &out_sha;
        import_file_bytes = output.len;
    } else {
        const p = &plugin_result.?;
        output = p.output;
        out_sha = p.output_sha256;
        args_sha = &p.args_sha256;
        args_bytes = p.args_bytes;
    }
    output_sha_hex = &out_sha;

    // 5. Derivation id + ledger pre-flight.  The ledger is scanned read-only;
    //    incomplete objects in the namespace do not block the next free id.
    const scan = probeDerivationScan(reg.?, store, req.repo, req.snapshot, true);
    if (!scan.ok) {
        const name = std.mem.span(abi.holo_objref_error_name(scan.error_code));
        const detail = std.fmt.allocPrint(g_alloc, "derivation ledger probe failed ({d} {s})", .{ scan.error_code, name }) catch "ledger probe failed";
        return emitDerivedError(op_name_out, "rejected", scan.error_code, name, detail);
    }
    var derive_z: [:0]u8 = undefined;
    var idempotent = false;
    var existing_check: ?DerivationCheck = null;
    if (req.derivation_id) |explicit| {
        const id_dup = allocZ(g_alloc, explicit) orelse return oom();
        // Does the object already exist?
        var nres: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
        err[0] = 0;
        const nrc = resolveRef(reg.?, req.repo, explicit, req.snapshot, "note", null, null, &nres, &err);
        const note_ok = nrc == 0 and nres.outcome == 0;
        const ncode: c_int = if (nrc != 0) nrc else nres.err_code;
        const nname = std.mem.span(abi.holo_objref_error_name(ncode));
        if (!note_ok and (std.mem.eql(u8, nname, "OBJECT_NOT_FOUND") or std.mem.eql(u8, nname, "OBJECT_NOT_IN_VERSION"))) {
            abi.holo_objref_result_clear(&nres);
            derive_z = id_dup; // free: allocate at the requested id
        } else if (note_ok) {
            const record = bytesOf(nres.selected, nres.selected_len);
            const chk = validateDerivation(reg.?, store, req.repo, req.snapshot, explicit, record, true);
            abi.holo_objref_result_clear(&nres);
            switch (chk.status) {
                .ok => {
                    if (std.mem.eql(u8, chk.output_sha256, output_sha_hex)) {
                        idempotent = true;
                        existing_check = chk;
                        derive_z = id_dup;
                    } else {
                        const detail = std.fmt.allocPrint(g_alloc, "derivation id {s} already exists with output digest {s}; refusing a different digest {s}", .{ explicit, chk.output_sha256, output_sha_hex }) catch "derivation id conflict";
                        return emitDerivedError(op_name_out, "rejected", 61, "DERIVATION_CONFLICT", detail);
                    }
                },
                .not_record => {
                    return emitDerivedError(op_name_out, "rejected", 61, "DERIVATION_CONFLICT", "derivation id is already occupied by a non-derivation object");
                },
                .auto_trigger => return emitDerivedError(op_name_out, "rejected", 62, "AUTO_TRIGGER_FORBIDDEN", "existing object at this derivation id carries an auto-trigger field"),
                .orchestration => return emitDerivedError(op_name_out, "rejected", 63, "ORCHESTRATION_FORBIDDEN", "existing object at this derivation id carries an orchestration field"),
                else => {
                    const detail = std.fmt.allocPrint(g_alloc, "existing object at derivation id {s} is incomplete: {s}", .{ explicit, chk.detail }) catch "existing object incomplete";
                    return emitDerivedError(op_name_out, "rejected", 60, "INCOMPLETE_DERIVATION_RECORD", detail);
                },
            }
        } else if (std.mem.eql(u8, nname, "FACET_NOT_FOUND")) {
            abi.holo_objref_result_clear(&nres);
            // Object exists without a note facet: an enhanced-image object is
            // an incomplete derivation; anything else is a non-derivation
            // object occupying the id.
            var dres: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
            var derr: [1024]u8 = undefined;
            derr[0] = 0;
            const drc = resolveRef(reg.?, req.repo, explicit, req.snapshot, null, null, null, &dres, &derr);
            const is_enh = drc == 0 and dres.outcome == 0 and std.mem.eql(u8, cs(&dres.facet), "enhanced-image");
            abi.holo_objref_result_clear(&dres);
            if (is_enh) {
                return emitDerivedError(op_name_out, "rejected", 60, "INCOMPLETE_DERIVATION_RECORD", "existing enhanced-image object at this derivation id has no note facet / derivation record");
            }
            return emitDerivedError(op_name_out, "rejected", 61, "DERIVATION_CONFLICT", "derivation id is already occupied by a non-derivation object");
        } else {
            abi.holo_objref_result_clear(&nres);
            return emitDerivedError(op_name_out, "rejected", ncode, nname, "cannot inspect the requested derivation id");
        }
    } else {
        const next = scan.next_id orelse {
            return emitDerivedError(op_name_out, "rejected", 0, "DERIVATION_ID_EXHAUSTED", "no free der-NNNN id");
        };
        derive_z = next;
    }

    if (idempotent) {
        // Same derivation id and same output digest: explicit idempotent
        // replay per K1 section 8.3.  Nothing is written; the existing record
        // and edges are preserved and reported.
        const chk = existing_check.?;
        const note_sha = sha256Hex(chk.record);
        var j = Json.init(g_alloc);
        j.raw("{");
        var f = Fields{ .j = &j };
        f.str("format", RESP_FORMAT);
        f.str("op", op_name_out);
        f.boolean("ok", true);
        f.boolean("idempotent", true);
        f.str("outcome", "ok");
        emitDerivationSummary(&f, &j, derive_z, &chk);
        f.str("object", derive_z);
        f.str("repo", req.repo);
        f.str("snapshot", req.snapshot);
        f.str("facet", "enhanced-image");
        f.str("output_sha256", output_sha_hex);
        f.int("output_bytes", output.len);
        f.int("width", facts.rect_w);
        f.int("height", facts.rect_h);
        f.str("record_format", DER_FORMAT);
        f.str("record_sha256", &note_sha);
        f.int("record_bytes", chk.record.len);
        f.str("operation_kind", chk.operation_kind);
        f.str("operation_name", chk.operation_name);
        f.str("actor", chk.actor);
        f.str("recorded_at", chk.recorded_at);
        f.str("detail", "derivation id and output digest already registered; existing record and source edges preserved (no new write)");
        j.raw("}");
        emitResponse(j.buf.items);
        return true;
    }

    // 6. Build refs, edge ids, the canonical record and the edge JSONs.
    const crop_ref = buildRefZ(g_alloc, req.src_repo, src_region, req.src_snapshot, "region-image", null, &facts.crop_sha256) orelse return oom();
    const text_ref = buildRefZ(g_alloc, req.src_repo, src_region, req.src_snapshot, "ocr-text", null, &facts.region_text_sha256) orelse return oom();
    const hit_selector = buildUtf8Selector(facts.match_offset, facts.match_offset + facts.match_len) orelse return oom();
    const hit_ref = buildRefZ(g_alloc, req.src_repo, src_region, req.src_snapshot, "ocr-text", hit_selector, &facts.hit_sha256) orelse return oom();
    const input_refs = [_][]const u8{ crop_ref, text_ref, hit_ref };
    const text_sha_text: [64]u8 = facts.region_text_sha256;
    const hit_sha_text: [64]u8 = facts.hit_sha256;
    const input_shas = [_][]const u8{ &facts.crop_sha256, &text_sha_text, &hit_sha_text };
    var edge_ids_buf: [3][:0]u8 = undefined;
    var edge_ids: [3][]const u8 = undefined;
    var i: usize = 0;
    while (i < input_refs.len) : (i += 1) {
        edge_ids_buf[i] = provEdgeIdFor(g_alloc, derive_z, i + 1) orelse return oom();
        edge_ids[i] = edge_ids_buf[i];
    }
    const model = modelString(req);
    const recorded_at: []const u8 = if (req.recorded_at) |v| v else "unspecified";
    const actor: []const u8 = if (req.actor) |v| v else "a05-cli";
    const op_kind: []const u8 = if (mode == .import_image) "external_import" else "plugin_single_call";
    const op_name: []const u8 = if (req.operation_name) |v| v else if (mode == .import_image) "external-import" else (req.op_name orelse "plugin-call");
    if (op_name.len == 0) return argError("--operation-name must not be empty", .{});
    const params_json = buildParamsJson(req, &facts, if (plugin_result) |*p| p else null, import_file_sha, import_file_bytes, args_sha, args_bytes, caller_params_json) orelse return oom();
    const note = buildDerivationRecord(&facts, derive_z, op_kind, op_name, model, actor, recorded_at, output_sha_hex, params_json, &edge_ids, &input_refs, &input_shas) orelse return oom();
    const note_sha = sha256Hex(note);

    var edge_jsons: [3][:0]u8 = undefined;
    i = 0;
    while (i < input_refs.len) : (i += 1) {
        var ej = Json.init(g_alloc);
        ej.raw("{\"id\":");
        ej.string(edge_ids[i]);
        ej.raw(",\"kind\":\"derived_from\",\"from\":{\"repo\":");
        ej.string(req.repo);
        ej.raw(",\"object\":");
        ej.string(derive_z);
        ej.raw(",\"facet\":\"enhanced-image\"},\"to\":");
        ej.raw(input_refs[i]);
        ej.raw(",\"operation_ref\":");
        ej.string(derive_z);
        ej.raw(",\"recorded_at\":");
        ej.string(recorded_at);
        ej.raw(",\"recorded_by\":");
        ej.string(actor);
        ej.raw("}");
        edge_jsons[i] = allocZ(g_alloc, ej.buf.items) orelse return oom();
    }

    // 7. Snapshot the three files a commit can touch, then write:
    //      A02 registry: output object + enhanced-image + note (one atomic call)
    //      A04 store: one derived_from provenance edge per input
    //    Any failure restores the exact pre-registration bytes.
    const reg_manifest_path = joinZ(g_alloc, reg_dir, "/registry.json") orelse return oom();
    const reg_chunk_path = joinZ(g_alloc, reg_dir, "/blobs.chunk") orelse return oom();
    const comp_manifest_path = joinZ(g_alloc, comp_dir, "/compositions.json") orelse return oom();
    const manifest_before = readFileAlloc(g_alloc, reg_manifest_path, MAX_FILE_BYTES) orelse {
        return emitDerivedError(op_name_out, "rejected", 0, "ATOMIC_WRITE_FAILED", "cannot snapshot registry.json before registration");
    };
    const chunk_before = readFileAlloc(g_alloc, reg_chunk_path, MAX_FILE_BYTES) orelse {
        return emitDerivedError(op_name_out, "rejected", 0, "ATOMIC_WRITE_FAILED", "cannot snapshot blobs.chunk before registration");
    };
    const comp_before = readFileAlloc(g_alloc, comp_manifest_path, MAX_FILE_BYTES) orelse {
        return emitDerivedError(op_name_out, "rejected", 0, "ATOMIC_WRITE_FAILED", "cannot snapshot the composition store manifest before registration");
    };

    var facets: [2]abi.HoloObjRefFacetSpec = .{ std.mem.zeroes(abi.HoloObjRefFacetSpec), std.mem.zeroes(abi.HoloObjRefFacetSpec) };
    facets[0].role = "enhanced-image";
    facets[0].content = output.ptr;
    facets[0].content_len = output.len;
    facets[0].width = facts.rect_w;
    facets[0].height = facts.rect_h;
    facets[0].precision = "block";
    facets[0].page = facts.page;
    facets[0].doc = facts.doc.ptr;
    facets[0].region = src_region.ptr;
    facets[1].role = "note";
    facets[1].content = note.ptr;
    facets[1].content_len = note.len;
    var spec = std.mem.zeroes(abi.HoloObjRefObjectSpec);
    spec.repo = req.repo.ptr;
    spec.object = derive_z.ptr;
    spec.kind = "operation";
    spec.default_facet = "enhanced-image";
    spec.facets = @ptrCast(&facets);
    spec.facet_count = facets.len;
    err[0] = 0;
    rc = abi.holo_objref_register_object(reg.?, &spec, eptr(&err), err.len);
    if (rc != 0) {
        const manifest_ok = rollbackRegistryFile(reg_manifest_path, manifest_before);
        const chunk_ok = rollbackRegistryFile(reg_chunk_path, chunk_before);
        if (!manifest_ok or !chunk_ok) {
            std.debug.print("object: WARNING rollback of the failed registration was incomplete (manifest={} chunk={})\n", .{ manifest_ok, chunk_ok });
        }
        return emitDerivedError(op_name_out, std.mem.span(abi.holo_objref_outcome_name(abi.holo_objref_error_outcome(rc))), rc, std.mem.span(abi.holo_objref_error_name(rc)), std.mem.sliceTo(&err, 0));
    }
    i = 0;
    while (i < edge_jsons.len) : (i += 1) {
        err[0] = 0;
        const erc = abi.holo_comp_put_provenance_edge(store.?, edge_jsons[i].ptr, eptr(&err), err.len);
        if (erc != 0) {
            // Roll back the A04 manifest and every A02 file this operation
            // touched, in the reverse order of the writes.
            const comp_ok = rollbackRegistryFile(comp_manifest_path, comp_before);
            const manifest_ok = rollbackRegistryFile(reg_manifest_path, manifest_before);
            const chunk_ok = rollbackRegistryFile(reg_chunk_path, chunk_before);
            if (!comp_ok or !manifest_ok or !chunk_ok) {
                std.debug.print("object: WARNING rollback after a provenance-edge failure was incomplete (comp={} manifest={} chunk={})\n", .{ comp_ok, manifest_ok, chunk_ok });
            }
            const detail = std.fmt.allocPrint(g_alloc, "provenance edge {s} write failed ({d} {s}): {s}; registration rolled back", .{ edge_ids[i], erc, std.mem.span(abi.holo_comp_error_name(erc)), std.mem.sliceTo(&err, 0) }) catch "provenance edge write failed";
            return emitDerivedError(op_name_out, "rejected", erc, std.mem.span(abi.holo_comp_error_name(erc)), detail);
        }
    }

    // 8. Post-commit self-check: the new object, record, inputs and edges must
    //    all be visible and consistent.  If not, restore the old state and
    //    report INCOMPLETE_DERIVATION_RECORD instead of claiming success.
    var self_check = DerivationCheck{};
    {
        var nres: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
        err[0] = 0;
        const nrc = resolveRef(reg.?, req.repo, derive_z, req.snapshot, "note", null, null, &nres, &err);
        if (nrc == 0 and nres.outcome == 0) {
            self_check = validateDerivation(reg.?, store, req.repo, req.snapshot, derive_z, bytesOf(nres.selected, nres.selected_len), true);
        } else {
            self_check = incompleteCheck("new derivation record is not readable after commit");
        }
        abi.holo_objref_result_clear(&nres);
    }
    if (self_check.status != .ok) {
        const comp_ok = rollbackRegistryFile(comp_manifest_path, comp_before);
        const manifest_ok = rollbackRegistryFile(reg_manifest_path, manifest_before);
        const chunk_ok = rollbackRegistryFile(reg_chunk_path, chunk_before);
        if (!comp_ok or !manifest_ok or !chunk_ok) {
            std.debug.print("object: WARNING rollback after a failed post-commit check was incomplete (comp={} manifest={} chunk={})\n", .{ comp_ok, manifest_ok, chunk_ok });
        }
        return emitDerivedError(op_name_out, "rejected", self_check.code, std.mem.span(abi.holo_objref_error_name(if (self_check.code != 0) self_check.code else 60)), self_check.detail);
    }

    var blob = std.mem.zeroes(abi.HoloObjRefBlobInfo);
    const out_sha_z = allocZ(g_alloc, output_sha_hex) orelse return oom();
    const blob_rc = abi.holo_objref_blob_info(reg.?, out_sha_z.ptr, &blob);
    var stats = std.mem.zeroes(abi.HoloObjRefStats);
    _ = abi.holo_objref_stats(reg.?, &stats);
    var cstats = std.mem.zeroes(abi.HoloCompStats);
    _ = abi.holo_comp_stats(store.?, &cstats);

    // 9. Emit the response.
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", op_name_out);
    f.boolean("ok", true);
    f.boolean("idempotent", false);
    f.str("outcome", "ok");
    emitDerivationSummary(&f, &j, derive_z, &self_check);
    f.str("object", derive_z);
    f.str("kind", op_kind);
    f.str("operation_kind", op_kind);
    f.str("operation_name", op_name);
    f.str("repo", req.repo);
    f.str("snapshot", req.snapshot);
    f.str("facet", "enhanced-image");
    f.str("role", "enhanced-image");
    f.str("media", "image/rgb888");
    f.str("output_sha256", output_sha_hex);
    f.int("output_bytes", output.len);
    f.int("width", facts.rect_w);
    f.int("height", facts.rect_h);
    f.str("record_format", DER_FORMAT);
    f.str("record_sha256", &note_sha);
    f.int("record_bytes", note.len);
    if (model) |m| {
        f.str("model", m);
    } else {
        f.raw("model", "null");
    }
    f.str("actor", actor);
    f.str("recorded_at", recorded_at);
    f.str("registration_path", "register_derived_v1");
    f.str("source_label", if (mode == .import_image) source_label else "");
    if (import_file_sha) |sha| {
        f.str("import_file_sha256", sha);
        f.int("import_file_bytes", import_file_bytes);
    }
    if (args_sha) |sha| {
        f.str("args_sha256", sha);
        f.int("args_bytes", args_bytes);
    }
    if (caller_params_json) |cp| {
        f.key("caller_params");
        j.raw(cp);
    } else {
        f.raw("caller_params", "null");
    }
    if (plugin_result) |p| {
        f.str("plugin_id", p.id);
        f.str("plugin_kind", p.kind);
        f.str("plugin_version", p.version);
        if (p.abi) |a| f.int("plugin_abi", a) else f.raw("plugin_abi", "null");
        f.str("capability", p.capability);
        f.str("plugin_op", p.op);
    }
    f.key("inputs");
    j.raw("[");
    for (input_refs, 0..) |ref, k| {
        if (k > 0) j.raw(",");
        j.raw("{\"content_sha256\":");
        j.string(input_shas[k]);
        j.raw(",\"ref\":");
        j.raw(ref);
        j.raw("}");
    }
    j.raw("]");
    f.key("source");
    j.raw("{");
    var g = Fields{ .j = &j };
    g.str("repo", req.src_repo);
    g.str("snapshot", req.src_snapshot);
    g.str("unit", req.src_unit);
    g.str("generation", req.src_generation);
    g.str("region", src_region);
    g.int("page", facts.page);
    g.int("line_offset", facts.line_offset);
    g.int("match_offset", facts.match_offset);
    g.int("match_len", facts.match_len);
    g.str("doc", facts.doc);
    g.str("region_text_sha256", &facts.region_text_sha256);
    g.str("logical_text_sha256", &facts.logical_text_sha256);
    g.str("crop_rgb_sha256", &facts.crop_sha256);
    g.int("crop_bytes", facts.crop_bytes);
    g.str("hit_sha256", &facts.hit_sha256);
    g.int("hit_bytes", facts.hit_bytes);
    g.str("table_sha256", &facts.table_sha256);
    j.raw("}");
    if (blob_rc == 0) {
        f.key("output_blob");
        j.raw("{");
        var b = Fields{ .j = &j };
        b.str("sha256", cs(&blob.sha256));
        b.int("bytes", blob.bytes);
        b.int("stored_copies", blob.stored_copies);
        b.int("binding_count", blob.binding_count);
        b.int("space_count", blob.space_count);
        b.int("object_count", blob.object_count);
        j.raw("}");
    }
    f.int("registry_objects", stats.objects);
    f.int("registry_blobs", stats.blobs);
    f.int("registry_bindings", stats.bindings);
    f.int("comp_store_provenance_edges", cstats.provenance_edges);
    j.raw("}");
    emitResponse(j.buf.items);
    return true;
}

fn cmdImportImage(args: []const [:0]const u8) bool {
    var req = DerivedRequest{};
    if (!parseDerivedArgs(args, &req, .import_image)) return false;
    return runDerived(&req, .import_image);
}

fn cmdCallPlugin(args: []const [:0]const u8) bool {
    var req = DerivedRequest{};
    if (!parseDerivedArgs(args, &req, .plugin_call)) return false;
    return runDerived(&req, .plugin_call);
}

// ===========================================================================
// Read-only queries: show / provenance / ops / stats
// ===========================================================================

fn fileShaOrAbsent(path: [:0]const u8, sha_out: *[64]u8, bytes_out: *usize) bool {
    @memset(sha_out, 0);
    bytes_out.* = 0;
    const bytes = readFileAlloc(g_alloc, path, MAX_FILE_BYTES) orelse return false;
    sha_out.* = sha256Hex(bytes);
    bytes_out.* = bytes.len;
    return true;
}

fn emitBlobJson(f: *Fields, name: []const u8, reg: *abi.HoloObjRefRegistry, sha: []const u8) void {
    if (sha.len != 64) return;
    var blob = std.mem.zeroes(abi.HoloObjRefBlobInfo);
    const sha_z = allocZ(g_alloc, sha) orelse return;
    if (abi.holo_objref_blob_info(reg, sha_z.ptr, &blob) != 0) return;
    f.key(name);
    const j = f.j;
    j.raw("{");
    var b = Fields{ .j = j };
    b.str("sha256", cs(&blob.sha256));
    b.int("bytes", blob.bytes);
    b.int("stored_copies", blob.stored_copies);
    b.int("binding_count", blob.binding_count);
    b.int("space_count", blob.space_count);
    b.int("object_count", blob.object_count);
    j.raw("}");
}

fn isValidJsonObject(text: []const u8) bool {
    const parsed = std.json.parseFromSlice(std.json.Value, g_alloc, text, .{}) catch return false;
    defer parsed.deinit();
    return parsed.value == .object;
}

// Reads the note facet and validates it as a complete holo.derivation.v1
// record for `object_id`, verifying the output bytes, inputs and — with a
// composition store — the derived_from source edges.  Read-only; no repair.
fn lookupDerivation(
    reg: *abi.HoloObjRefRegistry,
    comp_dir: ?[:0]const u8,
    repo: []const u8,
    snapshot: []const u8,
    object_id: []const u8,
) DerivationCheck {
    const dir = comp_dir orelse return incompleteCheck("an enhanced-image read requires --comp-store to verify the derivation record and its derived_from source edges");
    var store: ?*abi.HoloCompositionStore = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_comp_open(dir.ptr, 0, &store, eptr(&err), err.len);
    if (rc != 0) {
        const detail = std.fmt.allocPrint(g_alloc, "--comp-store {s} is not available ({d} {s}): {s}", .{ dir, rc, std.mem.span(abi.holo_comp_error_name(rc)), std.mem.sliceTo(&err, 0) }) catch "composition store unavailable";
        return incompleteCheck(detail);
    }
    defer abi.holo_comp_close(store);
    var nres: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
    err[0] = 0;
    rc = resolveRef(reg, repo, object_id, snapshot, "note", null, null, &nres, &err);
    if (rc != 0 or nres.outcome != 0) {
        const code: c_int = if (rc != 0) rc else nres.err_code;
        const detail = std.fmt.allocPrint(g_alloc, "derivation record (note facet) is not readable ({d} {s})", .{ code, std.mem.span(abi.holo_objref_error_name(code)) }) catch "derivation record is not readable";
        abi.holo_objref_result_clear(&nres);
        return incompleteCheck(detail);
    }
    const record = bytesOf(nres.selected, nres.selected_len);
    const chk = validateDerivation(reg, store, repo, snapshot, object_id, record, true);
    abi.holo_objref_result_clear(&nres);
    return chk;
}

fn lookupObjectRole(reg: *abi.HoloObjRefRegistry, repo: []const u8, snapshot: []const u8, object_id: []const u8) []const u8 {
    var dres: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
    var derr: [1024]u8 = undefined;
    derr[0] = 0;
    const drc = resolveRef(reg, repo, object_id, snapshot, null, null, null, &dres, &derr);
    var role: []const u8 = "";
    if (drc == 0 and dres.outcome == 0) {
        role = g_alloc.dupe(u8, cs(&dres.facet)) catch "";
    }
    abi.holo_objref_result_clear(&dres);
    return role;
}

fn emitReadRejected(op: []const u8, outcome: []const u8, code: c_int, name: []const u8, detail: []const u8) bool {
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", op);
    f.boolean("ok", false);
    f.str("outcome", outcome);
    f.int("error", code);
    f.str("error_name", name);
    f.str("error_detail", detail);
    j.raw("}");
    emitResponse(j.buf.items);
    std.debug.print("object {s}: {s} ({d} {s}): {s}\n", .{ op, outcome, code, name, detail });
    return false;
}

fn cmdShow(args: []const [:0]const u8) bool {
    var registry: ?[:0]const u8 = null;
    var comp_store: ?[:0]const u8 = null;
    var repo: ?[:0]const u8 = null;
    var snapshot: ?[:0]const u8 = null;
    var object: ?[:0]const u8 = null;
    var facet: ?[:0]const u8 = null;
    var rect: ?[:0]const u8 = null;
    var precision: ?[:0]const u8 = null;
    var check: ?[:0]const u8 = null;
    var out_path: ?[:0]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--comp-store")) {
            comp_store = takeValue(args, &i, "--comp-store") orelse return false;
        } else if (std.mem.eql(u8, arg, "--repo")) {
            repo = takeValue(args, &i, "--repo") orelse return false;
        } else if (std.mem.eql(u8, arg, "--snapshot")) {
            snapshot = takeValue(args, &i, "--snapshot") orelse return false;
        } else if (std.mem.eql(u8, arg, "--object")) {
            object = takeValue(args, &i, "--object") orelse return false;
        } else if (std.mem.eql(u8, arg, "--facet")) {
            facet = takeValue(args, &i, "--facet") orelse return false;
        } else if (std.mem.eql(u8, arg, "--rect")) {
            rect = takeValue(args, &i, "--rect") orelse return false;
        } else if (std.mem.eql(u8, arg, "--precision")) {
            precision = takeValue(args, &i, "--precision") orelse return false;
        } else if (std.mem.eql(u8, arg, "--check")) {
            check = takeValue(args, &i, "--check") orelse return false;
        } else if (std.mem.eql(u8, arg, "--out")) {
            out_path = takeValue(args, &i, "--out") orelse return false;
        } else if (isFlag(arg)) {
            return argError("show: unknown option {s}", .{arg});
        } else if (registry == null) {
            registry = arg;
        } else {
            return argError("show: unexpected argument {s}", .{arg});
        }
    }
    const reg_dir = registry orelse return argError("show: <registry-dir> is required", .{});
    const repo_id = repo orelse return argError("show: --repo is required", .{});
    const snap_id = snapshot orelse return argError("show: --snapshot is required", .{});
    const object_id = object orelse return argError("show: --object is required", .{});
    var selector: ?[]const u8 = null;
    if (rect) |value| {
        var parts: [4]i64 = undefined;
        var count: usize = 0;
        var it = std.mem.splitScalar(u8, value, ',');
        while (it.next()) |part| {
            if (count >= 4) return argError("show: --rect expects x,y,w,h", .{});
            parts[count] = std.fmt.parseInt(i64, part, 10) catch return argError("show: --rect expects x,y,w,h", .{});
            count += 1;
        }
        if (count != 4) return argError("show: --rect expects x,y,w,h", .{});
        const prec: []const u8 = if (precision) |v| v else "block";
        var sj = Json.init(g_alloc);
        sj.raw("{\"kind\":\"rect-px\",\"x\":");
        sj.int(parts[0]);
        sj.raw(",\"y\":");
        sj.int(parts[1]);
        sj.raw(",\"w\":");
        sj.int(parts[2]);
        sj.raw(",\"h\":");
        sj.int(parts[3]);
        sj.raw(",\"precision\":");
        sj.string(prec);
        sj.raw("}");
        selector = sj.buf.items;
    } else if (precision != null) {
        return argError("show: --precision is only meaningful with --rect", .{});
    }
    var reg: ?*abi.HoloObjRefRegistry = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_objref_open(reg_dir.ptr, 0, &reg, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("show open", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_objref_close(reg);
    var res: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
    err[0] = 0;
    rc = resolveRef(reg.?, repo_id, object_id, snap_id, if (facet) |v| v else null, selector, if (check) |v| v else null, &res, &err);
    const selected = bytesOf(res.selected, res.selected_len);
    const err_name = std.mem.span(abi.holo_objref_error_name(if (rc != 0) rc else res.err_code));
    const outcome_name = std.mem.span(abi.holo_objref_outcome_name(res.outcome));
    const role_text: []const u8 = if (facet) |v| v else cs(&res.facet);

    // K1 section 8.4: an enhanced-image read must have a complete, matching
    // derivation record, consistent output bytes and source edges.  Without
    // that state no bytes are returned and --out is not written.
    var deriv_checked = false;
    var dcheck = DerivationCheck{};
    if (rc == 0 and res.outcome == 0 and std.mem.eql(u8, role_text, "enhanced-image")) {
        deriv_checked = true;
        dcheck = lookupDerivation(reg.?, comp_store, repo_id, snap_id, object_id);
        if (dcheck.status != .ok) {
            const code: c_int = if (dcheck.code != 0) dcheck.code else 60;
            const name = std.mem.span(abi.holo_objref_error_name(code));
            const detail = g_alloc.dupe(u8, dcheck.detail) catch "derivation record is incomplete";
            abi.holo_objref_result_clear(&res);
            return emitReadRejected("show", "rejected", code, name, detail);
        }
    }

    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "show");
    f.str("outcome", outcome_name);
    f.int("error", if (rc != 0) rc else res.err_code);
    f.str("error_name", err_name);
    f.str("error_detail", cs(&res.error_detail));
    f.str("repo", repo_id);
    f.str("object", object_id);
    f.str("requested_facet", if (facet) |v| v else "");
    f.str("facet", cs(&res.facet));
    f.str("unit", cs(&res.unit));
    f.str("resolved_snapshot", cs(&res.resolved_snapshot));
    f.str("resolved_generation", cs(&res.resolved_generation));
    f.str("content_sha256", cs(&res.content_sha256));
    f.str("selected_sha256", cs(&res.selected_sha256));
    f.int("selected_bytes", res.selected_len);
    f.boolean("has_selector_range", res.has_selector_range != 0);
    f.int("selected_start", res.selected_start);
    f.int("selected_end", res.selected_end);
    f.boolean("has_logical_span", res.has_logical_span != 0);
    f.int("span_start", res.span_start);
    f.int("span_end", res.span_end);
    f.str("logical_space", cs(&res.logical_space));
    f.boolean("has_mapping", res.has_mapping != 0);
    f.int("page", res.page);
    f.str("doc", cs(&res.doc));
    f.str("region", cs(&res.region));
    f.boolean("has_line_offset", res.has_line_offset != 0);
    f.int("line_offset", res.line_offset);
    f.boolean("has_rect", res.has_rect != 0);
    f.key("rect");
    j.raw("[");
    j.int(res.rect_x);
    j.raw(",");
    j.int(res.rect_y);
    j.raw(",");
    j.int(res.rect_w);
    j.raw(",");
    j.int(res.rect_h);
    j.raw("]");
    f.str("precision", cs(&res.precision));
    f.int("image_width", res.image_width);
    f.int("image_height", res.image_height);
    f.boolean("promoted", res.promoted != 0);
    if (res.promoted != 0) {
        f.str("promoted_repo", cs(&res.promoted_repo));
        f.str("promoted_object", cs(&res.promoted_object));
        f.str("promoted_facet", cs(&res.promoted_facet));
        f.str("promoted_snapshot", cs(&res.promoted_snapshot));
    }
    if (deriv_checked) {
        emitDerivationSummary(&f, &j, object_id, &dcheck);
        f.boolean("derivation_verified", true);
        f.int("derivation_inputs", dcheck.input_count);
        f.str("operation_kind", dcheck.operation_kind);
        f.str("operation_name", dcheck.operation_name);
    }
    const is_text = std.mem.eql(u8, role_text, "ocr-text") or std.mem.eql(u8, role_text, "text-file") or std.mem.eql(u8, role_text, "note");
    if (rc == 0 and res.outcome == 0 and selected.len > 0) {
        if (is_text) {
            f.str("text", selected);
            if (isValidJsonObject(selected) and (std.mem.startsWith(u8, selected, "{\"format\":\"holo.derivation.v1\"") or std.mem.startsWith(u8, selected, "{\"actor\":"))) {
                f.raw("record", selected);
            }
        }
        f.str("media", roleMedia(role_text));
        emitBlobJson(&f, "blob", reg.?, cs(&res.content_sha256));
    }
    f.key("annotations");
    j.raw("[");
    const ann_count = abi.holo_objref_annotation_count(reg.?, repo_id.ptr, object_id.ptr);
    var ai: usize = 0;
    while (ai < ann_count) : (ai += 1) {
        if (ai > 0) j.raw(",");
        const key = cstr(abi.holo_objref_annotation_key(reg.?, repo_id.ptr, object_id.ptr, ai));
        const value = cstr(abi.holo_objref_annotation_value(reg.?, repo_id.ptr, object_id.ptr, ai));
        j.raw("{\"key\":");
        j.string(key);
        j.raw(",\"value\":");
        j.string(value);
        j.raw("}");
    }
    j.raw("]");
    j.raw("}");
    emitResponse(j.buf.items);
    const final_code: c_int = if (rc != 0) rc else res.err_code;
    const final_detail = allocZ(g_alloc, cs(&res.error_detail)) orelse "";
    var ok = res.outcome == 0 and rc == 0;
    if (out_path) |path| {
        if (selected.len > 0) {
            if (!writeFileAll(path, selected)) {
                std.debug.print("show: cannot write {s}\n", .{path});
                ok = false;
            }
        } else {
            std.debug.print("show: --out requested but no selected bytes ({s})\n", .{err_name});
            ok = false;
        }
    }
    abi.holo_objref_result_clear(&res);
    if (!ok) {
        std.debug.print("show: outcome {s} ({d} {s}){s}{s}\n", .{
            outcome_name,
            final_code,
            err_name,
            if (final_detail.len > 0) " detail=" else "",
            final_detail,
        });
        return false;
    }
    return true;
}

fn emitProvenanceTrace(f: *Fields, j: *Json, store: *abi.HoloCompositionStore, reg: *abi.HoloObjRefRegistry, repo: []const u8, snapshot: []const u8, object_id: []const u8, out_sha: []const u8) void {
    const start_ref = buildRefZ(g_alloc, repo, object_id, snapshot, "enhanced-image", null, out_sha) orelse return;
    var trace: abi.HoloCompProvenanceResult = std.mem.zeroes(abi.HoloCompProvenanceResult);
    var err: [1024]u8 = undefined;
    err[0] = 0;
    const rc = abi.holo_comp_provenance_trace(store, reg, start_ref.ptr, &trace, eptr(&err), err.len);
    f.key("provenance_trace");
    j.raw("{");
    var t = Fields{ .j = j };
    t.boolean("ok", rc == 0);
    t.str("outcome", std.mem.span(abi.holo_comp_outcome_name(trace.outcome)));
    t.int("error", if (rc != 0) rc else trace.@"error");
    t.str("error_name", if (cs(&trace.error_name).len > 0) cs(&trace.error_name) else std.mem.span(abi.holo_comp_error_name(if (rc != 0) rc else trace.@"error")));
    t.boolean("provenance_cycle", trace.provenance_cycle != 0);
    t.boolean("blocked", trace.blocked != 0);
    t.boolean("readable", trace.readable != 0);
    t.int("edge_count", trace.edge_count);
    t.str("cycle_path", if (trace.cycle_path) |p| std.mem.span(p) else "");
    t.key("edges");
    j.raw("[");
    if (trace.edges) |edges| {
        var i: usize = 0;
        while (i < trace.edge_count) : (i += 1) {
            if (i > 0) j.raw(",");
            const view = &edges[i];
            j.raw("{\"edge_id\":");
            j.string(cs(&view.edge_id));
            j.raw(",\"kind\":");
            j.string(cs(&view.kind));
            j.raw(",\"from\":{\"repo\":");
            j.string(cs(&view.from_repo));
            j.raw(",\"object\":");
            j.string(cs(&view.from_object));
            j.raw(",\"facet\":");
            j.string(cs(&view.from_facet));
            j.raw("},\"to\":{\"repo\":");
            j.string(cs(&view.to_repo));
            j.raw(",\"object\":");
            j.string(cs(&view.to_object));
            j.raw(",\"facet\":");
            j.string(cs(&view.to_facet));
            j.raw(",\"snapshot\":");
            j.string(cs(&view.to_snapshot));
            j.raw(",\"sha256\":");
            j.string(cs(&view.to_sha256));
            j.raw("},\"operation_ref\":");
            j.string(cs(&view.operation_ref));
            j.raw(",\"cycle_edge\":");
            j.boolean(view.cycle_edge != 0);
            j.raw(",\"unknown_target\":");
            j.boolean(view.unknown_target != 0);
            j.raw("}");
        }
    }
    j.raw("]");
    t.key("unknown_targets");
    j.raw("[");
    if (trace.unknown_targets) |targets| {
        var i: usize = 0;
        while (i < trace.unknown_target_count) : (i += 1) {
            if (i > 0) j.raw(",");
            if (targets[i]) |p| j.string(std.mem.span(p)) else j.raw("null");
        }
    }
    j.raw("]");
    j.raw("}");
    abi.holo_comp_provenance_result_clear(&trace);
}

fn emitProvenanceFailure(object_id: []const u8, repo_id: []const u8, snap_id: []const u8, outcome: []const u8, code: c_int, name: []const u8, detail: []const u8, cli_level: bool) bool {
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "provenance");
    f.boolean("ok", false);
    f.str("object", object_id);
    f.str("repo", repo_id);
    f.str("snapshot", snap_id);
    f.str("outcome", outcome);
    f.int("error", code);
    f.str("error_name", name);
    f.str("detail", detail);
    f.str("error_detail", detail);
    if (cli_level) f.boolean("cli_level_code", true);
    j.raw("}");
    emitResponse(j.buf.items);
    std.debug.print("provenance: {s} on {s} ({d} {s}): {s}\n", .{ name, object_id, code, name, detail });
    return false;
}

fn cmdProvenance(args: []const [:0]const u8) bool {
    var registry: ?[:0]const u8 = null;
    var comp_store: ?[:0]const u8 = null;
    var repo: ?[:0]const u8 = null;
    var snapshot: ?[:0]const u8 = null;
    var object: ?[:0]const u8 = null;
    var out_record: ?[:0]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--comp-store")) {
            comp_store = takeValue(args, &i, "--comp-store") orelse return false;
        } else if (std.mem.eql(u8, arg, "--repo")) {
            repo = takeValue(args, &i, "--repo") orelse return false;
        } else if (std.mem.eql(u8, arg, "--snapshot")) {
            snapshot = takeValue(args, &i, "--snapshot") orelse return false;
        } else if (std.mem.eql(u8, arg, "--object")) {
            object = takeValue(args, &i, "--object") orelse return false;
        } else if (std.mem.eql(u8, arg, "--out-record")) {
            out_record = takeValue(args, &i, "--out-record") orelse return false;
        } else if (isFlag(arg)) {
            return argError("provenance: unknown option {s}", .{arg});
        } else if (registry == null) {
            registry = arg;
        } else {
            return argError("provenance: unexpected argument {s}", .{arg});
        }
    }
    const reg_dir = registry orelse return argError("provenance: <registry-dir> is required", .{});
    const comp_dir = comp_store orelse return argError("provenance: --comp-store <store-dir> is required (source edges live in the A04 composition store)", .{});
    const repo_id = repo orelse return argError("provenance: --repo is required", .{});
    const snap_id = snapshot orelse return argError("provenance: --snapshot is required", .{});
    const object_id = object orelse return argError("provenance: --object is required", .{});
    var reg: ?*abi.HoloObjRefRegistry = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_objref_open(reg_dir.ptr, 0, &reg, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("provenance open", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_objref_close(reg);
    var store: ?*abi.HoloCompositionStore = null;
    err[0] = 0;
    rc = abi.holo_comp_open(comp_dir.ptr, 0, &store, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("provenance store open", rc, std.mem.span(abi.holo_comp_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_comp_close(store);

    // Resolve the note facet first.
    var rec_res: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
    err[0] = 0;
    rc = resolveRef(reg.?, repo_id, object_id, snap_id, "note", null, null, &rec_res, &err);
    if (rc != 0 or rec_res.outcome != 0) {
        const code: c_int = if (rc != 0) rc else rec_res.err_code;
        const name = std.mem.span(abi.holo_objref_error_name(code));
        abi.holo_objref_result_clear(&rec_res);
        const role = lookupObjectRole(reg.?, repo_id, snap_id, object_id);
        if (std.mem.eql(u8, role, "enhanced-image")) {
            return emitProvenanceFailure(object_id, repo_id, snap_id, "rejected", 60, "INCOMPLETE_DERIVATION_RECORD", "enhanced-image object has no note facet / derivation record", false);
        }
        return emitProvenanceFailure(object_id, repo_id, snap_id, std.mem.span(abi.holo_objref_outcome_name(abi.holo_objref_error_outcome(code))), code, name, "no derivation record (note facet) on this object", false);
    }
    const record = bytesOf(rec_res.selected, rec_res.selected_len);
    const chk = validateDerivation(reg.?, store, repo_id, snap_id, object_id, record, true);
    abi.holo_objref_result_clear(&rec_res);
    switch (chk.status) {
        .ok => {},
        .not_record => {
            const role = lookupObjectRole(reg.?, repo_id, snap_id, object_id);
            if (std.mem.eql(u8, role, "enhanced-image")) {
                return emitProvenanceFailure(object_id, repo_id, snap_id, "rejected", 60, "INCOMPLETE_DERIVATION_RECORD", "enhanced-image note facet is not a valid holo.derivation.v1 record", false);
            }
            // CLI-level condition (not a K1 error code): the note exists but
            // is not a derivation record.  stdout is always valid JSON; the
            // raw note is never spliced into the response.
            return emitProvenanceFailure(object_id, repo_id, snap_id, "rejected", 0, "NOT_OPERATION_RECORD", "note facet is not a valid holo.derivation.v1 derivation record", true);
        },
        .auto_trigger => return emitProvenanceFailure(object_id, repo_id, snap_id, "rejected", 62, "AUTO_TRIGGER_FORBIDDEN", chk.detail, false),
        .orchestration => return emitProvenanceFailure(object_id, repo_id, snap_id, "rejected", 63, "ORCHESTRATION_FORBIDDEN", chk.detail, false),
        .conflict => return emitProvenanceFailure(object_id, repo_id, snap_id, "rejected", 61, "DERIVATION_CONFLICT", chk.detail, false),
        .incomplete => return emitProvenanceFailure(object_id, repo_id, snap_id, "rejected", 60, "INCOMPLETE_DERIVATION_RECORD", chk.detail, false),
    }

    // Output facet = the derivation output object's enhanced-image facet.
    var out_res: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
    err[0] = 0;
    rc = resolveRef(reg.?, repo_id, object_id, snap_id, "enhanced-image", null, null, &out_res, &err);
    if (rc != 0 or out_res.outcome != 0) {
        abi.holo_objref_result_clear(&out_res);
        return emitProvenanceFailure(object_id, repo_id, snap_id, "rejected", 60, "INCOMPLETE_DERIVATION_RECORD", "derivation record exists but its output facet is not readable", false);
    }
    // `record` points into the A02 result buffer, which was cleared above;
    // use the validator's private copy for output and --out-record.
    const record_dup = chk.record;
    const record_sha = sha256Hex(record_dup);
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "provenance");
    f.boolean("ok", true);
    f.str("object", object_id);
    f.str("repo", repo_id);
    f.str("snapshot", snap_id);
    f.str("outcome", "ok");
    f.int("error", 0);
    f.str("error_name", "OK");
    f.str("derivation_id", chk.derivation_id);
    f.str("operation_id", chk.derivation_id);
    f.str("operation_kind", chk.operation_kind);
    f.str("operation_name", chk.operation_name);
    f.str("output_facet", cs(&out_res.facet));
    f.str("output_role", cs(&out_res.facet));
    f.str("output_media", roleMedia(cs(&out_res.facet)));
    f.str("output_sha256", cs(&out_res.content_sha256));
    f.int("output_selected_bytes", out_res.selected_len);
    f.str("actor", chk.actor);
    f.str("recorded_at", chk.recorded_at);
    f.str("record_format", DER_FORMAT);
    f.str("record_sha256", &record_sha);
    f.int("record_bytes", record_dup.len);
    f.key("inputs");
    j.raw("[");
    var ii: usize = 0;
    while (ii < chk.input_count) : (ii += 1) {
        if (ii > 0) j.raw(",");
        j.raw("{\"content_sha256\":");
        j.string(chk.input_shas[ii]);
        j.raw(",\"ref\":");
        j.raw(chk.input_refs[ii]);
        j.raw("}");
    }
    j.raw("]");
    f.key("provenance_edges");
    j.raw("[");
    ii = 0;
    while (ii < chk.edge_count) : (ii += 1) {
        if (ii > 0) j.raw(",");
        j.string(chk.edge_ids[ii]);
    }
    j.raw("]");
    f.str("provenance_edge", if (chk.edge_count > 0) chk.edge_ids[0] else "");
    f.boolean("edges_verified", chk.edges_verified);
    f.raw("record", record_dup);
    emitBlobJson(&f, "output_blob", reg.?, cs(&out_res.content_sha256));
    emitBlobJson(&f, "record_blob", reg.?, &record_sha);
    emitProvenanceTrace(&f, &j, store.?, reg.?, repo_id, snap_id, object_id, chk.output_sha256);
    j.raw("}");
    emitResponse(j.buf.items);
    var ok = true;
    if (out_record) |path| {
        if (!writeFileAll(path, record_dup)) {
            std.debug.print("provenance: cannot write {s}\n", .{path});
            ok = false;
        }
    }
    abi.holo_objref_result_clear(&out_res);
    return ok;
}

fn cmdOps(args: []const [:0]const u8) bool {
    var registry: ?[:0]const u8 = null;
    var comp_store: ?[:0]const u8 = null;
    var repo: ?[:0]const u8 = null;
    var snapshot: ?[:0]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--comp-store")) {
            comp_store = takeValue(args, &i, "--comp-store") orelse return false;
        } else if (std.mem.eql(u8, arg, "--repo")) {
            repo = takeValue(args, &i, "--repo") orelse return false;
        } else if (std.mem.eql(u8, arg, "--snapshot")) {
            snapshot = takeValue(args, &i, "--snapshot") orelse return false;
        } else if (isFlag(arg)) {
            return argError("ops: unknown option {s}", .{arg});
        } else if (registry == null) {
            registry = arg;
        } else {
            return argError("ops: unexpected argument {s}", .{arg});
        }
    }
    const reg_dir = registry orelse return argError("ops: <registry-dir> is required", .{});
    const comp_dir = comp_store orelse return argError("ops: --comp-store <store-dir> is required (source edges are verified in the A04 composition store)", .{});
    const repo_id: [:0]const u8 = if (repo) |v| v else DEFAULT_REPO;
    const snap_id: [:0]const u8 = if (snapshot) |v| v else DEFAULT_SNAPSHOT;
    var reg: ?*abi.HoloObjRefRegistry = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_objref_open(reg_dir.ptr, 0, &reg, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("ops open", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_objref_close(reg);
    var store: ?*abi.HoloCompositionStore = null;
    err[0] = 0;
    rc = abi.holo_comp_open(comp_dir.ptr, 0, &store, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("ops store open", rc, std.mem.span(abi.holo_comp_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_comp_close(store);
    const scan = probeDerivationScan(reg.?, store, repo_id, snap_id, true);
    if (!scan.ok) return emitScanError("ops", &scan);
    const ok = scan.problems.items.len == 0;
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "ops");
    f.boolean("ok", ok);
    f.str("outcome", if (ok) "ok" else "incomplete");
    f.str("repo", repo_id);
    f.str("snapshot", snap_id);
    f.int("total", scan.entries.items.len);
    f.int("external_import", scanCount(&scan, "external_import"));
    f.int("plugin_single_call", scanCount(&scan, "plugin_single_call"));
    f.int("incomplete", scan.problems.items.len);
    f.int("skipped_non_derivation", scan.skipped.items.len);
    f.str("next_derivation", if (scan.next_id) |nid| nid else "");
    f.boolean("edges_verified", true);
    f.key("operations");
    j.raw("[");
    for (scan.entries.items, 0..) |entry, idx| {
        if (idx > 0) j.raw(",");
        const rec_sha = sha256Hex(entry.check.record);
        j.raw("{\"object\":");
        j.string(entry.object);
        j.raw(",\"derivation_id\":");
        j.string(entry.check.derivation_id);
        j.raw(",\"kind\":");
        j.string(entry.check.operation_kind);
        j.raw(",\"operation_name\":");
        j.string(entry.check.operation_name);
        j.raw(",\"output_sha256\":");
        j.string(entry.check.output_sha256);
        j.raw(",\"record_sha256\":");
        j.string(&rec_sha);
        j.raw(",\"record_bytes\":");
        j.int(entry.check.record.len);
        j.raw(",\"provenance_edge\":");
        j.string(if (entry.check.edge_count > 0) entry.check.edge_ids[0] else "");
        j.raw(",\"provenance_edges\":[");
        var ei: usize = 0;
        while (ei < entry.check.edge_count) : (ei += 1) {
            if (ei > 0) j.raw(",");
            j.string(entry.check.edge_ids[ei]);
        }
        j.raw("],\"record\":");
        j.raw(entry.check.record);
        j.raw("}");
    }
    j.raw("]");
    // K1 section 8.3 reverse lookup: every derivation that produced a given
    // output digest (shared blobs keep one copy but all records stay visible).
    f.key("by_output");
    j.raw("{");
    var first_sha = true;
    for (scan.entries.items, 0..) |entry, idx| {
        var seen_before = false;
        for (scan.entries.items[0..idx]) |prev| {
            if (std.mem.eql(u8, prev.check.output_sha256, entry.check.output_sha256)) {
                seen_before = true;
                break;
            }
        }
        if (seen_before) continue;
        if (!first_sha) j.raw(",");
        first_sha = false;
        j.string(entry.check.output_sha256);
        j.raw(":[");
        var first_id = true;
        for (scan.entries.items) |other| {
            if (!std.mem.eql(u8, other.check.output_sha256, entry.check.output_sha256)) continue;
            if (!first_id) j.raw(",");
            first_id = false;
            j.string(other.object);
        }
        j.raw("]");
    }
    j.raw("}");
    f.key("problems");
    j.raw("[");
    for (scan.problems.items, 0..) |entry, idx| {
        if (idx > 0) j.raw(",");
        const code: c_int = if (entry.check.code != 0) entry.check.code else 60;
        j.raw("{\"object\":");
        j.string(entry.object);
        j.raw(",\"error\":");
        j.int(code);
        j.raw(",\"error_name\":");
        j.string(std.mem.span(abi.holo_objref_error_name(code)));
        j.raw(",\"detail\":");
        j.string(entry.check.detail);
        j.raw("}");
    }
    j.raw("]");
    f.key("skipped");
    j.raw("[");
    for (scan.skipped.items, 0..) |entry, idx| {
        if (idx > 0) j.raw(",");
        j.raw("{\"object\":");
        j.string(entry.object);
        j.raw(",\"reason\":");
        j.string(entry.reason);
        j.raw("}");
    }
    j.raw("]");
    j.raw("}");
    emitResponse(j.buf.items);
    if (!ok) {
        std.debug.print("ops: derivation ledger has {d} incomplete/conflicting object(s); valid records: {d}\n", .{ scan.problems.items.len, scan.entries.items.len });
        return false;
    }
    return true;
}

fn cmdStats(args: []const [:0]const u8) bool {
    var registry: ?[:0]const u8 = null;
    var comp_store: ?[:0]const u8 = null;
    var repo: ?[:0]const u8 = null;
    var snapshot: ?[:0]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--comp-store")) {
            comp_store = takeValue(args, &i, "--comp-store") orelse return false;
        } else if (std.mem.eql(u8, arg, "--repo")) {
            repo = takeValue(args, &i, "--repo") orelse return false;
        } else if (std.mem.eql(u8, arg, "--snapshot")) {
            snapshot = takeValue(args, &i, "--snapshot") orelse return false;
        } else if (isFlag(arg)) {
            return argError("stats: unknown option {s}", .{arg});
        } else if (registry == null) {
            registry = arg;
        } else {
            return argError("stats: unexpected argument {s}", .{arg});
        }
    }
    const reg_dir = registry orelse return argError("stats: <registry-dir> is required", .{});
    const repo_id: [:0]const u8 = if (repo) |v| v else DEFAULT_REPO;
    const snap_id: [:0]const u8 = if (snapshot) |v| v else DEFAULT_SNAPSHOT;
    var reg: ?*abi.HoloObjRefRegistry = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_objref_open(reg_dir.ptr, 0, &reg, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("stats open", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_objref_close(reg);
    var store: ?*abi.HoloCompositionStore = null;
    if (comp_store) |dir| {
        err[0] = 0;
        rc = abi.holo_comp_open(dir.ptr, 0, &store, eptr(&err), err.len);
        if (rc != 0) {
            apiFail("stats store open", rc, std.mem.span(abi.holo_comp_error_name(rc)), &err);
            return false;
        }
    }
    defer if (store != null) abi.holo_comp_close(store);
    var stats = std.mem.zeroes(abi.HoloObjRefStats);
    _ = abi.holo_objref_stats(reg.?, &stats);
    const scan = probeDerivationScan(reg.?, store, repo_id, snap_id, store != null);
    var format_sha: [64]u8 = undefined;
    var format_bytes: usize = 0;
    var manifest_sha: [64]u8 = undefined;
    var manifest_bytes: usize = 0;
    var chunk_sha: [64]u8 = undefined;
    var chunk_bytes: usize = 0;
    const format_path = joinZ(g_alloc, reg_dir, "/FORMAT") orelse return oom();
    const manifest_path = joinZ(g_alloc, reg_dir, "/registry.json") orelse return oom();
    const chunk_path = joinZ(g_alloc, reg_dir, "/blobs.chunk") orelse return oom();
    const has_format = fileShaOrAbsent(format_path, &format_sha, &format_bytes);
    const has_manifest = fileShaOrAbsent(manifest_path, &manifest_sha, &manifest_bytes);
    const has_chunk = fileShaOrAbsent(chunk_path, &chunk_sha, &chunk_bytes);
    var cstats = std.mem.zeroes(abi.HoloCompStats);
    if (store) |s| _ = abi.holo_comp_stats(s, &cstats);
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "stats");
    f.boolean("ok", true);
    f.str("registry", reg_dir);
    f.str("repo", repo_id);
    f.str("snapshot", snap_id);
    f.int("repos", stats.repos);
    f.int("snapshots", stats.snapshots);
    f.int("spaces", stats.spaces);
    f.int("objects", stats.objects);
    f.int("bindings", stats.bindings);
    f.int("blobs", stats.blobs);
    f.int("provenance_edges", stats.provenance);
    f.int("index_entries", stats.index_entries);
    f.int("annotations", stats.annotations);
    f.key("operations");
    j.raw("{\"total\":");
    j.int(if (scan.ok) scan.entries.items.len else 0);
    j.raw(",\"external_import\":");
    j.int(if (scan.ok) scanCount(&scan, "external_import") else 0);
    j.raw(",\"plugin_single_call\":");
    j.int(if (scan.ok) scanCount(&scan, "plugin_single_call") else 0);
    j.raw(",\"incomplete\":");
    j.int(if (scan.ok) scan.problems.items.len else 0);
    j.raw(",\"skipped_non_derivation\":");
    j.int(if (scan.ok) scan.skipped.items.len else 0);
    j.raw(",\"complete\":");
    j.boolean(scan.ok and scan.problems.items.len == 0 and store != null);
    j.raw(",\"edges_verified\":");
    j.boolean(store != null);
    j.raw(",\"next\":");
    if (scan.ok) {
        j.string(if (scan.next_id) |nid| nid else "");
        j.raw(",\"probe\":\"ok\"}");
    } else {
        j.raw("\"\",\"probe\":");
        j.string(std.mem.span(abi.holo_objref_error_name(scan.error_code)));
        j.raw("}");
    }
    if (store != null) {
        f.key("comp_store");
        j.raw("{\"compositions\":");
        j.int(cstats.compositions);
        j.raw(",\"dependencies\":");
        j.int(cstats.dependencies);
        j.raw(",\"provenance_edges\":");
        j.int(cstats.provenance_edges);
        j.raw(",\"items\":");
        j.int(cstats.items);
        j.raw("}");
    }
    f.key("files");
    j.raw("{\"FORMAT\":{\"present\":");
    j.boolean(has_format);
    j.raw(",\"bytes\":");
    j.int(format_bytes);
    j.raw(",\"sha256\":");
    j.string(if (has_format) &format_sha else "");
    j.raw("},\"registry.json\":{\"present\":");
    j.boolean(has_manifest);
    j.raw(",\"bytes\":");
    j.int(manifest_bytes);
    j.raw(",\"sha256\":");
    j.string(if (has_manifest) &manifest_sha else "");
    j.raw("},\"blobs.chunk\":{\"present\":");
    j.boolean(has_chunk);
    j.raw(",\"bytes\":");
    j.int(chunk_bytes);
    j.raw(",\"sha256\":");
    j.string(if (has_chunk) &chunk_sha else "");
    j.raw("}}");
    j.raw("}");
    emitResponse(j.buf.items);
    return true;
}


// ===========================================================================
// A04 composition commands
// ===========================================================================

fn writeOccurrence(j: *Json, occ: *const abi.HoloCompOccurrence) void {
    j.raw("{");
    var f = Fields{ .j = &j.* };
    f.str("kind", if (occ.kind == 0) "composition" else "ref");
    f.int("visit", occ.visit);
    f.int("depth", occ.depth);
    f.int("order", occ.order);
    f.boolean("duplicate", occ.duplicate != 0);
    f.boolean("cycle_back_edge", occ.cycle_back_edge != 0);
    f.str("node_key", cs(&occ.node_key));
    f.str("path", if (occ.path) |p| std.mem.span(p) else "");
    f.str("comp_id", cs(&occ.comp_id));
    f.str("repo", cs(&occ.repo));
    f.str("object", cs(&occ.object));
    f.str("facet", cs(&occ.facet));
    f.str("version_kind", cs(&occ.version_kind));
    f.str("version_value", cs(&occ.version_value));
    f.str("resolved_snapshot", cs(&occ.resolved_snapshot));
    f.str("resolved_generation", cs(&occ.resolved_generation));
    f.str("note", cs(&occ.note));
    f.str("source_status", cs(&occ.source_status));
    f.boolean("has_pinned", occ.has_pinned != 0);
    f.str("pinned_sha256", cs(&occ.pinned_sha256));
    f.int("pinned_matches", occ.pinned_matches);
    f.str("content_sha256", cs(&occ.content_sha256));
    f.str("selected_sha256", cs(&occ.selected_sha256));
    f.int("selected_bytes", occ.selected_len);
    f.boolean("has_promoted_from", occ.has_promoted_from != 0);
    if (occ.has_promoted_from != 0) {
        f.str("promoted_repo", cs(&occ.promoted_repo));
        f.str("promoted_object", cs(&occ.promoted_object));
        f.str("promoted_facet", cs(&occ.promoted_facet));
        f.str("promoted_snapshot", cs(&occ.promoted_snapshot));
        f.str("promoted_sha256", cs(&occ.promoted_sha256));
    }
    f.str("outcome", std.mem.span(abi.holo_comp_outcome_name(occ.outcome)));
    f.int("error", occ.err_code);
    f.str("error_name", if (cs(&occ.error_name).len > 0) cs(&occ.error_name) else std.mem.span(abi.holo_comp_error_name(occ.err_code)));
    f.key("deps");
    j.raw("[");
    if (occ.deps) |deps| {
        var di: usize = 0;
        while (di < occ.dep_count) : (di += 1) {
            if (di > 0) j.raw(",");
            writeDepStatus(j, &deps[di]);
        }
    }
    j.raw("]");
    j.raw("}");
}

fn writeDepStatus(j: *Json, dep: *const abi.HoloCompDepStatus) void {
    j.raw("{");
    var f = Fields{ .j = &j.* };
    f.str("dep_id", cs(&dep.dep_id));
    f.boolean("optional", dep.optional != 0);
    f.boolean("available", dep.available != 0);
    f.int("error", dep.err_code);
    f.str("error_name", if (cs(&dep.error_name).len > 0) cs(&dep.error_name) else std.mem.span(abi.holo_comp_error_name(dep.err_code)));
    f.int("item_order", dep.item_order);
    j.raw("}");
}

fn writeMissingOptional(j: *Json, count: usize, deps: ?[*]abi.HoloCompDepStatus) void {
    j.raw("[");
    if (deps) |arr| {
        var i: usize = 0;
        while (i < count) : (i += 1) {
            if (i > 0) j.raw(",");
            writeDepStatus(j, &arr[i]);
        }
    }
    j.raw("]");
}

fn cmdCompInit(args: []const [:0]const u8) bool {
    if (args.len != 1 or isFlag(args[0])) return argError("comp-init needs exactly <store-dir>", .{});
    const dir = args[0];
    var store: ?*abi.HoloCompositionStore = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    const rc = abi.holo_comp_open(dir.ptr, 1, &store, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("comp-init", rc, std.mem.span(abi.holo_comp_error_name(rc)), &err);
        return false;
    }
    abi.holo_comp_close(store);
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "comp-init");
    f.boolean("ok", true);
    f.str("store", dir);
    j.raw("}");
    emitResponse(j.buf.items);
    return true;
}

fn cmdCompJsonPut(args: []const [:0]const u8, is_comp: bool) bool {
    if (args.len != 2 or isFlag(args[0]) or isFlag(args[1])) {
        return argError("comp-put/dep-put expect exactly <store-dir> <json-file>", .{});
    }
    const store_dir = args[0];
    const json_path = args[1];
    const bytes = readFileAlloc(g_alloc, json_path, MAX_FILE_BYTES) orelse {
        std.debug.print("object: cannot read {s}\n", .{json_path});
        return false;
    };
    if (std.mem.indexOfScalar(u8, bytes, 0) != null) {
        std.debug.print("object: {s} contains a NUL byte\n", .{json_path});
        return false;
    }
    const json_z = allocZ(g_alloc, bytes) orelse return oom();
    const sha = sha256Hex(bytes);
    var store: ?*abi.HoloCompositionStore = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_comp_open(store_dir.ptr, 0, &store, eptr(&err), err.len);
    if (rc != 0) {
        apiFail(if (is_comp) "comp-put open" else "dep-put open", rc, std.mem.span(abi.holo_comp_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_comp_close(store);
    err[0] = 0;
    rc = if (is_comp) abi.holo_comp_put_composition(store.?, json_z.ptr, eptr(&err), err.len) else abi.holo_comp_put_dependency(store.?, json_z.ptr, eptr(&err), err.len);
    if (rc != 0) {
        apiFail(if (is_comp) "comp-put" else "dep-put", rc, std.mem.span(abi.holo_comp_error_name(rc)), &err);
        return false;
    }
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", if (is_comp) "comp-put" else "dep-put");
    f.boolean("ok", true);
    f.str("store", store_dir);
    f.str("file", json_path);
    f.str("sha256", &sha);
    f.int("bytes", bytes.len);
    j.raw("}");
    emitResponse(j.buf.items);
    return true;
}

// K1 section 8.4 applies to any resolution of an enhanced-image object: a
// composition/traversal that reaches one must not report it as an ordinary
// readable object when its derivation record/edges are incomplete.
fn validateOccurrenceSet(
    reg: *abi.HoloObjRefRegistry,
    store: *abi.HoloCompositionStore,
    occs: ?[*]abi.HoloCompOccurrence,
    count: usize,
) ?DerivationCheck {
    const items = occs orelse return null;
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const occ = &items[i];
        if (occ.outcome != 0) continue;
        if (!std.mem.eql(u8, cs(&occ.facet), "enhanced-image")) continue;
        const repo = cs(&occ.repo);
        const object = cs(&occ.object);
        if (repo.len == 0 or object.len == 0) continue;
        const snap = cs(&occ.resolved_snapshot);
        var nres: abi.HoloObjRefResult = std.mem.zeroes(abi.HoloObjRefResult);
        var err: [1024]u8 = undefined;
        err[0] = 0;
        const rc = resolveRef(reg, repo, object, snap, "note", null, null, &nres, &err);
        var chk: DerivationCheck = undefined;
        if (rc == 0 and nres.outcome == 0) {
            chk = validateDerivation(reg, store, repo, snap, object, bytesOf(nres.selected, nres.selected_len), true);
        } else {
            chk = incompleteCheck(std.fmt.allocPrint(g_alloc, "enhanced-image occurrence {s}/{s} has no readable note facet / derivation record", .{ repo, object }) catch "enhanced-image occurrence has no derivation record");
        }
        abi.holo_objref_result_clear(&nres);
        if (chk.status != .ok) {
            const code: c_int = if (chk.code != 0) chk.code else 60;
            const detail = std.fmt.allocPrint(g_alloc, "enhanced-image occurrence {s}/{s}: {s}", .{ repo, object, chk.detail }) catch chk.detail;
            return .{ .status = chk.status, .code = code, .detail = detail };
        }
    }
    return null;
}

fn cmdCompose(args: []const [:0]const u8) bool {
    var store_dir: ?[:0]const u8 = null;
    var registry: ?[:0]const u8 = null;
    var comp: ?[:0]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--registry")) {
            registry = takeValue(args, &i, "--registry") orelse return false;
        } else if (std.mem.eql(u8, arg, "--comp")) {
            comp = takeValue(args, &i, "--comp") orelse return false;
        } else if (isFlag(arg)) {
            return argError("compose: unknown option {s}", .{arg});
        } else if (store_dir == null) {
            store_dir = arg;
        } else {
            return argError("compose: unexpected argument {s}", .{arg});
        }
    }
    const store_path = store_dir orelse return argError("compose: <store-dir> is required", .{});
    const reg_dir = registry orelse return argError("compose: --registry is required", .{});
    const comp_id = comp orelse return argError("compose: --comp is required", .{});
    var store: ?*abi.HoloCompositionStore = null;
    var reg: ?*abi.HoloObjRefRegistry = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_comp_open(store_path.ptr, 0, &store, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("compose store open", rc, std.mem.span(abi.holo_comp_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_comp_close(store);
    err[0] = 0;
    rc = abi.holo_objref_open(reg_dir.ptr, 0, &reg, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("compose registry open", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_objref_close(reg);
    var cr: abi.HoloCompComposeResult = std.mem.zeroes(abi.HoloCompComposeResult);
    err[0] = 0;
    rc = abi.holo_comp_compose(store.?, reg.?, comp_id.ptr, &cr, eptr(&err), err.len);
    const error_code: c_int = if (cr.err_code != 0) cr.err_code else rc;
    if (rc == 0 and cr.outcome != 4) {
        if (validateOccurrenceSet(reg.?, store.?, cr.items, cr.item_count)) |chk| {
            const code: c_int = if (chk.code != 0) chk.code else 60;
            const detail = g_alloc.dupe(u8, chk.detail) catch "enhanced-image derivation record is incomplete";
            abi.holo_comp_compose_result_clear(&cr);
            return emitReadRejected("compose", "rejected", code, std.mem.span(abi.holo_objref_error_name(code)), detail);
        }
    }
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "compose");
    f.str("composition", cs(&cr.composition));
    f.str("repo", cs(&cr.repo));
    f.str("snapshot", cs(&cr.snapshot));
    f.str("title", cs(&cr.title));
    f.str("outcome", std.mem.span(abi.holo_comp_outcome_name(cr.outcome)));
    f.int("error", error_code);
    f.str("error_name", if (cs(&cr.error_name).len > 0) cs(&cr.error_name) else std.mem.span(abi.holo_comp_error_name(error_code)));
    f.str("error_detail", cs(&cr.error_detail));
    f.boolean("local_readable", cr.local_readable != 0);
    f.boolean("derivation_verified", true);
    f.int("item_count", cr.item_count);
    f.key("items");
    j.raw("[");
    if (cr.items) |items| {
        var ii: usize = 0;
        while (ii < cr.item_count) : (ii += 1) {
            if (ii > 0) j.raw(",");
            writeOccurrence(&j, &items[ii]);
        }
    }
    j.raw("]");
    f.key("missing_optional");
    writeMissingOptional(&j, cr.missing_optional_count, cr.missing_optional);
    j.raw("}");
    emitResponse(j.buf.items);
    const ok = cr.outcome != 4 and rc == 0;
    abi.holo_comp_compose_result_clear(&cr);
    if (!ok) {
        std.debug.print("compose: outcome {s} ({d} {s}): {s}\n", .{ std.mem.span(abi.holo_comp_outcome_name(4)), error_code, std.mem.span(abi.holo_comp_error_name(error_code)), std.mem.sliceTo(&err, 0) });
        return false;
    }
    return true;
}

const Session = struct {
    store: []const u8 = "",
    comp: []const u8 = "",
    manifest_sha256: []const u8 = "",
    complete: bool = false,
    next_cursor_sha256: []const u8 = "",
    visits: i64 = 0,
};

fn parseSession(text: []const u8) ?Session {
    var lines = std.mem.splitScalar(u8, text, '\n');
    const header = lines.next() orelse return null;
    if (!std.mem.eql(u8, std.mem.trim(u8, header, "\r"), "HOLOOPSSESSION1")) return null;
    var session = Session{};
    var got_store = false;
    var got_comp = false;
    var got_cursor = false;
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, "\r");
        if (line.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = line[0..eq];
        const value = line[eq + 1 ..];
        if (std.mem.eql(u8, key, "store")) {
            session.store = value;
            got_store = true;
        } else if (std.mem.eql(u8, key, "comp")) {
            session.comp = value;
            got_comp = true;
        } else if (std.mem.eql(u8, key, "manifest_sha256")) {
            session.manifest_sha256 = value;
        } else if (std.mem.eql(u8, key, "complete")) {
            session.complete = std.mem.eql(u8, value, "1");
        } else if (std.mem.eql(u8, key, "next_cursor_sha256")) {
            session.next_cursor_sha256 = value;
            got_cursor = true;
        } else if (std.mem.eql(u8, key, "visits")) {
            session.visits = std.fmt.parseInt(i64, value, 10) catch 0;
        }
    }
    if (!got_store or !got_comp or !got_cursor) return null;
    return session;
}

fn readSession(alloc: Allocator, path: [:0]const u8) ?Session {
    const bytes = readFileAlloc(alloc, path, 1024 * 1024) orelse return null;
    return parseSession(bytes);
}

fn writeSession(alloc: Allocator, path: [:0]const u8, session: *const Session) bool {
    var j = Json.init(alloc);
    // Plain key=value lines; values are stored verbatim and cannot contain a
    // newline (paths/ids/cursors are single tokens in the CLI).
    j.raw("HOLOOPSSESSION1\n");
    j.raw("store=");
    j.raw(session.store);
    j.raw("\ncomp=");
    j.raw(session.comp);
    j.raw("\nmanifest_sha256=");
    j.raw(session.manifest_sha256);
    j.raw("\ncomplete=");
    j.raw(if (session.complete) "1" else "0");
    j.raw("\nnext_cursor_sha256=");
    j.raw(session.next_cursor_sha256);
    j.raw("\nvisits=");
    j.int(session.visits);
    j.raw("\n");
    return writeFileAtomic(alloc, path, j.buf.items);
}

fn cmdTraverse(args: []const [:0]const u8) bool {
    var store_dir: ?[:0]const u8 = null;
    var registry: ?[:0]const u8 = null;
    var comp: ?[:0]const u8 = null;
    var cursor: ?[:0]const u8 = null;
    var session_path: ?[:0]const u8 = null;
    var max_depth: i64 = 64;
    var max_nodes: ?i64 = null;
    var page_nodes: i64 = 0;
    var page_bytes: i64 = 0;
    var restart = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--registry")) {
            registry = takeValue(args, &i, "--registry") orelse return false;
        } else if (std.mem.eql(u8, arg, "--comp")) {
            comp = takeValue(args, &i, "--comp") orelse return false;
        } else if (std.mem.eql(u8, arg, "--cursor")) {
            cursor = takeValue(args, &i, "--cursor") orelse return false;
        } else if (std.mem.eql(u8, arg, "--session")) {
            session_path = takeValue(args, &i, "--session") orelse return false;
        } else if (std.mem.eql(u8, arg, "--max-depth")) {
            const value = takeValue(args, &i, "--max-depth") orelse return false;
            max_depth = std.fmt.parseInt(i64, value, 10) catch return argError("traverse: --max-depth must be an integer", .{});
        } else if (std.mem.eql(u8, arg, "--max-nodes")) {
            const value = takeValue(args, &i, "--max-nodes") orelse return false;
            max_nodes = std.fmt.parseInt(i64, value, 10) catch return argError("traverse: --max-nodes must be an integer", .{});
        } else if (std.mem.eql(u8, arg, "--page-nodes")) {
            const value = takeValue(args, &i, "--page-nodes") orelse return false;
            page_nodes = std.fmt.parseInt(i64, value, 10) catch return argError("traverse: --page-nodes must be an integer", .{});
        } else if (std.mem.eql(u8, arg, "--page-bytes")) {
            const value = takeValue(args, &i, "--page-bytes") orelse return false;
            page_bytes = std.fmt.parseInt(i64, value, 10) catch return argError("traverse: --page-bytes must be an integer", .{});
        } else if (std.mem.eql(u8, arg, "--restart")) {
            restart = true;
        } else if (isFlag(arg)) {
            return argError("traverse: unknown option {s}", .{arg});
        } else if (store_dir == null) {
            store_dir = arg;
        } else {
            return argError("traverse: unexpected argument {s}", .{arg});
        }
    }
    const store_path = store_dir orelse return argError("traverse: <store-dir> is required", .{});
    const reg_dir = registry orelse return argError("traverse: --registry is required", .{});
    const comp_id = comp orelse return argError("traverse: --comp is required", .{});
    if (max_depth < 0) return argError("traverse: --max-depth must be >= 0", .{});
    if (page_nodes < 0 or page_bytes < 0) return argError("traverse: page budgets must be >= 0", .{});
    var store: ?*abi.HoloCompositionStore = null;
    var reg: ?*abi.HoloObjRefRegistry = null;
    var err: [1024]u8 = undefined;
    err[0] = 0;
    var rc = abi.holo_comp_open(store_path.ptr, 0, &store, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("traverse store open", rc, std.mem.span(abi.holo_comp_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_comp_close(store);
    err[0] = 0;
    rc = abi.holo_objref_open(reg_dir.ptr, 0, &reg, eptr(&err), err.len);
    if (rc != 0) {
        apiFail("traverse registry open", rc, std.mem.span(abi.holo_objref_error_name(rc)), &err);
        return false;
    }
    defer abi.holo_objref_close(reg);
    const manifest_path = joinZ(g_alloc, store_path, "/compositions.json") orelse return oom();
    const manifest_bytes = readFileAlloc(g_alloc, manifest_path, MAX_FILE_BYTES) orelse {
        std.debug.print("traverse: cannot read store manifest {s}\n", .{manifest_path});
        return false;
    };
    const manifest_sha = sha256Hex(manifest_bytes);
    const prior_session: ?Session = if (session_path) |sp| readSession(g_alloc, sp) else null;
    const have_cursor = cursor != null and !restart;
    const cursor_sha: [64]u8 = if (cursor) |c| sha256Hex(c) else std.mem.zeroes([64]u8);

    var request = std.mem.zeroes(abi.HoloCompTraverseRequest);
    abi.holo_comp_traverse_request_default(&request);
    request.start = comp_id.ptr;
    request.max_depth = max_depth;
    request.has_max_nodes = if (max_nodes != null) 1 else 0;
    request.max_nodes = if (max_nodes) |v| v else 0;
    request.page_nodes = page_nodes;
    request.page_bytes = page_bytes;
    request.cursor = if (have_cursor) cursor.?.ptr else null;

    var result: abi.HoloCompTraverseResult = std.mem.zeroes(abi.HoloCompTraverseResult);
    err[0] = 0;
    rc = abi.holo_comp_traverse(store.?, reg.?, &request, &result, eptr(&err), err.len);
    var restarted = false;
    var restart_reason: []const u8 = "";
    var session_binding_ok = false;
    if (have_cursor and rc == 206) {
        // A04 rejected the cursor: untrusted/tampered/other-store/stale/no key.
        // Restart from the head; never continue from a rejected cursor.
        abi.holo_comp_traverse_result_clear(&result);
        restarted = true;
        restart_reason = "CURSOR_INVALID";
        request.cursor = null;
        err[0] = 0;
        rc = abi.holo_comp_traverse(store.?, reg.?, &request, &result, eptr(&err), err.len);
    } else if (have_cursor and rc == 0) {
        if (prior_session) |s| {
            session_binding_ok = std.mem.eql(u8, s.store, store_path) and
                std.mem.eql(u8, s.comp, comp_id) and
                !s.complete and
                std.mem.eql(u8, s.next_cursor_sha256, &cursor_sha);
        }
        if (!session_binding_ok) {
            // HMAC-valid but not the cursor this CLI session issued for the
            // previous page (replay / forward jump / other session / no
            // session). Discard and restart from the head to keep page order.
            abi.holo_comp_traverse_result_clear(&result);
            restarted = true;
            restart_reason = if (prior_session != null) "session_mismatch" else "no_session";
            request.cursor = null;
            err[0] = 0;
            rc = abi.holo_comp_traverse(store.?, reg.?, &request, &result, eptr(&err), err.len);
        }
    } else if (restart and cursor != null) {
        restarted = true;
        restart_reason = "restart_requested";
    }

    const cursor_invalid = rc == 206;
    // K1 section 8.4: a traversal that reached an enhanced-image object must
    // not report it as readable when its derivation record/edges are
    // incomplete.  This runs before any session file is written.
    if (rc == 0 and result.outcome != 4) {
        if (validateOccurrenceSet(reg.?, store.?, result.occurrences, result.occurrence_count)) |chk| {
            const code: c_int = if (chk.code != 0) chk.code else 60;
            const detail = g_alloc.dupe(u8, chk.detail) catch "enhanced-image derivation record is incomplete";
            abi.holo_comp_traverse_result_clear(&result);
            return emitReadRejected("traverse", "rejected", code, std.mem.span(abi.holo_objref_error_name(code)), detail);
        }
    }
    const error_code: c_int = if (result.err_code != 0) result.err_code else rc;
    const outcome_name = std.mem.span(abi.holo_comp_outcome_name(result.outcome));
    var j = Json.init(g_alloc);
    j.raw("{");
    var f = Fields{ .j = &j };
    f.str("format", RESP_FORMAT);
    f.str("op", "traverse");
    f.str("composition", comp_id);
    f.str("outcome", outcome_name);
    f.int("error", error_code);
    f.str("error_name", if (cs(&result.error_name).len > 0) cs(&result.error_name) else std.mem.span(abi.holo_comp_error_name(error_code)));
    f.str("error_detail", cs(&result.error_detail));
    f.boolean("complete", result.complete != 0);
    f.boolean("has_more", result.has_more != 0);
    f.int("visits", result.visits);
    f.int("max_depth", result.max_depth);
    f.boolean("has_max_nodes", result.has_max_nodes != 0);
    f.int("max_nodes", result.max_nodes);
    f.boolean("cycle_found", result.cycle_found != 0);
    f.str("cycle_path", if (result.cycle_path) |p| std.mem.span(p) else "");
    f.int("budget_kind", result.budget_kind);
    f.int("occurrence_count", result.occurrence_count);
    f.boolean("restarted", restarted);
    f.str("restart_reason", restart_reason);
    f.str("session", if (session_path) |sp| sp else "");
    f.key("duplicate_reaches");
    j.raw("[");
    if (result.duplicate_reaches) |dups| {
        var di: usize = 0;
        while (di < result.duplicate_reach_count) : (di += 1) {
            if (di > 0) j.raw(",");
            if (dups[di]) |p| j.string(std.mem.span(p)) else j.raw("null");
        }
    }
    j.raw("]");
    f.key("missing_optional");
    writeMissingOptional(&j, result.missing_optional_count, result.missing_optional);
    f.key("occurrences");
    j.raw("[");
    if (result.occurrences) |occs| {
        var oi: usize = 0;
        while (oi < result.occurrence_count) : (oi += 1) {
            if (oi > 0) j.raw(",");
            writeOccurrence(&j, &occs[oi]);
        }
    }
    j.raw("]");

    var session_written = false;
    var next_cursor_text: []const u8 = "";
    var next_cursor_sha: [64]u8 = undefined;
    @memset(&next_cursor_sha, 0);
    var ok = rc == 0 and result.outcome != 4;

    if (rc == 0) {
        const has_more = result.has_more != 0;
        const next_raw: []const u8 = if (result.next_cursor) |p| std.mem.span(p) else "";
        if (has_more and next_raw.len > 0) {
            next_cursor_sha = sha256Hex(next_raw);
            if (session_path) |sp| {
                const new_session = Session{
                    .store = store_path,
                    .comp = comp_id,
                    .manifest_sha256 = &manifest_sha,
                    .complete = false,
                    .next_cursor_sha256 = &next_cursor_sha,
                    .visits = result.visits,
                };
                if (!writeSession(g_alloc, sp, &new_session)) {
                    std.debug.print("traverse: cannot write session {s}\n", .{sp});
                    ok = false;
                } else {
                    session_written = true;
                    next_cursor_text = next_raw;
                }
            } else {
                f.str("session_required", "true");
                f.raw("hint", "\"pagination needs --session so the CLI can enforce page order; rerun with --session <file> (or drop --page-nodes/--page-bytes for a full traversal)\"");
                j.raw("}");
                emitResponse(j.buf.items);
                std.debug.print("traverse: pagination requires --session <file> (page order cannot be enforced without it)\n", .{});
                abi.holo_comp_traverse_result_clear(&result);
                return false;
            }
        } else if (!has_more and session_path != null) {
            const new_session = Session{
                .store = store_path,
                .comp = comp_id,
                .manifest_sha256 = &manifest_sha,
                .complete = true,
                .next_cursor_sha256 = "none",
                .visits = result.visits,
            };
            session_written = writeSession(g_alloc, session_path.?, &new_session);
        }
    }
    f.str("next_cursor", next_cursor_text);
    f.str("cursor_sha256", if (next_cursor_text.len > 0) &next_cursor_sha else "");
    f.boolean("session_written", session_written);
    if (result.has_more != 0) {
        f.raw("page_hint", "\"A04 cursor continuation re-validates the DFS prefix per call; prefer larger pages (e.g. --page-nodes 64+) for large graphs. --page-nodes 1 over long chains is superlinear.\"");
    }
    j.raw("}");
    emitResponse(j.buf.items);
    if (rc != 0) {
        std.debug.print("traverse failed ({d} {s}): {s}\n", .{ error_code, std.mem.span(abi.holo_comp_error_name(error_code)), if (cs(&result.error_detail).len > 0) cs(&result.error_detail) else std.mem.sliceTo(&err, 0) });
        if (cursor_invalid and restarted) {
            std.debug.print("traverse: CURSOR_INVALID; traversal restarted from the head but could not proceed (missing/invalid cursor.key or mismatched request)\n", .{});
        } else if (cursor_invalid) {
            std.debug.print("traverse: CURSOR_INVALID; no usable cursor.key in the store - rerun without --page-nodes/--page-bytes for a full traversal\n", .{});
        }
        abi.holo_comp_traverse_result_clear(&result);
        return false;
    }
    abi.holo_comp_traverse_result_clear(&result);
    if (!ok) {
        std.debug.print("traverse: outcome {s} ({d} {s})\n", .{ outcome_name, error_code, std.mem.span(abi.holo_comp_error_name(error_code)) });
        return false;
    }
    return true;
}

// ===========================================================================
// Dispatch
// ===========================================================================

pub fn run(items: []const [:0]const u8, io: std.Io) bool {
    g_io = io;
    g_alloc = std.heap.page_allocator;
    if (items.len < 3) {
        std.debug.print("{s}", .{OBJECT_USAGE});
        return false;
    }
    const sub = items[2];
    const args = items[3..];
    if (std.mem.eql(u8, sub, "help") or std.mem.eql(u8, sub, "--help") or std.mem.eql(u8, sub, "-h")) {
        std.debug.print("{s}", .{OBJECT_USAGE});
        return true;
    }
    if (std.mem.eql(u8, sub, "registry-init")) return cmdRegistryInit(args);
    if (std.mem.eql(u8, sub, "add-repo")) return cmdAddRepo(args);
    if (std.mem.eql(u8, sub, "add-snapshot")) return cmdAddSnapshot(args);
    if (std.mem.eql(u8, sub, "register-file")) return cmdRegisterFile(args);
    if (std.mem.eql(u8, sub, "map-register")) return cmdMapRegister(args);
    if (std.mem.eql(u8, sub, "locate")) return cmdLocate(args);
    if (std.mem.eql(u8, sub, "import-image")) return cmdImportImage(args);
    if (std.mem.eql(u8, sub, "call-plugin")) return cmdCallPlugin(args);
    if (std.mem.eql(u8, sub, "show")) return cmdShow(args);
    if (std.mem.eql(u8, sub, "provenance")) return cmdProvenance(args);
    if (std.mem.eql(u8, sub, "ops")) return cmdOps(args);
    if (std.mem.eql(u8, sub, "stats")) return cmdStats(args);
    if (std.mem.eql(u8, sub, "comp-init")) return cmdCompInit(args);
    if (std.mem.eql(u8, sub, "comp-put")) return cmdCompJsonPut(args, true);
    if (std.mem.eql(u8, sub, "dep-put")) return cmdCompJsonPut(args, false);
    if (std.mem.eql(u8, sub, "compose")) return cmdCompose(args);
    if (std.mem.eql(u8, sub, "traverse")) return cmdTraverse(args);
    std.debug.print("object: unknown subcommand {s}\n{s}", .{ sub, OBJECT_USAGE });
    return false;
}
