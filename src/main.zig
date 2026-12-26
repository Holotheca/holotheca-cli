// SPDX-License-Identifier: Apache-2.0
// Holotheca CLI: thin shell over the C core. Plugins are loaded at runtime.

const std = @import("std");
const recmod = @import("records.zig");
const object_actions = @import("object_actions.zig");
const volume_commands = @import("volume_commands.zig");
const history_commands = @import("history_commands.zig");
const release_commands = @import("release_commands.zig");
const bundle_commands = @import("bundle_commands.zig");
const pilot_commands = @import("pilot_commands.zig");
// The CLI shares the SDK's byte-order primitives with the plugins, so the
// argument encoding and the result decoding cannot drift. Nothing from the
// plugin ABI is linked: plugins stay runtime-loaded through the core C API.
const sdk = @import("holo_sdk");

extern fn holo_registry_new() ?*anyopaque;
extern fn holo_registry_free(registry: ?*anyopaque) void;
extern fn holo_registry_set_unit_root(registry: ?*anyopaque, root: [*:0]const u8) c_int;
extern fn holo_registry_add(registry: ?*anyopaque, path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_registry_count(registry: ?*anyopaque) c_int;
extern fn holo_registry_is_trusted(registry: ?*anyopaque) c_int;
extern fn holo_registry_describe(registry: ?*anyopaque, index: c_int) ?[*:0]const u8;
extern fn holo_registry_call(
    registry: ?*anyopaque,
    index: c_int,
    op: [*:0]const u8,
    args: ?[*]const u8,
    args_len: usize,
    out: *?[*]u8,
    out_len: *usize,
    error_out: [*]u8,
    error_len: usize,
) c_int;
extern fn holo_registry_call_checked(
    registry: ?*anyopaque,
    index: c_int,
    op: [*:0]const u8,
    required_capability: ?[*:0]const u8,
    args: ?[*]const u8,
    args_len: usize,
    out: ?*?[*]u8,
    out_len: *usize,
    error_out: [*]u8,
    error_len: usize,
) c_int;
extern fn holo_registry_select(
    registry: ?*anyopaque,
    capability: [*:0]const u8,
    error_out: [*]u8,
    error_len: usize,
) c_int;
extern fn holo_registry_free_response(response: ?[*]u8) void;

extern fn holo_fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern fn remove(path: [*:0]const u8) c_int;
extern fn holo_file_replace(from: [*:0]const u8, to: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn fseek(stream: ?*anyopaque, offset: c_long, whence: c_int) c_int;
extern fn ftell(stream: ?*anyopaque) c_long;
extern fn fread(ptr: [*]u8, size: usize, count: usize, stream: ?*anyopaque) usize;
extern fn fclose(stream: ?*anyopaque) c_int;
extern fn holo_bundle_io_stats_begin() c_int;
extern fn holo_bundle_io_stats_end() void;
extern fn holo_sources_search_json(manifest_path: [*:0]const u8, query: [*:0]const u8,
    text_profile: c_int, tradsimpl_dict: ?[*:0]const u8, fuzzy_threshold: c_int,
    top_k: c_int, offset: c_int, page_token: ?[*:0]const u8, allow_partial: c_int,
    group_by_content: c_int, max_handles: c_int, max_steps: c_longlong,
    timeout_ms: c_longlong, out_json: *?[*:0]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_sources_search_cached_json(manifest_path: [*:0]const u8, query: [*:0]const u8,
    text_profile: c_int, tradsimpl_dict: ?[*:0]const u8, fuzzy_threshold: c_int,
    top_k: c_int, offset: c_int, page_token: ?[*:0]const u8, allow_partial: c_int,
    group_by_content: c_int, max_handles: c_int, max_steps: c_longlong,
    timeout_ms: c_longlong, cache_dir: ?[*:0]const u8,
    out_json: *?[*:0]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_sources_free(p: ?[*:0]u8) void;
const SourcesCancelFn = *const fn (?*anyopaque) callconv(.c) c_int;
extern fn holo_sources_set_cancel_callback(cb: ?SourcesCancelFn, ctx: ?*anyopaque) void;
extern fn holo_synonyms_search_json(bundle_path: [*:0]const u8, table: [*:0]const u8,
    column: [*:0]const u8, query: [*:0]const u8, dict_path: [*:0]const u8, domain: [*:0]const u8,
    profile: c_int, all_terms: c_int, max_per_term: c_int, max_total: c_int, top_k: c_int,
    out_json: *?[*:0]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_synonyms_free(p: ?[*:0]u8) void;
extern fn holo_pinyin_search_json(bundle_path: [*:0]const u8, table: [*:0]const u8,
    column: [*:0]const u8, query: [*:0]const u8, table_path: [*:0]const u8,
    input_mode: [*:0]const u8, tone_mode: [*:0]const u8, top_k: c_int,
    out_json: *?[*:0]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_pinyin_free(p: ?[*:0]u8) void;
extern fn holo_pinyin_terms_search_json(bundle_path: [*:0]const u8, table: [*:0]const u8,
    column: [*:0]const u8, query: [*:0]const u8, terms: [*]const u8, terms_len: usize,
    top_k: c_int, out_json: *?[*:0]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_pinyin_plugin_search_json(bundle_path: [*:0]const u8, table: [*:0]const u8,
    column: [*:0]const u8, query: [*:0]const u8, table_path: [*:0]const u8,
    input_mode: [*:0]const u8, tone_mode: [*:0]const u8,
    plugin_terms: [*]const u8, plugin_terms_len: usize, top_k: c_int,
    out_json: *?[*:0]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_synonyms_terms_search_json(bundle_path: [*:0]const u8, table: [*:0]const u8,
    column: [*:0]const u8, query: [*:0]const u8, domain: [*:0]const u8,
    terms: [*]const u8, terms_len: usize, profile: c_int, all_terms: c_int, detailed: c_int, table_sha256: [*:0]const u8, top_k: c_int,
    out_json: *?[*:0]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_synonym_normalize_utf8(in: [*]const u8, len: usize, profile: c_int,
    out: *?[*]u8, out_len: *usize, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_synonym_normalize_tsv(in: [*]const u8, len: usize, profile: c_int,
    out: *?[*]u8, out_len: *usize, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_synonym_bytes_free(p: ?*anyopaque) void;
const HoloSemanticCosineFn = *const fn ([*]const f64, [*]const f64, c_int, ?*anyopaque) callconv(.c) f64;
extern fn holo_semantic_search_json(index_path: [*:0]const u8, query_vec: [*:0]const u8,
    channel: [*:0]const u8, top_k: c_int, offset: c_int, k_const: c_int,
    allow_lexical_fallback: c_int, out_json: *?[*:0]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_semantic_search_plugin_json(index_path: [*:0]const u8, query_vec: [*:0]const u8,
    channel: [*:0]const u8, top_k: c_int, offset: c_int, k_const: c_int,
    allow_lexical_fallback: c_int, cosine_fn: HoloSemanticCosineFn, cosine_ctx: ?*anyopaque,
    out_json: *?[*:0]u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_semantic_free(p: ?[*:0]u8) void;

const SEEK_SET: c_int = 0;
const SEEK_END: c_int = 2;
const MAX_REQUEST_BYTES: usize = 1024 * 1024;

fn allocSentinel(allocator: std.mem.Allocator, text: []const u8) ?[:0]u8 {
    const buffer = allocator.allocSentinel(u8, text.len, 0) catch return null;
    @memcpy(buffer[0..text.len], text);
    return buffer;
}

fn isZimPath(path: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(path, ".zim") or
        std.ascii.endsWithIgnoreCase(path, ".zimaa");
}

// Mirrors the legacy Store SQL lexer's leading keyword check: skip ASCII
// whitespace, then match EXPLAIN case-insensitively at a word boundary.
fn legacySqlStartsWithExplain(sql: []const u8) bool {
    var at: usize = 0;
    while (at < sql.len) : (at += 1) {
        const c = sql[at];
        if (c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 11 or c == 12) continue;
        break;
    }
    const keyword = "explain";
    if (sql.len - at < keyword.len) return false;
    for (keyword, 0..) |want, offset| {
        var c = sql[at + offset];
        if (c >= 'A' and c <= 'Z') c += 'a' - 'A';
        if (c != want) return false;
    }
    const end = at + keyword.len;
    if (end < sql.len) {
        const next = sql[end];
        if ((next >= 'a' and next <= 'z') or
            (next >= 'A' and next <= 'Z') or
            (next >= '0' and next <= '9') or
            next == '_' or next >= 0x80)
        {
            return false;
        }
    }
    return true;
}

// A logical `name.zim` path is a regular file when the archive is single-file.
// For a split archive it may not exist while `name.zimaa` does; the optional
// ZIM driver performs the actual multipart open.
fn querySourceKind(path: [:0]const u8) c_int {
    const kind = holo_query_path_kind(path.ptr);
    if (kind == 0 and std.ascii.endsWithIgnoreCase(path, ".zim")) {
        const allocator = std.heap.page_allocator;
        const joined = std.fmt.allocPrint(allocator, "{s}aa", .{path[0..path.len]}) catch return kind;
        defer allocator.free(joined);
        const sentinel = allocSentinel(allocator, joined) orelse return kind;
        defer allocator.free(sentinel);
        if (holo_query_path_kind(sentinel.ptr) == 1) return 1;
    }
    return kind;
}

fn readFileBytes(allocator: std.mem.Allocator, path: [:0]const u8) ?[]u8 {
    return readFileBytesLimited(allocator, path, MAX_REQUEST_BYTES);
}

fn readFileBytesLimited(allocator: std.mem.Allocator, path: [:0]const u8, limit: usize) ?[]u8 {
    const handle = holo_fopen(path.ptr, "rb") orelse return null;
    defer _ = fclose(handle);
    if (fseek(handle, 0, SEEK_END) != 0) return null;
    const size = ftell(handle);
    if (size < 0 or @as(usize, @intCast(size)) > limit) return null;
    if (fseek(handle, 0, SEEK_SET) != 0) return null;
    const buffer = allocator.alloc(u8, @intCast(size)) catch return null;
    const read = fread(buffer.ptr, 1, buffer.len, handle);
    if (read != buffer.len) {
        allocator.free(buffer);
        return null;
    }
    return buffer;
}
extern fn holo_registry_open_unit(registry: ?*anyopaque, unit_root: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_registry_unit_id(registry: ?*anyopaque) ?[*:0]const u8;
extern fn holo_registry_unit_driver(registry: ?*anyopaque) ?[*:0]const u8;
extern fn holo_registry_unit_generation(registry: ?*anyopaque) ?[*:0]const u8;
extern fn holo_registry_unit_manifest(registry: ?*anyopaque) ?[*:0]const u8;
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

extern fn holo_registry_absent(registry: ?*anyopaque, index: c_int, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_registry_plugin_absent_count(registry: ?*anyopaque, index: c_int) usize;
extern fn holo_registry_plugin_absent(registry: ?*anyopaque, index: c_int, absent_index: usize) ?[*:0]const u8;
extern fn holo_registry_plugin_absent_verified(registry: ?*anyopaque, index: c_int) c_int;
extern fn holo_registry_plugin_effective_count(registry: ?*anyopaque, index: c_int) usize;
extern fn holo_registry_plugin_effective(registry: ?*anyopaque, index: c_int, effective_index: usize) ?[*:0]const u8;
extern fn holo_registry_probe(registry: ?*anyopaque, index: c_int, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_registry_plugin_observed_count(registry: ?*anyopaque, index: c_int) usize;
extern fn holo_registry_plugin_observed(registry: ?*anyopaque, index: c_int, observed_index: usize) ?[*:0]const u8;
extern fn holo_validate_plugin_manifest_file(path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_validate_unit_manifest_file(path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_registry_load_lock(registry: ?*anyopaque, lock_path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_registry_set_public_key(registry: ?*anyopaque, key: [*]const u8) c_int;
extern fn holo_sig_sign_file(secret_key: [*]const u8, file: [*:0]const u8) c_int;
extern fn holo_ed25519_public_key(secret_key: [*]const u8, out_public: [*]u8) c_int;
extern fn holo_ed25519_sign(secret_key: [*]const u8, message: [*]const u8, message_len: usize, out_signature: [*]u8) c_int;
const HoloChunkEntry = extern struct {
    path: [*:0]const u8,
    data: [*]const u8,
    len: usize,
};

extern fn holo_chunk_write(chunk_path: [*:0]const u8, entries: [*]const HoloChunkEntry, count: usize, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_chunk_verify(chunk_path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_chunk_read_at(chunk_path: [*:0]const u8, offset: usize, len: usize, data_out: *?[*]u8, out_len: *usize, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_sha256_hex(data: [*]const u8, len: usize, out_hex: [*]u8) void;

extern fn holo_table_open(path: [*:0]const u8, error_out: [*]u8, error_len: usize) ?*anyopaque;
extern fn holo_table_rows(table: ?*anyopaque) usize;
extern fn holo_table_free(table: ?*anyopaque) void;

extern fn holo_store_open(dir: [*:0]const u8, error_out: [*]u8, error_len: usize) ?*anyopaque;
extern fn holo_store_free(store: ?*anyopaque) void;
extern fn holo_store_node_count(store: ?*anyopaque) usize;
extern fn holo_store_edge_count(store: ?*anyopaque) usize;
extern fn holo_store_node_id(store: ?*anyopaque, index: usize) ?[*:0]const u8;
extern fn holo_store_find_id(store: ?*anyopaque, id: [*:0]const u8) c_long;
extern fn holo_store_prop_string(store: ?*anyopaque, index: usize, key: [*:0]const u8) ?[*:0]const u8;
extern fn holo_store_build_index(dir: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_store_has_index(store: ?*anyopaque) c_int;
extern fn holo_store_has_edge_index(store: ?*anyopaque) c_int;
extern fn holo_store_has_edge_prop_index(store: ?*anyopaque) c_int;
extern fn holo_store_has_type_index(store: ?*anyopaque) c_int;
extern fn holo_store_build_text_index(dir: [*:0]const u8, key: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_store_has_text_index(store: ?*anyopaque) c_int;
extern fn holo_store_text_index_state(store: ?*anyopaque) c_int;
extern fn holo_store_match_ex(store: ?*anyopaque, query: [*:0]const u8, out: ?[*]usize, offsets: ?[*]usize, cap: usize, status: *c_int) usize;
extern fn holo_store_match_phrase_ex(store: ?*anyopaque, query: [*:0]const u8, gap: usize, out: ?[*]usize, offsets: ?[*]usize, scores: ?[*]f64, cap: usize, status: *c_int) usize;
extern fn holo_store_edge_prop_string(store: ?*anyopaque, src: [*:0]const u8, label: [*:0]const u8, dst: [*:0]const u8, key: [*:0]const u8) ?[*:0]const u8;
extern fn holo_sql_run(store: ?*anyopaque, sql: [*:0]const u8, out: [*]u8, out_cap: usize, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_sql_run_with_tables(store: ?*anyopaque, tables: ?*anyopaque, sql: [*:0]const u8, out: [*]u8, out_cap: usize, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_sql_tables_open(store: ?*anyopaque, units_dir: [*:0]const u8, error_out: [*]u8, error_len: usize) ?*anyopaque;
extern fn holo_sql_tables_free(tables: ?*anyopaque) void;
extern fn holo_sql_cursor_open(store: ?*anyopaque, tables: ?*anyopaque, sql: [*:0]const u8, error_out: [*]u8, error_len: usize) ?*anyopaque;
extern fn holo_sql_cursor_next(cursor: ?*anyopaque, out: [*]u8, out_cap: usize, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_sql_cursor_close(cursor: ?*anyopaque) void;
extern fn holo_query_catalog_new() ?*anyopaque;
extern fn holo_query_catalog_free(catalog: ?*anyopaque) void;
extern fn holo_query_catalog_add_bundle(catalog: ?*anyopaque, alias: ?[*:0]const u8, path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_query_catalog_add_csv(catalog: ?*anyopaque, alias: ?[*:0]const u8, table_name: ?[*:0]const u8, path: [*:0]const u8, delimiter: u8, has_header: c_int, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_query_catalog_add_json(catalog: ?*anyopaque, alias: ?[*:0]const u8, table_name: ?[*:0]const u8, path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_query_catalog_add_store(catalog: ?*anyopaque, alias: ?[*:0]const u8, dir: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_query_open(catalog: ?*anyopaque, sql: [*:0]const u8, error_out: [*]u8, error_len: usize) ?*anyopaque;
extern fn holo_query_next(cursor: ?*anyopaque, out: [*]u8, out_cap: usize, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_query_close(cursor: ?*anyopaque) void;
extern fn holo_query_is_explain(cursor: ?*anyopaque) c_int;
extern fn holo_query_rows_scanned(cursor: ?*anyopaque) usize;
extern fn holo_query_scan_budget_hit(cursor: ?*anyopaque) c_int;
extern fn holo_query_open_ex(catalog: ?*anyopaque, sql: [*:0]const u8, flags: c_uint, error_out: [*]u8, error_len: usize) ?*anyopaque;
const QueryOptions = extern struct {
    flags: c_uint,
    memory_limit_bytes: usize,
    temp_dir: ?[*:0]const u8,
    hash_memory_limit_bytes: usize,
    text_profile: c_int,
    tradsimpl_dict: ?[*:0]const u8,
};
const QueryOptionsV2 = extern struct {
    base: QueryOptions,
    struct_size: usize,
    max_scan_rows: usize,
};
extern fn holo_query_open_options(catalog: ?*anyopaque, sql: [*:0]const u8, options: *const QueryOptions, error_out: [*]u8, error_len: usize) ?*anyopaque;
extern fn holo_query_open_options_v2(catalog: ?*anyopaque, sql: [*:0]const u8, options: *const QueryOptionsV2, error_out: [*]u8, error_len: usize) ?*anyopaque;
extern fn holo_query_catalog_add_virtual(catalog: ?*anyopaque, alias: ?[*:0]const u8, definition: *const anyopaque, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_query_path_kind(path: [*:0]const u8) c_int;

// Optional ZIM driver ABI 2 (dynamic library; not linked into this executable).
const ZimDriverHost = extern struct {
    abi: u32,
    catalog_add_virtual: ?*const fn (?*anyopaque, ?*anyopaque, ?[*:0]const u8, *const anyopaque, ?[*]u8, usize) callconv(.c) c_int,
};
const ZimDriverRegister = *const fn (u32, *const ZimDriverHost, ?*anyopaque, ?*anyopaque, [*:0]const u8, ?[*:0]const u8, *?*anyopaque, [*]u8, usize) callconv(.c) c_int;
const ZimDriverClose = *const fn (?*anyopaque) callconv(.c) void;
const ZimDriverSetSearch = *const fn (?[*:0]const u8, ?[*:0]const u8, c_int) callconv(.c) void;
const ZimDriverSetSearchPage = *const fn (?[*:0]const u8, ?[*:0]const u8, c_int, c_int) callconv(.c) void;

extern "kernel32" fn LoadLibraryW(lpLibFileName: [*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(hModule: ?*anyopaque, lpProcName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn FreeLibrary(hModule: ?*anyopaque) callconv(.winapi) c_int;

// Minimal cross-platform dynamic-library wrapper.  Zig 0.17's std.DynLib
// does not implement Windows, so Windows uses kernel32 directly.
const ZimLib = struct {
    win_handle: ?*anyopaque = null,
    dyn: ?std.DynLib = null,

    fn open(allocator: std.mem.Allocator, path: []const u8) !ZimLib {
        if (builtin.os.tag == .windows) {
            const wide = try std.unicode.utf8ToUtf16LeAllocZ(allocator, path);
            defer allocator.free(wide);
            const h = LoadLibraryW(wide.ptr) orelse return error.FileNotFound;
            return .{ .win_handle = h };
        } else {
            return .{ .dyn = try std.DynLib.open(path) };
        }
    }

    fn lookup(self: *ZimLib, comptime T: type, name: [:0]const u8) ?T {
        if (builtin.os.tag == .windows) {
            const p = GetProcAddress(self.win_handle, name.ptr) orelse return null;
            return @ptrCast(@alignCast(p));
        } else {
            if (self.dyn) |*d| return d.lookup(T, name);
            return null;
        }
    }

    fn close(self: *ZimLib) void {
        if (builtin.os.tag == .windows) {
            if (self.win_handle) |h| {
                _ = FreeLibrary(h);
            }
            self.win_handle = null;
        } else {
            if (self.dyn) |*d| d.close();
            self.dyn = null;
        }
    }
};

fn zimHostAddVirtual(host_ctx: ?*anyopaque, catalog: ?*anyopaque, alias: ?[*:0]const u8, definition: *const anyopaque, error_out: ?[*]u8, error_len: usize) callconv(.c) c_int {
    _ = host_ctx;
    const errp = error_out orelse return -1;
    return holo_query_catalog_add_virtual(catalog, alias, definition, errp, error_len);
}

fn defaultZimDriverName() [:0]const u8 {
    if (builtin.os.tag == .windows) return "holotheca-zim-driver.dll";
    if (builtin.os.tag == .macos or builtin.os.tag == .ios) return "libholotheca-zim-driver.dylib";
    return "libholotheca-zim-driver.so";
}

// Holds the optional ZIM shared library and every archive handle registered
// into one query catalog.  Callers must free the catalog before deinit().
const ZimRuntime = struct {
    allocator: std.mem.Allocator,
    lib: ?ZimLib = null,
    register_fn: ?ZimDriverRegister = null,
    close_fn: ?ZimDriverClose = null,
    set_search_fn: ?ZimDriverSetSearch = null,
    set_search_page_fn: ?ZimDriverSetSearchPage = null,
    search_query: ?[]const u8 = null,
    search_adapter: ?[]const u8 = null,
    search_limit: c_int = 20,
    search_offset: c_int = 0,
    handles: std.ArrayList(*anyopaque) = .empty,

    fn ensureLoaded(self: *ZimRuntime, hint: ?[]const u8) bool {
        if (self.lib != null) return true;
        const driver_path = hint orelse defaultZimDriverName();
        self.lib = ZimLib.open(self.allocator, driver_path) catch {
            std.debug.print("sql: optional ZIM driver library not found ({s}); build holotheca-zim-driver and install it beside holotheca, or pass --zim-driver PATH\n", .{driver_path});
            return false;
        };
        if (self.lib) |*lib| {
            self.register_fn = lib.lookup(ZimDriverRegister, "holo_zim_driver_register");
            self.close_fn = lib.lookup(ZimDriverClose, "holo_zim_driver_close");
            self.set_search_fn = lib.lookup(ZimDriverSetSearch, "holo_zim_driver_set_search");
            self.set_search_page_fn = lib.lookup(ZimDriverSetSearchPage, "holo_zim_driver_set_search_page");
        }
        if (self.register_fn == null or self.close_fn == null) {
            std.debug.print("sql: ZIM driver library is missing holo_zim_driver_register or holo_zim_driver_close\n", .{});
            return false;
        }
        return true;
    }

    fn register(self: *ZimRuntime, catalog: ?*anyopaque, path: [*:0]const u8, alias: ?[*:0]const u8, hint: ?[]const u8) bool {
        if (!self.ensureLoaded(hint)) return false;
        if (self.search_query) |query| {
            if (self.set_search_fn == null and self.set_search_page_fn == null) {
                std.debug.print("sql: --zim-search requires a ZIM driver with optional search support (holo_zim_driver_set_search)\n", .{});
                return false;
            }
            if (self.search_offset > 0 and self.set_search_page_fn == null) {
                std.debug.print("sql: --zim-search-offset requires a newer ZIM driver with holo_zim_driver_set_search_page\n", .{});
                return false;
            }
            const query_z = allocSentinel(self.allocator, query) orelse return false;
            defer self.allocator.free(query_z);
            var adapter_z: ?[:0]u8 = null;
            defer if (adapter_z) |a| self.allocator.free(a);
            if (self.search_adapter) |adapter| {
                adapter_z = allocSentinel(self.allocator, adapter) orelse return false;
            }
            if (self.set_search_page_fn) |set_page| {
                set_page(query_z.ptr, if (adapter_z) |a| a.ptr else null,
                         self.search_limit, self.search_offset);
            } else {
                self.set_search_fn.?(query_z.ptr, if (adapter_z) |a| a.ptr else null, self.search_limit);
            }
        } else if (self.search_adapter != null) {
            std.debug.print("sql: --zim-xapian-adapter requires --zim-search\n", .{});
            return false;
        }
        var host = ZimDriverHost{ .abi = 2, .catalog_add_virtual = &zimHostAddVirtual };
        var handle: ?*anyopaque = null;
        var zerr: [1024]u8 = undefined;
        zerr[0] = 0;
        const rc = self.register_fn.?(2, &host, null, catalog, path, alias, &handle, &zerr, zerr.len);
        if (handle) |h| {
            self.handles.append(self.allocator, h) catch {
                std.debug.print("sql: out of memory tracking ZIM handle\n", .{});
                return false;
            };
        }
        if (rc != 0) {
            std.debug.print("sql: ZIM driver: {s}\n", .{std.mem.sliceTo(&zerr, 0)});
            return false;
        }
        return true;
    }

    fn deinit(self: *ZimRuntime) void {
        for (self.handles.items) |h| {
            if (self.close_fn) |close_fn| close_fn(h);
        }
        self.handles.deinit(self.allocator);
        if (self.lib) |*lib| lib.close();
        self.lib = null;
    }
};

const HoloAlignResult = extern struct {
    start: usize,
    end: usize,
    ratio: u32,
    status: c_int,
};
extern fn holo_align(haystack: [*:0]const u8, needle: [*:0]const u8, min_ratio: c_uint, out: *HoloAlignResult) c_int;
extern fn holo_store_find_prop(store: ?*anyopaque, key: [*:0]const u8, value: [*:0]const u8, out: ?[*]usize, cap: usize) usize;
extern fn holo_sig_verify_file(public_key: [*]const u8, file: [*:0]const u8) c_int;

var g_public_key: ?[32]u8 = null;
var g_allow_unsigned = false;

// Responses go to stdout (pipeable); diagnostics stay on stderr.
var g_io: std.Io = undefined;
var g_output_failed = false;

fn emitRaw(text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(g_io, text) catch {
        g_output_failed = true;
    };
}

fn sqlOutputOk() bool {
    if (!g_output_failed) return true;
    std.debug.print("sql: output write failed\n", .{});
    return false;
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
        \\  holotheca probe <unit-root> <plugin.dll>...|<plugins.lock>
        \\  holotheca select <unit-root> <plugin.dll>...|<plugins.lock> --cap <capability>
        \\  holotheca assert <unit-root> <plugin.dll>...|<plugins.lock>   (experimental, ADR-0013)
        \\  holotheca validate <plugin|unit> <manifest.json>
        \\  holotheca lock <plugins.lock>
        \\  holotheca inspect <plugin.dll>
        \\  holotheca switch <unit-root> <generation>
        \\  holotheca verify <unit-root>
        \\  holotheca level <unit-root> [plugin.dll|plugins.lock]...
        \\  holotheca pack <unit-root> <out.holo> [--zip64]
        \\  holotheca unpack <file.holo> <dest-dir>
        \\  holotheca plugins <plugin.dll>...
        \\  holotheca query <plugin.dll> <unit-root> <json-request|@file> [--require <capability>]
        \\  holotheca stream <plugin.dll> <unit-root> <json-request|@file> [--require <cap>]
        \\                  [--max-chunks <n>] [--records]   (raw bytes to stdout)
        \\  holotheca pubkey <secret-key-hex>
        \\  holotheca sign <secret-key-hex> <file>
        \\  holotheca sign-hex <secret-key-hex> <file>   (prints the 128-hex signature)
        \\  holotheca holoset-pack <root> <files-list> <out.holoset> [--max-file-size <bytes>]
        \\  holotheca holoset-verify <manifest.holoset>
        \\  holotheca holoset-cat <manifest.holoset> <object> [--out <file>]
        \\  holotheca holoset-gc <manifest.holoset> [--apply]
        \\  holotheca table-stat <file.csv>
        \\  holotheca store-stat <store-dir>
        \\  holotheca store-query [--phrase] <store-dir> <query>
        \\  holotheca store-find <store-dir> <key> <value>
        \\  holotheca store-index <store-dir>
        \\  holotheca store-text-index <store-dir> [property]
        \\  holotheca snapshot import <source-dir> <root-dir>
        \\  holotheca snapshot current <root-dir>
        \\  holotheca snapshot list <root-dir>
        \\  holotheca snapshot verify <root-dir> [generation]
        \\  holotheca snapshot rebuild-index <root-dir>
        \\  holotheca snapshot rollback <root-dir> <generation>
        \\  holotheca snapshot reclaim <root-dir> [generation]
        \\  holotheca snapshot retain|unretain <root-dir> <generation>
        \\  holotheca store-prop <store-dir> <id> <key>
        \\  holotheca store-edge-prop <store-dir> <src> <label> <dst> <key>
        \\  holotheca sql <store-dir> [--units <dir>] "SELECT ... FROM nodes|<table> ..."
        \\  holotheca sql <file.holobundle|file.csv|file.tsv|file.json|file.jsonl|file.zim|file.zimaa> [--lines] [--attach a=path] [--abort-after N] [--evidence] [--memory-limit BYTES] [--hash-memory-limit BYTES] [--temp-dir DIR] [--zim-driver PATH] "SELECT ..."
        \\  holotheca align <haystack-file> <needle> [--min <bp>]
        \\  holotheca verify-sig <public-key-hex> <file>
        \\  holotheca object <subcommand> ...   (A05 region image, composition, import, single plugin call)
        \\  holotheca object help               (full A05 object command surface)
        \\  holotheca volume <subcommand> ...   (WP02 create/append/status/verify/read/search/repack/reclaim)
        \\  holotheca volume help               (full WP02 volume command surface)
        \\  global: --public-key <hex> | --publishers <file>  --allow-unsigned (lock loading)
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

fn loadPublishers(allocator: std.mem.Allocator, path_text: []const u8) ?[32]u8 {
    const path = allocSentinel(allocator, path_text) orelse return null;
    defer allocator.free(path);
    const bytes = readFileBytesLimited(allocator, path, 1024 * 1024) orelse {
        std.debug.print("publishers: cannot read {s}\n", .{path_text});
        return null;
    };
    defer allocator.free(bytes);
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, bytes, .{}) catch {
        std.debug.print("publishers: {s} is not valid JSON\n", .{path_text});
        return null;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        std.debug.print("publishers: {s} is not an object\n", .{path_text});
        return null;
    }
    const version = parsed.value.object.get("version") orelse {
        std.debug.print("publishers: missing version\n", .{});
        return null;
    };
    if (version != .integer or version.integer != 1) {
        std.debug.print("publishers: unsupported version\n", .{});
        return null;
    }
    const list = parsed.value.object.get("publishers") orelse {
        std.debug.print("publishers: missing publishers array\n", .{});
        return null;
    };
    if (list != .array or list.array.items.len != 1) {
        std.debug.print("publishers: v0.x requires exactly one publisher\n", .{});
        return null;
    }
    const entry = list.array.items[0];
    if (entry != .object) {
        std.debug.print("publishers: entry is not an object\n", .{});
        return null;
    }
    const key_value = entry.object.get("public_key") orelse {
        std.debug.print("publishers: entry has no public_key\n", .{});
        return null;
    };
    if (key_value != .string) {
        std.debug.print("publishers: public_key is not a string\n", .{});
        return null;
    }
    return parseKey(key_value.string);
}
fn parseKey(hex: []const u8) ?[32]u8 {
    if (hex.len != 64) {
        return null;
    }
    var out: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, hex) catch return null;
    return out;
}
fn cmdSign(items: [][:0]const u8) bool {
    if (items.len < 4) {
        std.debug.print("sign: usage: holotheca sign <secret-key-hex> <file>\n", .{});
        return false;
    }
    var seed: [32]u8 = undefined;
    const hex = items[2];
    if (hex.len != 64) {
        std.debug.print("sign: secret key must be 64 hex chars\n", .{});
        return false;
    }
    _ = std.fmt.hexToBytes(&seed, hex) catch {
        std.debug.print("sign: secret key is not hex\n", .{});
        return false;
    };
    if (holo_sig_sign_file(@ptrCast(&seed), items[3].ptr) != 0) {
        std.debug.print("sign: cannot sign {s}\n", .{items[3]});
        return false;
    }
    return true;
}

fn cmdPublicKey(items: [][:0]const u8) bool {
    if (items.len < 3) {
        std.debug.print("pubkey: usage: holotheca pubkey <secret-key-hex>\n", .{});
        return false;
    }
    var seed: [32]u8 = undefined;
    const hex = items[2];
    if (hex.len != 64) {
        std.debug.print("pubkey: secret key must be 64 hex chars\n", .{});
        return false;
    }
    _ = std.fmt.hexToBytes(&seed, hex) catch {
        std.debug.print("pubkey: secret key is not hex\n", .{});
        return false;
    };
    var public_key: [32]u8 = undefined;
    if (holo_ed25519_public_key(@ptrCast(&seed), @ptrCast(&public_key)) != 0) {
        std.debug.print("pubkey: derivation failed\n", .{});
        return false;
    }
    var out: [80]u8 = undefined;
    const text = std.fmt.bufPrint(&out, "{x}\n", .{public_key}) catch return false;
    emitRaw(text);
    return true;
}

fn cmdSignHex(items: [][:0]const u8) bool {
    if (items.len < 4) {
        std.debug.print("sign-hex: usage: holotheca sign-hex <secret-key-hex> <file>\n", .{});
        return false;
    }
    var seed: [32]u8 = undefined;
    const hex = items[2];
    if (hex.len != 64) {
        std.debug.print("sign-hex: secret key must be 64 hex chars\n", .{});
        return false;
    }
    _ = std.fmt.hexToBytes(&seed, hex) catch return false;
    const allocator = std.heap.page_allocator;
    const path = allocSentinel(allocator, items[3]) orelse return false;
    defer allocator.free(path);
    const bytes = readFileBytesLimited(allocator, path, 64 * 1024 * 1024) orelse {
        std.debug.print("sign-hex: cannot read {s}\n", .{items[3]});
        return false;
    };
    defer allocator.free(bytes);
    var signature: [64]u8 = undefined;
    if (holo_ed25519_sign(@ptrCast(&seed), bytes.ptr, bytes.len, @ptrCast(&signature)) != 0) {
        std.debug.print("sign-hex: signing failed\n", .{});
        return false;
    }
    var out: [130]u8 = undefined;
    const text = std.fmt.bufPrint(&out, "{x}\n", .{signature}) catch return false;
    emitRaw(text);
    return true;
}

extern fn fwrite(ptr: [*]const u8, size: usize, count: usize, stream: ?*anyopaque) usize;

fn fileSizeOf(path: [:0]const u8) ?usize {
    const handle = holo_fopen(path.ptr, "rb") orelse return null;
    defer _ = fclose(handle);
    if (fseek(handle, 0, SEEK_END) != 0) return null;
    const size = ftell(handle);
    if (size < 0) return null;
    return @intCast(size);
}

fn appendEscaped(out: *std.ArrayList(u8), allocator: std.mem.Allocator, text: []const u8) !void {
    try out.append(allocator, '"');
    for (text) |c| {
        switch (c) {
            '"' => try out.appendSlice(allocator, "\\\""),
            '\\' => try out.appendSlice(allocator, "\\\\"),
            else => try out.append(allocator, c),
        }
    }
    try out.append(allocator, '"');
}

const BlobRef = struct { chunk: usize, offset: usize, length: usize };

fn appendBlobJson(
    allocator: std.mem.Allocator,
    blobs_json: *std.ArrayList(u8),
    first_blob: *bool,
    hash: []const u8,
    blob: BlobRef,
) bool {
    if (!first_blob.*) {
        blobs_json.append(allocator, ',') catch return false;
    }
    first_blob.* = false;
    const entry = std.fmt.allocPrint(
        allocator,
        "\"{s}\":{{\"chunk\":{d},\"offset\":{d},\"length\":{d}}}",
        .{ hash, blob.chunk, blob.offset, blob.length },
    ) catch return false;
    defer allocator.free(entry);
    blobs_json.appendSlice(allocator, entry) catch return false;
    return true;
}

fn flushChunk(
    allocator: std.mem.Allocator,
    root: []const u8,
    out_dir: []const u8,
    stem: []const u8,
    chunk_index: *usize,
    paths: []const []const u8,
    sizes: []const usize,
    chunks_json: *std.ArrayList(u8),
    objects_json: *std.ArrayList(u8),
    blobs_json: *std.ArrayList(u8),
    blobs: *std.StringHashMap(BlobRef),
    first_blob: *bool,
    first_object: *bool,
    total_objects: *usize,
) bool {
    if (paths.len == 0) {
        return true;
    }
    var file_hashes = std.ArrayList([65]u8).empty;
    defer file_hashes.deinit(allocator);
    var entries: std.ArrayList(HoloChunkEntry) = .empty;
    defer entries.deinit(allocator);
    var entry_hashes = std.ArrayList([65]u8).empty;
    defer entry_hashes.deinit(allocator);
    var names: std.ArrayList([:0]u8) = .empty;
    defer {
        for (names.items) |name| allocator.free(name);
        names.deinit(allocator);
    }
    var buffers: std.ArrayList([]u8) = .empty;
    defer {
        for (buffers.items) |buffer| allocator.free(buffer);
        buffers.deinit(allocator);
    }
    var pending = std.StringHashMap(usize).init(allocator);
    defer pending.deinit();

    // Phase 1: hash every file, keep one entry per distinct content.
    for (paths, 0..) |rel, i| {
        const file_text = std.fmt.allocPrint(allocator, "{s}/{s}", .{ root, rel }) catch return false;
        defer allocator.free(file_text);
        const file = allocSentinel(allocator, file_text) orelse return false;
        defer allocator.free(file);
        const bytes = readFileBytesLimited(allocator, file, sizes[i]) orelse return false;
        var digest: [65]u8 = undefined;
        holo_sha256_hex(bytes.ptr, bytes.len, &digest);
        file_hashes.append(allocator, digest) catch return false;
        const hash = std.mem.sliceTo(&digest, 0);
        if (blobs.contains(hash) or pending.contains(hash)) {
            // Content already stored (this chunk or an earlier one): the object
            // will point at the existing blob.
            allocator.free(bytes);
            continue;
        }
        const name = allocSentinel(allocator, rel) orelse return false;
        names.append(allocator, name) catch return false;
        buffers.append(allocator, bytes) catch return false;
        entry_hashes.append(allocator, digest) catch return false;
        pending.put(std.mem.sliceTo(&entry_hashes.items[entry_hashes.items.len - 1], 0), entries.items.len) catch return false;
        entries.append(allocator, .{ .path = name.ptr, .data = bytes.ptr, .len = bytes.len }) catch return false;
    }

    // Offsets are a prefix sum, so objects can name their blob before the
    // chunk is written.
    var offsets: std.ArrayList(usize) = .empty;
    defer offsets.deinit(allocator);
    var offset: usize = 0;
    for (entries.items) |entry| {
        offsets.append(allocator, offset) catch return false;
        offset += entry.len;
    }

    if (entries.items.len > 0) {
        const name = std.fmt.allocPrint(allocator, "{s}.part-{d:0>4}.chunk", .{ stem, chunk_index.* }) catch return false;
        defer allocator.free(name);
        const full_text = std.fmt.allocPrint(allocator, "{s}/{s}", .{ out_dir, name }) catch return false;
        defer allocator.free(full_text);
        const full = allocSentinel(allocator, full_text) orelse return false;
        defer allocator.free(full);
        var error_buf: [1024]u8 = undefined;
        if (holo_chunk_write(full.ptr, entries.items.ptr, entries.items.len, &error_buf, error_buf.len) != 0) {
            std.debug.print("holoset-pack: chunk {s} failed: {s}\n", .{ name, std.mem.sliceTo(&error_buf, 0) });
            return false;
        }
        const chunk_size = fileSizeOf(full) orelse return false;
        const chunk_bytes = readFileBytesLimited(allocator, full, chunk_size) orelse return false;
        defer allocator.free(chunk_bytes);
        var digest: [65]u8 = undefined;
        holo_sha256_hex(chunk_bytes.ptr, chunk_bytes.len, &digest);
        if (chunk_index.* > 0) {
            chunks_json.append(allocator, ',') catch return false;
        }
        const entry_json = std.fmt.allocPrint(
            allocator,
            "{{\"path\":\"{s}\",\"bytes\":{d},\"sha256\":\"{s}\"}}",
            .{ name, chunk_size, std.mem.sliceTo(&digest, 0) },
        ) catch return false;
        defer allocator.free(entry_json);
        chunks_json.appendSlice(allocator, entry_json) catch return false;

        for (entries.items, 0..) |entry, k| {
            const hash = std.mem.sliceTo(&entry_hashes.items[k], 0);
            const blob = BlobRef{ .chunk = chunk_index.*, .offset = offsets.items[k], .length = entry.len };
            // The key must outlive this flush: entry_hashes is local and its
            // buffer is freed at the end of this function. A slice key here
            // used to dangle, so `blobs.contains(hash)` in a later chunk read
            // freed memory and cross-chunk duplicates were stored twice (and
            // the manifest got a duplicate JSON key). Copy the key once.
            const key = allocator.dupe(u8, hash) catch return false;
            blobs.put(key, blob) catch return false;
            if (!appendBlobJson(allocator, blobs_json, first_blob, hash, blob)) return false;
        }
        chunk_index.* += 1;
    }

    // Phase 2: emit one object per listed file, in list order.
    for (paths, 0..) |rel, i| {
        const hash = std.mem.sliceTo(&file_hashes.items[i], 0);
        if (!first_object.*) objects_json.append(allocator, ',') catch return false;
        first_object.* = false;
        appendEscaped(objects_json, allocator, rel) catch return false;
        const object_json = std.fmt.allocPrint(allocator, ":{{\"blob\":\"{s}\"}}", .{hash}) catch return false;
        defer allocator.free(object_json);
        objects_json.appendSlice(allocator, object_json) catch return false;
    }
    total_objects.* += paths.len;
    return true;
}

fn cmdHolosetPack(items: [][:0]const u8) bool {
    if (items.len < 5) {
        std.debug.print("holoset-pack: usage: holotheca holoset-pack <root> <files-list> <out.holoset> [--max-file-size <bytes>]\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    var max_bytes: usize = 2 * 1024 * 1024 * 1024;
    var arg_index: usize = 5;
    while (arg_index < items.len) : (arg_index += 1) {
        if (std.mem.eql(u8, items[arg_index], "--max-file-size")) {
            if (arg_index + 1 >= items.len) {
                std.debug.print("holoset-pack: --max-file-size needs a value\n", .{});
                return false;
            }
            max_bytes = std.fmt.parseInt(usize, items[arg_index + 1], 10) catch {
                std.debug.print("holoset-pack: bad --max-file-size\n", .{});
                return false;
            };
            arg_index += 1;
        }
    }

    const root = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(root);
    const list_path = allocSentinel(allocator, items[3]) orelse return false;
    defer allocator.free(list_path);
    const list_bytes = readFileBytesLimited(allocator, list_path, 16 * 1024 * 1024) orelse {
        std.debug.print("holoset-pack: cannot read file list\n", .{});
        return false;
    };
    defer allocator.free(list_bytes);

    const root_text = items[2];
    const out_dir = std.fs.path.dirname(items[4]) orelse ".";
    const out_base = std.fs.path.basename(items[4]);
    var stem = out_base;
    if (std.mem.endsWith(u8, stem, ".holoset")) {
        stem = stem[0 .. stem.len - ".holoset".len];
    }

    var paths: std.ArrayList([]const u8) = .empty;
    defer paths.deinit(allocator);
    var sizes: std.ArrayList(usize) = .empty;
    defer sizes.deinit(allocator);

    var chunks_json: std.ArrayList(u8) = .empty;
    defer chunks_json.deinit(allocator);
    chunks_json.append(allocator, '[') catch return false;
    var objects_json: std.ArrayList(u8) = .empty;
    defer objects_json.deinit(allocator);
    objects_json.append(allocator, '{') catch return false;
    var blobs_json: std.ArrayList(u8) = .empty;
    defer blobs_json.deinit(allocator);
    blobs_json.append(allocator, '{') catch return false;
    var blobs = std.StringHashMap(BlobRef).init(allocator);
    defer blobs.deinit();

    var chunk_index: usize = 0;
    var total_objects: usize = 0;
    var total_bytes: usize = 0;
    var pending_bytes: usize = 0;
    var first_object = true;
    var first_blob = true;

    var line_start: usize = 0;
    while (line_start <= list_bytes.len) {
        const newline = std.mem.indexOfScalarPos(u8, list_bytes, line_start, '\n') orelse list_bytes.len;
        const line = std.mem.trim(u8, list_bytes[line_start..newline], " \r\t");
        line_start = newline + 1;
        if (line.len == 0 or line[0] == '#') {
            if (newline >= list_bytes.len) break;
            continue;
        }
        if (std.mem.indexOf(u8, line, "..") != null or line[0] == '/') {
            std.debug.print("holoset-pack: unsafe path in list: {s}\n", .{line});
            return false;
        }
        const rel = allocator.dupe(u8, line) catch return false;
        const full_text = std.fmt.allocPrint(allocator, "{s}/{s}", .{ root_text, line }) catch return false;
        const full = allocSentinel(allocator, full_text) orelse return false;
        const size = fileSizeOf(full) orelse {
            std.debug.print("holoset-pack: cannot read {s}\n", .{full_text});
            return false;
        };
        allocator.free(full);
        if (size > max_bytes) {
            std.debug.print("holoset-pack: {s} is {d} bytes, above --max-file-size {d} (parts not implemented yet)\n", .{ line, size, max_bytes });
            return false;
        }
        const header_reserve = 2048 + 256 * (paths.items.len + 1);
        const budget = if (max_bytes > header_reserve) max_bytes - header_reserve else max_bytes;
        if (paths.items.len > 0 and pending_bytes + size > budget) {
            if (!flushChunk(allocator, root_text, out_dir, stem, &chunk_index, paths.items, sizes.items, &chunks_json, &objects_json, &blobs_json, &blobs, &first_blob, &first_object, &total_objects)) {
                return false;
            }
            pending_bytes = 0;
            paths.clearRetainingCapacity();
            sizes.clearRetainingCapacity();
        }
        paths.append(allocator, rel) catch return false;
        sizes.append(allocator, size) catch return false;
        pending_bytes += size;
        total_bytes += size;
        if (newline >= list_bytes.len) break;
    }
    if (paths.items.len > 0) {
        if (!flushChunk(allocator, root_text, out_dir, stem, &chunk_index, paths.items, sizes.items, &chunks_json, &objects_json, &blobs_json, &blobs, &first_blob, &first_object, &total_objects)) {
            return false;
        }
    }
    chunks_json.append(allocator, ']') catch return false;
    objects_json.append(allocator, '}') catch return false;
    blobs_json.append(allocator, '}') catch return false;

    var manifest: std.ArrayList(u8) = .empty;
    defer manifest.deinit(allocator);
    const head = std.fmt.allocPrint(
        allocator,
        "{{\"version\":2,\"kind\":\"holoset\",\"id\":\"{s}\",\"chunk_limit\":{d},\"codec\":0,\"chunks\":",
        .{ stem, max_bytes },
    ) catch return false;
    defer allocator.free(head);
    manifest.appendSlice(allocator, head) catch return false;
    manifest.appendSlice(allocator, chunks_json.items) catch return false;
    manifest.appendSlice(allocator, ",\"blobs\":") catch return false;
    manifest.appendSlice(allocator, blobs_json.items) catch return false;
    manifest.appendSlice(allocator, ",\"objects\":") catch return false;
    manifest.appendSlice(allocator, objects_json.items) catch return false;
    const tail = std.fmt.allocPrint(
        allocator,
        ",\"counts\":{{\"chunks\":{d},\"objects\":{d},\"blobs\":{d},\"bytes\":{d}}}}}",
        .{ chunk_index, total_objects, blobs.count(), total_bytes },
    ) catch return false;
    defer allocator.free(tail);
    manifest.appendSlice(allocator, tail) catch return false;

    const out_sentinel = allocSentinel(allocator, items[4]) orelse return false;
    defer allocator.free(out_sentinel);
    // Write the manifest through a temp file + atomic replace: a crash or a
    // short write must never leave a half-written manifest next to real blocks
    // (G7). The blocks are written first and are only referenced by a manifest
    // that appears atomically.
    const tmp_text = std.fmt.allocPrint(allocator, "{s}.tmp", .{items[4]}) catch return false;
    defer allocator.free(tmp_text);
    const tmp_sentinel = allocSentinel(allocator, tmp_text) orelse return false;
    defer allocator.free(tmp_sentinel);
    const file = holo_fopen(tmp_sentinel.ptr, "wb") orelse {
        std.debug.print("holoset-pack: cannot write {s}\n", .{tmp_text});
        return false;
    };
    const written = fwrite(manifest.items.ptr, 1, manifest.items.len, file);
    const closed = fclose(file);
    if (written != manifest.items.len or closed != 0) {
        std.debug.print("holoset-pack: cannot write {s}\n", .{tmp_text});
        return false;
    }
    var replace_error: [1024]u8 = undefined;
    if (holo_file_replace(tmp_sentinel.ptr, out_sentinel.ptr, &replace_error, replace_error.len) != 0) {
        std.debug.print("holoset-pack: cannot replace {s}: {s}\n", .{ items[4], std.mem.sliceTo(&replace_error, 0) });
        return false;
    }
    const summary = std.fmt.allocPrint(
        allocator,
        "{{\"packed\":true,\"chunks\":{d},\"objects\":{d},\"blobs\":{d},\"bytes\":{d}}}\n",
        .{ chunk_index, total_objects, blobs.count(), total_bytes },
    ) catch return false;
    defer allocator.free(summary);
    emitRaw(summary);
    return true;
}

fn cmdStoreStat(items: [][:0]const u8) bool {
    if (items.len < 3) {
        std.debug.print("store-stat: usage: holotheca store-stat <store-dir>\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    const dir = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(dir);
    var error_buf: [1024]u8 = undefined;
    const store = holo_store_open(dir.ptr, &error_buf, error_buf.len);
    if (store == null) {
        std.debug.print("store-stat: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        return false;
    }
    defer holo_store_free(store);
    var out: [320]u8 = undefined;
    const text = std.fmt.bufPrint(&out, "{{\"nodes\":{d},\"edges\":{d},\"indexed\":{s},\"node_types_indexed\":{s},\"edge_indexed\":{s},\"edge_props_indexed\":{s},\"text_indexed\":{s},\"text_index_state\":\"{s}\"}}\n", .{ holo_store_node_count(store), holo_store_edge_count(store), if (holo_store_has_index(store) != 0) "true" else "false", if (holo_store_has_type_index(store) != 0) "true" else "false", if (holo_store_has_edge_index(store) != 0) "true" else "false", if (holo_store_has_edge_prop_index(store) != 0) "true" else "false", if (holo_store_has_text_index(store) != 0) "true" else "false", textIndexStateName(holo_store_text_index_state(store)) }) catch return false;
    emitRaw(text);
    return true;
}

// ---- WP05/E06: `holotheca index ...` command surface over holo/index.h ----
const HoloIndexBuildOptionsZ = extern struct {
    field: ?[*:0]const u8,
    model: ?[*:0]const u8,
    model_version: c_int,
    mapping: ?[*:0]const u8,
    name: ?[*:0]const u8,
    activate: c_int,
    slice_postings: c_ulonglong,
    fanin: c_uint,
    target_segments: c_uint,
    deep_verify: c_int,
};
const HoloIndexBuildStatsZ = extern struct {
    doc_count: c_ulonglong,
    postings: c_ulonglong,
    tokens: c_ulonglong,
    index_bytes: c_ulonglong,
    temp_peak_bytes: c_ulonglong,
    raw_slices: c_ulonglong,
    merge_passes: c_uint,
    final_segments: c_uint,
    elapsed_seconds: f64,
    merge_seconds: f64,
    generation: [32]u8,
    identity_sha256: [65]u8,
};
const HoloIndexBindingZ = extern struct {
    name: [33]u8,
    field: [256]u8,
    model: [64]u8,
    model_version: c_int,
    mapping: [64]u8,
    format: [32]u8,
    version: c_int,
    tokenizer: c_int,
    algorithm: [32]u8,
    definition_id: [65]u8,
    identity_sha256: [65]u8,
};
extern fn holo_index_open(store_dir: [*:0]const u8, mount: ?[*:0]const u8, status: *c_int, reason: [*]u8, reason_len: usize) ?*anyopaque;
extern fn holo_index_close(index: ?*anyopaque) void;
extern fn holo_index_doc_count(index: ?*anyopaque) usize;
extern fn holo_index_query(index: ?*anyopaque, query: [*:0]const u8, mode: c_int, gap: usize, out: ?[*]usize, offsets: ?[*]usize, scores: ?[*]f64, cap: usize, status: *c_int, reason: [*]u8, reason_len: usize) usize;
extern fn holo_index_build(store: [*:0]const u8, opts: ?*const HoloIndexBuildOptionsZ, stats: ?*HoloIndexBuildStatsZ, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_index_mount(store: [*:0]const u8, from_dir: [*:0]const u8, expect: ?*const HoloIndexBindingZ, name: [*:0]const u8, activate: c_int, mounted: ?*HoloIndexBindingZ, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_index_unmount(store: [*:0]const u8, name: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_index_activate(store: [*:0]const u8, name: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_index_rollback(store: [*:0]const u8, name: ?[*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_index_verify(store: [*:0]const u8, mount: ?[*:0]const u8, deep: c_int, report: [*]u8, report_len: usize, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_index_status_json(store: [*:0]const u8, out: [*]u8, out_cap: usize, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_index_monotonic_seconds() f64;
extern fn holo_index_process_peak_rss_bytes() c_ulonglong;
extern fn holo_store_set_text_backend(store: ?*anyopaque, backend: c_int) c_int;
extern fn holo_store_index_v1_state_name(store: ?*anyopaque) [*:0]const u8;
extern fn holo_store_index_v1_reason(store: ?*anyopaque) [*:0]const u8;
extern fn holo_store_last_query_reason(store: ?*anyopaque) [*:0]const u8;
extern fn holo_store_last_query_status(store: ?*anyopaque) c_int;

fn appendJsonFull(out: *std.ArrayList(u8), allocator: std.mem.Allocator, text: []const u8) !void {
    const hex = "0123456789abcdef";
    try out.append(allocator, '"');
    for (text) |c| {
        switch (c) {
            '"' => try out.appendSlice(allocator, "\\\""),
            '\\' => try out.appendSlice(allocator, "\\\\"),
            '\n' => try out.appendSlice(allocator, "\\n"),
            '\r' => try out.appendSlice(allocator, "\\r"),
            '\t' => try out.appendSlice(allocator, "\\t"),
            8 => try out.appendSlice(allocator, "\\b"),
            12 => try out.appendSlice(allocator, "\\f"),
            else => {
                if (c < 0x20) {
                    var esc = [_]u8{ '\\', 'u', '0', '0', hex[c >> 4], hex[c & 0x0f] };
                    try out.appendSlice(allocator, &esc);
                } else {
                    try out.append(allocator, c);
                }
            },
        }
    }
    try out.append(allocator, '"');
}

fn backendFromName(name: []const u8) ?c_int {
    if (std.mem.eql(u8, name, "auto")) return 0;
    if (std.mem.eql(u8, name, "scan")) return 1;
    if (std.mem.eql(u8, name, "legacy")) return 2;
    if (std.mem.eql(u8, name, "v1")) return 3;
    return null;
}

fn backendName(backend: c_int) []const u8 {
    return switch (backend) {
        1 => "scan",
        2 => "legacy",
        3 => "v1",
        else => "auto",
    };
}

fn parseU64Flag(text: []const u8) ?u64 {
    return std.fmt.parseInt(u64, text, 10) catch null;
}

fn indexUsage() void {
    std.debug.print(
        \\holotheca index <subcommand> ...
        \\  index build <store-dir> [field] [--model M] [--model-version N] [--mapping S]
        \\        [--name N] [--no-activate] [--slice-postings N] [--fanin N]
        \\        [--target-segments N] [--deep-verify]
        \\  index mount <store-dir> --from <index-instance-dir> [--name N] [--field F]
        \\        [--model M] [--model-version N] [--mapping S] [--no-activate]
        \\  index unmount <store-dir> <name>
        \\  index activate <store-dir> <name>
        \\  index rollback <store-dir> [name]
        \\  index status <store-dir>
        \\  index verify <store-dir> [--mount NAME] [--deep]
        \\  index query <store-dir> <query> [--mode and|phrase|near|score] [--gap N]
        \\        [--source auto|scan|legacy|v1] [--repeat N]
        \\
        \\`build` writes a new generation under <store>/index/textv1 with slice-local
        \\dictionaries, merges when needed, verifies the staged files, then publishes
        \\mounts.json atomically; the previous generation stays available. `mount`
        \\binds an index instance to its field/model/version/mapping identity and
        \\rejects mismatches; `query` runs MATCH (`and`), PHRASE, NEAR, or the
        \\scored-AND reference (`score`) and reports hits, offsets, scores, source
        \\and degraded state. HOLO_INDEX_FAIL=space|cancel|verify|swap exercises the
        \\documented failure hooks for E04 tests.
        \\
    , .{});
}

fn cmdIndex(items: [][:0]const u8) bool {
    if (items.len < 3) {
        indexUsage();
        return false;
    }
    const allocator = std.heap.page_allocator;
    const sub = items[2];
    var error_buf: [2048]u8 = undefined;
    if (std.mem.eql(u8, sub, "help") or std.mem.eql(u8, sub, "--help")) {
        indexUsage();
        return true;
    }
    if (std.mem.eql(u8, sub, "build")) {
        if (items.len < 4) {
            indexUsage();
            return false;
        }
        const store = allocSentinel(allocator, items[3]) orelse return false;
        defer allocator.free(store);
        var field: ?[:0]u8 = null;
        defer if (field) |f| allocator.free(f);
        var model: ?[:0]u8 = null;
        defer if (model) |m| allocator.free(m);
        var mapping: ?[:0]u8 = null;
        defer if (mapping) |m| allocator.free(m);
        var name: ?[:0]u8 = null;
        defer if (name) |m| allocator.free(m);
        var opts = HoloIndexBuildOptionsZ{
            .field = null,
            .model = null,
            .model_version = 0,
            .mapping = null,
            .name = null,
            .activate = 1,
            .slice_postings = 0,
            .fanin = 0,
            .target_segments = 0,
            .deep_verify = 0,
        };
        var at: usize = 4;
        while (at < items.len) : (at += 1) {
            const arg = items[at];
            if (std.mem.eql(u8, arg, "--no-activate")) {
                opts.activate = 0;
            } else if (std.mem.eql(u8, arg, "--deep-verify")) {
                opts.deep_verify = 1;
            } else if (std.mem.eql(u8, arg, "--model") or std.mem.eql(u8, arg, "--mapping") or
                std.mem.eql(u8, arg, "--name") or std.mem.eql(u8, arg, "--model-version") or
                std.mem.eql(u8, arg, "--slice-postings") or std.mem.eql(u8, arg, "--fanin") or
                std.mem.eql(u8, arg, "--target-segments"))
            {
                if (at + 1 >= items.len) {
                    std.debug.print("index build: {s} needs a value\n", .{arg});
                    return false;
                }
                const value = items[at + 1];
                at += 1;
                if (std.mem.eql(u8, arg, "--model")) {
                    if (model) |m| allocator.free(m);
                    model = allocSentinel(allocator, value) orelse return false;
                } else if (std.mem.eql(u8, arg, "--mapping")) {
                    if (mapping) |m| allocator.free(m);
                    mapping = allocSentinel(allocator, value) orelse return false;
                } else if (std.mem.eql(u8, arg, "--name")) {
                    if (name) |m| allocator.free(m);
                    name = allocSentinel(allocator, value) orelse return false;
                } else {
                    const parsed = parseU64Flag(value) orelse {
                        std.debug.print("index build: {s} expects a non-negative integer\n", .{arg});
                        return false;
                    };
                    if (std.mem.eql(u8, arg, "--model-version")) {
                        opts.model_version = @intCast(parsed);
                    } else if (std.mem.eql(u8, arg, "--slice-postings")) {
                        opts.slice_postings = parsed;
                    } else if (std.mem.eql(u8, arg, "--fanin")) {
                        opts.fanin = @intCast(parsed);
                    } else {
                        opts.target_segments = @intCast(parsed);
                    }
                }
            } else if (arg.len > 0 and arg[0] == '-') {
                std.debug.print("index build: unknown option {s}\n", .{arg});
                return false;
            } else if (field == null) {
                field = allocSentinel(allocator, arg) orelse return false;
            } else {
                std.debug.print("index build: unexpected argument {s}\n", .{arg});
                return false;
            }
        }
        if (field) |f| opts.field = f.ptr;
        if (model) |m| opts.model = m.ptr;
        if (mapping) |m| opts.mapping = m.ptr;
        if (name) |m| opts.name = m.ptr;
        var stats: HoloIndexBuildStatsZ = undefined;
        @memset(std.mem.asBytes(&stats), 0);
        error_buf[0] = 0;
        if (holo_index_build(store.ptr, &opts, &stats, &error_buf, error_buf.len) != 0) {
            std.debug.print("index build: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        const generation = std.mem.sliceTo(&stats.generation, 0);
        const identity = std.mem.sliceTo(&stats.identity_sha256, 0);
        out.print(allocator,
            "{{\"built\":true,\"generation\":\"{s}\",\"identity_sha256\":\"{s}\",\"doc_count\":{d},\"postings\":{d},\"tokens\":{d},\"segments\":{d},\"raw_slices\":{d},\"merge_passes\":{d},\"index_bytes\":{d},\"temp_peak_bytes\":{d},\"elapsed_seconds\":{d:.6},\"merge_seconds\":{d:.6}}}\n",
            .{ generation, identity, stats.doc_count, stats.postings, stats.tokens, stats.final_segments, stats.raw_slices, stats.merge_passes, stats.index_bytes, stats.temp_peak_bytes, stats.elapsed_seconds, stats.merge_seconds }) catch return false;
        emitRaw(out.items);
        return true;
    }
    if (std.mem.eql(u8, sub, "mount")) {
        if (items.len < 5) {
            indexUsage();
            return false;
        }
        const store = allocSentinel(allocator, items[3]) orelse return false;
        defer allocator.free(store);
        var from: ?[:0]u8 = null;
        defer if (from) |f| allocator.free(f);
        var name: ?[:0]u8 = null;
        defer if (name) |m| allocator.free(m);
        var field: ?[:0]u8 = null;
        defer if (field) |m| allocator.free(m);
        var model: ?[:0]u8 = null;
        defer if (model) |m| allocator.free(m);
        var mapping: ?[:0]u8 = null;
        defer if (mapping) |m| allocator.free(m);
        var expect: HoloIndexBindingZ = undefined;
        @memset(std.mem.asBytes(&expect), 0);
        var has_expect = false;
        var activate: c_int = 1;
        var at: usize = 4;
        while (at < items.len) : (at += 1) {
            const arg = items[at];
            if (std.mem.eql(u8, arg, "--from")) {
                if (at + 1 >= items.len) {
                    std.debug.print("index mount: --from needs a directory\n", .{});
                    return false;
                }
                if (from) |f| allocator.free(f);
                from = allocSentinel(allocator, items[at + 1]) orelse return false;
                at += 1;
            } else if (std.mem.eql(u8, arg, "--name")) {
                if (at + 1 >= items.len) {
                    std.debug.print("index mount: --name needs a value\n", .{});
                    return false;
                }
                if (name) |m| allocator.free(m);
                name = allocSentinel(allocator, items[at + 1]) orelse return false;
                at += 1;
            } else if (std.mem.eql(u8, arg, "--field")) {
                if (at + 1 >= items.len) {
                    std.debug.print("index mount: --field needs a value\n", .{});
                    return false;
                }
                if (field) |m| allocator.free(m);
                field = allocSentinel(allocator, items[at + 1]) orelse return false;
                at += 1;
            } else if (std.mem.eql(u8, arg, "--model")) {
                if (at + 1 >= items.len) {
                    std.debug.print("index mount: --model needs a value\n", .{});
                    return false;
                }
                if (model) |m| allocator.free(m);
                model = allocSentinel(allocator, items[at + 1]) orelse return false;
                at += 1;
            } else if (std.mem.eql(u8, arg, "--mapping")) {
                if (at + 1 >= items.len) {
                    std.debug.print("index mount: --mapping needs a value\n", .{});
                    return false;
                }
                if (mapping) |m| allocator.free(m);
                mapping = allocSentinel(allocator, items[at + 1]) orelse return false;
                at += 1;
            } else if (std.mem.eql(u8, arg, "--model-version")) {
                if (at + 1 >= items.len) {
                    std.debug.print("index mount: --model-version needs a value\n", .{});
                    return false;
                }
                const parsed = parseU64Flag(items[at + 1]) orelse {
                    std.debug.print("index mount: --model-version expects an integer\n", .{});
                    return false;
                };
                expect.model_version = @intCast(parsed);
                has_expect = true;
                at += 1;
            } else if (std.mem.eql(u8, arg, "--no-activate")) {
                activate = 0;
            } else {
                std.debug.print("index mount: unexpected argument {s}\n", .{arg});
                return false;
            }
        }
        if (from == null) {
            std.debug.print("index mount: --from <index-instance-dir> is required\n", .{});
            return false;
        }
        const mount_name = name orelse (allocSentinel(allocator, "default") orelse return false);
        defer if (name == null) allocator.free(mount_name);
        if (field) |m| {
            _ = std.fmt.bufPrint(&expect.field, "{s}", .{m}) catch return false;
            has_expect = true;
        }
        if (model) |m| {
            _ = std.fmt.bufPrint(&expect.model, "{s}", .{m}) catch return false;
            has_expect = true;
        }
        if (mapping) |m| {
            _ = std.fmt.bufPrint(&expect.mapping, "{s}", .{m}) catch return false;
            has_expect = true;
        }
        var mounted: HoloIndexBindingZ = undefined;
        @memset(std.mem.asBytes(&mounted), 0);
        error_buf[0] = 0;
        if (holo_index_mount(store.ptr, from.?.ptr, if (has_expect) &expect else null, mount_name.ptr, activate, &mounted, &error_buf, error_buf.len) != 0) {
            std.debug.print("index mount: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, "{\"mounted\":true,\"binding\":{\"name\":") catch return false;
        appendJsonFull(&out, allocator, std.mem.sliceTo(&mounted.name, 0)) catch return false;
        out.appendSlice(allocator, ",\"field\":") catch return false;
        appendJsonFull(&out, allocator, std.mem.sliceTo(&mounted.field, 0)) catch return false;
        out.appendSlice(allocator, ",\"model\":") catch return false;
        appendJsonFull(&out, allocator, std.mem.sliceTo(&mounted.model, 0)) catch return false;
        out.print(allocator, ",\"model_version\":{d},\"mapping\":", .{mounted.model_version}) catch return false;
        appendJsonFull(&out, allocator, std.mem.sliceTo(&mounted.mapping, 0)) catch return false;
        out.appendSlice(allocator, ",\"identity_sha256\":") catch return false;
        appendJsonFull(&out, allocator, std.mem.sliceTo(&mounted.identity_sha256, 0)) catch return false;
        out.print(allocator, "}},\"activate\":{d}}}\n", .{if (activate != 0) @as(u8, 1) else 0}) catch return false;
        emitRaw(out.items);
        return true;
    }
    if (std.mem.eql(u8, sub, "unmount") or std.mem.eql(u8, sub, "activate")) {
        if (items.len < 5) {
            indexUsage();
            return false;
        }
        const store = allocSentinel(allocator, items[3]) orelse return false;
        defer allocator.free(store);
        const name = allocSentinel(allocator, items[4]) orelse return false;
        defer allocator.free(name);
        error_buf[0] = 0;
        const is_unmount = std.mem.eql(u8, sub, "unmount");
        const rc = if (is_unmount) holo_index_unmount(store.ptr, name.ptr, &error_buf, error_buf.len) else holo_index_activate(store.ptr, name.ptr, &error_buf, error_buf.len);
        if (rc != 0) {
            std.debug.print("index {s}: {s}\n", .{ sub, std.mem.sliceTo(&error_buf, 0) });
            return false;
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.print(allocator, "{{\"{s}\":true,\"name\":", .{if (is_unmount) "unmounted" else "activated"}) catch return false;
        appendJsonFull(&out, allocator, items[4]) catch return false;
        out.appendSlice(allocator, "}\n") catch return false;
        emitRaw(out.items);
        return true;
    }
    if (std.mem.eql(u8, sub, "rollback")) {
        if (items.len < 4) {
            indexUsage();
            return false;
        }
        const store = allocSentinel(allocator, items[3]) orelse return false;
        defer allocator.free(store);
        var name: ?[:0]u8 = null;
        defer if (name) |n| allocator.free(n);
        if (items.len >= 5) {
            name = allocSentinel(allocator, items[4]) orelse return false;
        }
        error_buf[0] = 0;
        if (holo_index_rollback(store.ptr, if (name) |n| n.ptr else null, &error_buf, error_buf.len) != 0) {
            std.debug.print("index rollback: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        emitRaw("{\"rolled_back\":true}\n");
        return true;
    }
    if (std.mem.eql(u8, sub, "status")) {
        if (items.len < 4) {
            indexUsage();
            return false;
        }
        const store = allocSentinel(allocator, items[3]) orelse return false;
        defer allocator.free(store);
        const out = allocator.alloc(u8, 64 * 1024) catch return false;
        defer allocator.free(out);
        error_buf[0] = 0;
        if (holo_index_status_json(store.ptr, out.ptr, out.len, &error_buf, error_buf.len) != 0) {
            std.debug.print("index status: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        emitRaw(std.mem.sliceTo(out, 0));
        return true;
    }
    if (std.mem.eql(u8, sub, "verify")) {
        if (items.len < 4) {
            indexUsage();
            return false;
        }
        const store = allocSentinel(allocator, items[3]) orelse return false;
        defer allocator.free(store);
        var mount: ?[:0]u8 = null;
        defer if (mount) |m| allocator.free(m);
        var deep: c_int = 0;
        var at: usize = 4;
        while (at < items.len) : (at += 1) {
            if (std.mem.eql(u8, items[at], "--deep")) {
                deep = 1;
            } else if (std.mem.eql(u8, items[at], "--mount")) {
                if (at + 1 >= items.len) {
                    std.debug.print("index verify: --mount needs a name\n", .{});
                    return false;
                }
                if (mount) |m| allocator.free(m);
                mount = allocSentinel(allocator, items[at + 1]) orelse return false;
                at += 1;
            } else {
                std.debug.print("index verify: unexpected argument {s}\n", .{items[at]});
                return false;
            }
        }
        const report = allocator.alloc(u8, 8192) catch return false;
        defer allocator.free(report);
        report[0] = 0;
        error_buf[0] = 0;
        if (holo_index_verify(store.ptr, if (mount) |m| m.ptr else null, deep, report.ptr, report.len, &error_buf, error_buf.len) != 0) {
            std.debug.print("index verify: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        emitRaw(std.mem.sliceTo(report, 0));
        return true;
    }
    if (std.mem.eql(u8, sub, "query")) {
        if (items.len < 5) {
            indexUsage();
            return false;
        }
        const store = allocSentinel(allocator, items[3]) orelse return false;
        defer allocator.free(store);
        const query = allocSentinel(allocator, items[4]) orelse return false;
        defer allocator.free(query);
        var mode: []const u8 = "and";
        var gap: u64 = 0;
        var source_name: []const u8 = "auto";
        var repeat: u64 = 1;
        var at: usize = 5;
        while (at < items.len) : (at += 1) {
            const arg = items[at];
            if (std.mem.eql(u8, arg, "--mode") or std.mem.eql(u8, arg, "--gap") or
                std.mem.eql(u8, arg, "--source") or std.mem.eql(u8, arg, "--repeat"))
            {
                if (at + 1 >= items.len) {
                    std.debug.print("index query: {s} needs a value\n", .{arg});
                    return false;
                }
                const value = items[at + 1];
                at += 1;
                if (std.mem.eql(u8, arg, "--mode")) {
                    mode = value;
                } else if (std.mem.eql(u8, arg, "--source")) {
                    source_name = value;
                } else if (std.mem.eql(u8, arg, "--gap")) {
                    gap = parseU64Flag(value) orelse {
                        std.debug.print("index query: --gap expects an integer\n", .{});
                        return false;
                    };
                } else {
                    repeat = parseU64Flag(value) orelse {
                        std.debug.print("index query: --repeat expects an integer\n", .{});
                        return false;
                    };
                    if (repeat == 0) repeat = 1;
                }
            } else {
                std.debug.print("index query: unexpected argument {s}\n", .{arg});
                return false;
            }
        }
        const backend = backendFromName(source_name) orelse {
            std.debug.print("index query: unknown --source {s} (auto|scan|legacy|v1)\n", .{source_name});
            return false;
        };
        const is_and = std.mem.eql(u8, mode, "and");
        const is_phrase = std.mem.eql(u8, mode, "phrase");
        const is_near = std.mem.eql(u8, mode, "near");
        const is_score = std.mem.eql(u8, mode, "score");
        if (!is_and and !is_phrase and !is_near and !is_score) {
            std.debug.print("index query: unknown --mode {s} (and|phrase|near|score)\n", .{mode});
            return false;
        }
        if (is_near and gap == 0) {
            std.debug.print("index query: --mode near needs --gap >= 1\n", .{});
            return false;
        }
        const effective_gap: usize = if (is_score) std.math.maxInt(usize) else @intCast(gap);
        var hits: []usize = &[_]usize{};
        var offsets: []usize = &[_]usize{};
        var scores: []f64 = &[_]f64{};
        defer if (hits.len != 0) allocator.free(hits);
        defer if (offsets.len != 0) allocator.free(offsets);
        defer if (scores.len != 0) allocator.free(scores);
        var status: c_int = 0;
        var count: usize = 0;
        var elapsed: f64 = 0;
        var total_elapsed: f64 = 0;
        var reason: []const u8 = "";
        var v1_state: []const u8 = "ok";
        var state_name: []const u8 = "valid";
        var source_text: []const u8 = "v1";
        var peak_rss: u64 = 0;
        var answered = false;
        // A fallback store must stay alive until the JSON output is emitted:
        // reason/source fields borrow its storage.
        var query_store: ?*anyopaque = null;
        defer if (query_store) |sh| holo_store_free(sh);
        // Fast path: auto and v1 queries on a verified new index answer
        // directly from the holo index (no store/legacy load). If the index
        // cannot be opened or fails mid-query, fall through to the store
        // dispatch below, which applies legacy/scan fallback and statuses.
        if (backend == 0 or backend == 3) {
            var dst: c_int = 0;
            var dwhy: [512]u8 = undefined;
            dwhy[0] = 0;
            if (holo_index_open(store.ptr, null, &dst, &dwhy, dwhy.len)) |index_ptr| {
                defer holo_index_close(index_ptr);
                const cap = holo_index_doc_count(index_ptr) + 1;
                hits = allocator.alloc(usize, cap) catch return false;
                offsets = allocator.alloc(usize, cap) catch return false;
                scores = allocator.alloc(f64, cap) catch return false;
                @memset(hits, 0);
                @memset(offsets, 0);
                @memset(scores, 0);
                var qwhy: [640]u8 = undefined;
                qwhy[0] = 0;
                var qok = true;
                var r: u64 = 0;
                while (r < repeat) : (r += 1) {
                    status = 0;
                    const t0 = holo_index_monotonic_seconds();
                    if (is_and) {
                        count = holo_index_query(index_ptr, query.ptr, 0, 0, hits.ptr, offsets.ptr, null, cap, &status, &qwhy, qwhy.len);
                    } else {
                        count = holo_index_query(index_ptr, query.ptr, if (is_phrase) @as(c_int, 1) else @as(c_int, 2), effective_gap, hits.ptr, offsets.ptr, scores.ptr, cap, &status, &qwhy, qwhy.len);
                    }
                    elapsed = holo_index_monotonic_seconds() - t0;
                    total_elapsed += elapsed;
                    if (status != 0) {
                        qok = false;
                        break;
                    }
                }
                if (qok) {
                    answered = true;
                    peak_rss = holo_index_process_peak_rss_bytes();
                } else {
                    allocator.free(hits);
                    hits = &[_]usize{};
                    allocator.free(offsets);
                    offsets = &[_]usize{};
                    allocator.free(scores);
                    scores = &[_]f64{};
                    count = 0;
                    elapsed = 0;
                    total_elapsed = 0;
                    status = 0;
                }
            }
        }
        if (!answered) {
            query_store = holo_store_open(store.ptr, &error_buf, error_buf.len);
            if (query_store == null) {
                std.debug.print("index query: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
                return false;
            }
            const store_handle = query_store.?;
            _ = holo_store_set_text_backend(store_handle, backend);
            const total = holo_store_node_count(store_handle);
            const cap = total + 1;
            hits = allocator.alloc(usize, cap) catch return false;
            offsets = allocator.alloc(usize, cap) catch return false;
            scores = allocator.alloc(f64, cap) catch return false;
            @memset(hits, 0);
            @memset(offsets, 0);
            @memset(scores, 0);
            var r: u64 = 0;
            while (r < repeat) : (r += 1) {
                status = 0;
                const t0 = holo_index_monotonic_seconds();
                if (is_and) {
                    count = holo_store_match_ex(store_handle, query.ptr, hits.ptr, offsets.ptr, cap, &status);
                } else {
                    count = holo_store_match_phrase_ex(store_handle, query.ptr, effective_gap, hits.ptr, offsets.ptr, scores.ptr, cap, &status);
                }
                elapsed = holo_index_monotonic_seconds() - t0;
                total_elapsed += elapsed;
            }
            reason = std.mem.sliceTo(holo_store_last_query_reason(store_handle), 0);
            v1_state = std.mem.sliceTo(holo_store_index_v1_state_name(store_handle), 0);
            state_name = switch (holo_store_text_index_state(store_handle)) {
                0 => "none",
                1 => "valid",
                2 => "stale",
                else => "unknown",
            };
            source_text = if (status == 2)
                "none"
            else if (status == 1)
                "scan"
            else if (backend == 2)
                "legacy"
            else if (backend != 1 and std.mem.eql(u8, v1_state, "ok"))
                "v1"
            else
                "legacy";
            peak_rss = holo_index_process_peak_rss_bytes();
        }
        const status_text = queryStatusName(status);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, "{\"query\":") catch return false;
        appendJsonFull(&out, allocator, items[4]) catch return false;
        out.appendSlice(allocator, ",\"mode\":") catch return false;
        appendJsonFull(&out, allocator, mode) catch return false;
        if (is_score) {
            out.appendSlice(allocator, ",\"gap\":null") catch return false;
        } else {
            out.print(allocator, ",\"gap\":{d}", .{gap}) catch return false;
        }
        out.appendSlice(allocator, ",\"requested_source\":") catch return false;
        appendJsonFull(&out, allocator, backendName(backend)) catch return false;
        out.appendSlice(allocator, ",\"source\":") catch return false;
        appendJsonFull(&out, allocator, source_text) catch return false;
        out.appendSlice(allocator, ",\"status\":") catch return false;
        appendJsonFull(&out, allocator, status_text) catch return false;
        out.appendSlice(allocator, ",\"index_state\":") catch return false;
        appendJsonFull(&out, allocator, state_name) catch return false;
        out.appendSlice(allocator, ",\"v1_state\":") catch return false;
        appendJsonFull(&out, allocator, v1_state) catch return false;
        out.appendSlice(allocator, ",\"reason\":") catch return false;
        appendJsonFull(&out, allocator, reason) catch return false;
        out.print(allocator, ",\"count\":{d},\"repeat\":{d},\"query_us\":{d},\"query_total_us\":{d},\"peak_rss_bytes\":{d},\"hits\":[",
            .{ count, repeat, @as(u64, @intFromFloat(elapsed * 1_000_000.0)), @as(u64, @intFromFloat(total_elapsed * 1_000_000.0)), peak_rss }) catch return false;
        var i: usize = 0;
        while (i < count) : (i += 1) {
            if (i > 0) out.append(allocator, ',') catch return false;
            out.print(allocator, "{d}", .{hits[i]}) catch return false;
        }
        out.appendSlice(allocator, "],\"offsets\":[") catch return false;
        i = 0;
        while (i < count) : (i += 1) {
            if (i > 0) out.append(allocator, ',') catch return false;
            out.print(allocator, "{d}", .{offsets[i]}) catch return false;
        }
        if (is_and) {
            out.appendSlice(allocator, "],\"scores\":null}\n") catch return false;
        } else {
            out.appendSlice(allocator, "],\"scores\":[") catch return false;
            i = 0;
            while (i < count) : (i += 1) {
                if (i > 0) out.append(allocator, ',') catch return false;
                out.print(allocator, "{d:.17}", .{scores[i]}) catch return false;
            }
            out.appendSlice(allocator, "]}\n") catch return false;
        }
        emitRaw(out.items);
        return true;
    }
    indexUsage();
    return false;
}

/// Reports how a query was answered, separately from the index state: an
/// answer can be complete (degraded) even when the index is not usable.
fn cmdStoreQuery(items: [][:0]const u8) bool {
    if (items.len < 4) {
        std.debug.print("store-query: usage: holotheca store-query [--phrase] <store-dir> <query>\n", .{});
        return false;
    }
    var at: usize = 2;
    var phrase = false;
    var backend: ?c_int = null;
    while (at < items.len) : (at += 1) {
        if (std.mem.eql(u8, items[at], "--phrase")) {
            phrase = true;
        } else if (std.mem.eql(u8, items[at], "--backend")) {
            if (at + 1 >= items.len) {
                std.debug.print("store-query: --backend needs auto|scan|legacy|v1\n", .{});
                return false;
            }
            backend = backendFromName(items[at + 1]) orelse {
                std.debug.print("store-query: unknown --backend {s}\n", .{items[at + 1]});
                return false;
            };
            at += 1;
        } else {
            break;
        }
    }
    if (items.len < at + 2) {
        std.debug.print("store-query: usage: holotheca store-query [--phrase] [--backend auto|scan|legacy|v1] <store-dir> <query>\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    const dir = allocSentinel(allocator, items[at]) orelse return false;
    defer allocator.free(dir);
    const query = allocSentinel(allocator, items[at + 1]) orelse return false;
    defer allocator.free(query);
    var error_buf: [1024]u8 = undefined;
    const store = holo_store_open(dir.ptr, &error_buf, error_buf.len);
    if (store == null) {
        std.debug.print("store-query: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        return false;
    }
    defer holo_store_free(store);
    if (backend) |b| {
        _ = holo_store_set_text_backend(store, b);
    }
    const state = holo_store_text_index_state(store);
    const total = holo_store_node_count(store);
    const hits = allocator.alloc(usize, total + 1) catch return false;
    defer allocator.free(hits);
    var status: c_int = 0;
    const count = if (phrase)
        holo_store_match_phrase_ex(store, query.ptr, 0, hits.ptr, null, null, hits.len, &status)
    else
        holo_store_match_ex(store, query.ptr, hits.ptr, null, hits.len, &status);
    const v1_state = std.mem.sliceTo(holo_store_index_v1_state_name(store), 0);
    const v1_reason = std.mem.sliceTo(holo_store_index_v1_reason(store), 0);
    const actual_reason = std.mem.sliceTo(holo_store_last_query_reason(store), 0);
    var reason: []const u8 = actual_reason;
    if (reason.len == 0) {
        if (status == 1) {
            reason = if (state == 1)
                "the index became unusable during the query; answered by scanning"
            else
                "no usable index; answered by scanning";
        } else if (status == 2) {
            reason = "the query could not complete (out of memory); the count is not a result";
        } else {
            reason = "";
        }
    }
    const source: []const u8 = if (status == 2)
        "none"
    else if (status == 1)
        "scan"
    else if ((backend orelse 0) == 2)
        "legacy"
    else if ((backend orelse 0) != 1 and std.mem.eql(u8, v1_state, "ok"))
        "v1"
    else
        "legacy";
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    out.print(allocator, "{{\"count\":{d},\"status\":\"{s}\",\"index_state\":\"{s}\",\"reason\":",
        .{ count, queryStatusName(status), textIndexStateName(state) }) catch return false;
    appendJsonFull(&out, allocator, reason) catch return false;
    out.appendSlice(allocator, ",\"source\":") catch return false;
    appendJsonFull(&out, allocator, source) catch return false;
    out.appendSlice(allocator, ",\"v1_state\":") catch return false;
    appendJsonFull(&out, allocator, v1_state) catch return false;
    out.appendSlice(allocator, ",\"v1_reason\":") catch return false;
    appendJsonFull(&out, allocator, v1_reason) catch return false;
    out.appendSlice(allocator, "}\n") catch return false;
    emitRaw(out.items);
    return true;
}

fn textIndexStateName(state: c_int) []const u8 {
    return switch (state) {
        0 => "none",
        1 => "valid",
        2 => "stale",
        else => "unknown",
    };
}

fn queryStatusName(status: c_int) []const u8 {
    return switch (status) {
        0 => "ok",
        1 => "degraded",
        2 => "failed",
        else => "unknown",
    };
}

// Managed snapshots (plan tasks S1-S5). The struct layout mirrors
// include/holo/store.h exactly; it is declared by hand like the other C ABI
// types in this file.
const HoloSnapshotInfo = extern struct {
    generation: [32]u8,
    source_sha256: [65]u8,
    data_id: [65]u8,
    index_id: [65]u8,
    text_key: [256]u8,
    algorithm: [32]u8,
    index_definition_id: [65]u8,
    nodes: i64,
    edges: i64,
};

extern fn holo_store_is_managed(dir: [*:0]const u8) c_int;
extern fn holo_snapshot_import(source_dir: [*:0]const u8, root_dir: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_snapshot_current(root_dir: [*:0]const u8, out: *HoloSnapshotInfo, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_snapshot_list(root_dir: [*:0]const u8, out: ?[*][32]u8, cap: usize) usize;
extern fn holo_snapshot_verify(root_dir: [*:0]const u8, generation: ?[*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_snapshot_rebuild_index(root_dir: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_snapshot_rollback(root_dir: [*:0]const u8, generation: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;

const HoloSnapshotReclaim = extern struct {
    generation: [32]u8,
    bytes: i64,
    is_current: c_int,
    is_fallback: c_int,
    is_retained: c_int,
    has_reader: c_int,
    manifest_ok: c_int,
    deep_verified: c_int,
    candidate: c_int,
    reason: [128]u8,
};
extern fn holo_snapshot_reclaim_preview(root_dir: [*:0]const u8, out: ?[*]HoloSnapshotReclaim, cap: usize) usize;
extern fn holo_snapshot_reclaim(root_dir: [*:0]const u8, generation: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
extern fn holo_snapshot_retain(root_dir: [*:0]const u8, generation: [*:0]const u8, retained: c_int, error_out: [*]u8, error_len: usize) c_int;

fn zigSlice(buffer: []const u8) []const u8 {
    const end = std.mem.indexOfScalar(u8, buffer, 0) orelse buffer.len;
    return buffer[0..end];
}

fn cmdSnapshot(items: [][:0]const u8) bool {
    if (items.len < 4) {
        std.debug.print("snapshot: usage: holotheca snapshot <import|current|list|verify|rebuild-index|rollback> <root> [source|generation]\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    const action = items[2];
    const root = allocSentinel(allocator, items[3]) orelse return false;
    defer allocator.free(root);
    var error_buf: [1024]u8 = undefined;

    if (std.mem.eql(u8, action, "import")) {
        if (items.len < 5) {
            std.debug.print("snapshot import: usage: holotheca snapshot import <source-dir> <root-dir>\n", .{});
            return false;
        }
        // For import the first path is the source and the second is the root.
        const source = root;
        const target = allocSentinel(allocator, items[4]) orelse return false;
        defer allocator.free(target);
        if (holo_snapshot_import(source.ptr, target.ptr, &error_buf, error_buf.len) != 0) {
            std.debug.print("snapshot import: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        var info: HoloSnapshotInfo = undefined;
        if (holo_snapshot_current(target.ptr, &info, &error_buf, error_buf.len) != 0) {
            std.debug.print("snapshot import: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        var out: [1024]u8 = undefined;
        const text = std.fmt.bufPrint(&out, "{{\"imported\":true,\"generation\":\"{s}\",\"data_id\":\"{s}\",\"index_id\":\"{s}\",\"text_key\":\"{s}\",\"nodes\":{d},\"edges\":{d}}}\n", .{
            zigSlice(&info.generation), zigSlice(&info.data_id), zigSlice(&info.index_id), zigSlice(&info.text_key), info.nodes, info.edges,
        }) catch return false;
        emitRaw(text);
        return true;
    }
    if (std.mem.eql(u8, action, "current")) {
        var info: HoloSnapshotInfo = undefined;
        if (holo_snapshot_current(root.ptr, &info, &error_buf, error_buf.len) != 0) {
            std.debug.print("snapshot current: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        var out: [1536]u8 = undefined;
        const text = std.fmt.bufPrint(&out, "{{\"generation\":\"{s}\",\"source_sha256\":\"{s}\",\"data_id\":\"{s}\",\"index_id\":\"{s}\",\"text_key\":\"{s}\",\"algorithm\":\"{s}\",\"index_definition_id\":\"{s}\",\"nodes\":{d},\"edges\":{d}}}\n", .{
            zigSlice(&info.generation), zigSlice(&info.source_sha256), zigSlice(&info.data_id), zigSlice(&info.index_id), zigSlice(&info.text_key), zigSlice(&info.algorithm), zigSlice(&info.index_definition_id), info.nodes, info.edges,
        }) catch return false;
        emitRaw(text);
        return true;
    }
    if (std.mem.eql(u8, action, "list")) {
        const count = holo_snapshot_list(root.ptr, null, 0);
        const names = allocator.alloc([32]u8, count) catch return false;
        defer allocator.free(names);
        _ = holo_snapshot_list(root.ptr, names.ptr, names.len);
        const out = allocator.alloc(u8, count * 40 + 32) catch return false;
        defer allocator.free(out);
        var stream = std.Io.Writer.fixed(out);
        stream.writeAll("{\"generations\":[") catch return false;
        var i: usize = 0;
        while (i < count) : (i += 1) {
            if (i != 0) stream.writeAll(",") catch return false;
            stream.print("\"{s}\"", .{zigSlice(&names[i])}) catch return false;
        }
        stream.writeAll("]}\n") catch return false;
        emitRaw(stream.buffered());
        return true;
    }
    if (std.mem.eql(u8, action, "verify")) {
        const generation: ?[*:0]const u8 = if (items.len >= 5) blk: {
            const name = allocSentinel(allocator, items[4]) orelse return false;
            break :blk name.ptr;
        } else null;
        if (holo_snapshot_verify(root.ptr, generation, &error_buf, error_buf.len) != 0) {
            std.debug.print("snapshot verify: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        emitRaw("{\"verified\":true}\n");
        return true;
    }
    if (std.mem.eql(u8, action, "rebuild-index")) {
        if (holo_snapshot_rebuild_index(root.ptr, &error_buf, error_buf.len) != 0) {
            std.debug.print("snapshot rebuild-index: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        var info: HoloSnapshotInfo = undefined;
        if (holo_snapshot_current(root.ptr, &info, &error_buf, error_buf.len) != 0) {
            std.debug.print("snapshot rebuild-index: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        var out: [256]u8 = undefined;
        const text = std.fmt.bufPrint(&out, "{{\"rebuilt\":true,\"generation\":\"{s}\",\"index_id\":\"{s}\"}}\n", .{
            zigSlice(&info.generation), zigSlice(&info.index_id),
        }) catch return false;
        emitRaw(text);
        return true;
    }
    if (std.mem.eql(u8, action, "rollback")) {
        if (items.len < 5) {
            std.debug.print("snapshot rollback: usage: holotheca snapshot rollback <root> <generation>\n", .{});
            return false;
        }
        const name = allocSentinel(allocator, items[4]) orelse return false;
        defer allocator.free(name);
        if (holo_snapshot_rollback(root.ptr, name.ptr, &error_buf, error_buf.len) != 0) {
            std.debug.print("snapshot rollback: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        var out: [128]u8 = undefined;
        const text = std.fmt.bufPrint(&out, "{{\"rolled_back\":\"{s}\"}}\n", .{items[4]}) catch return false;
        emitRaw(text);
        return true;
    }
    if (std.mem.eql(u8, action, "reclaim")) {
        if (items.len < 5) {
            // Preview only: deleting anything needs an explicit generation.
            const count = holo_snapshot_reclaim_preview(root.ptr, null, 0);
            const entries = allocator.alloc(HoloSnapshotReclaim, count) catch return false;
            defer allocator.free(entries);
            _ = holo_snapshot_reclaim_preview(root.ptr, entries.ptr, entries.len);
            const out = allocator.alloc(u8, count * 512 + 64) catch return false;
            defer allocator.free(out);
            var stream = std.Io.Writer.fixed(out);
            stream.writeAll("{\"generations\":[") catch return false;
            var i: usize = 0;
            while (i < count) : (i += 1) {
                if (i != 0) stream.writeAll(",") catch return false;
                stream.print(
                    "{{\"generation\":\"{s}\",\"bytes\":{d},\"candidate\":{s},\"is_current\":{s},\"is_fallback\":{s},\"is_retained\":{s},\"has_reader\":{s},\"manifest_ok\":{s},\"deep_verified\":{s},\"reason\":\"{s}\"}}",
                    .{
                        zigSlice(&entries[i].generation),
                        entries[i].bytes,
                        if (entries[i].candidate != 0) "true" else "false",
                        if (entries[i].is_current != 0) "true" else "false",
                        if (entries[i].is_fallback != 0) "true" else "false",
                        if (entries[i].is_retained != 0) "true" else "false",
                        if (entries[i].has_reader != 0) "true" else "false",
                        if (entries[i].manifest_ok != 0) "true" else "false",
                        if (entries[i].deep_verified != 0) "true" else "false",
                        zigSlice(&entries[i].reason),
                    },
                ) catch return false;
            }
            stream.writeAll("]}\n") catch return false;
            emitRaw(stream.buffered());
            return true;
        }
        const name = allocSentinel(allocator, items[4]) orelse return false;
        defer allocator.free(name);
        if (holo_snapshot_reclaim(root.ptr, name.ptr, &error_buf, error_buf.len) != 0) {
            std.debug.print("snapshot reclaim: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        var out: [128]u8 = undefined;
        const text = std.fmt.bufPrint(&out, "{{\"reclaimed\":\"{s}\"}}\n", .{items[4]}) catch return false;
        emitRaw(text);
        return true;
    }
    if (std.mem.eql(u8, action, "retain") or std.mem.eql(u8, action, "unretain")) {
        if (items.len < 5) {
            std.debug.print("snapshot {s}: usage: holotheca snapshot {s} <root> <generation>\n", .{ action, action });
            return false;
        }
        const name = allocSentinel(allocator, items[4]) orelse return false;
        defer allocator.free(name);
        const retained: c_int = if (std.mem.eql(u8, action, "retain")) 1 else 0;
        if (holo_snapshot_retain(root.ptr, name.ptr, retained, &error_buf, error_buf.len) != 0) {
            std.debug.print("snapshot {s}: {s}\n", .{ action, std.mem.sliceTo(&error_buf, 0) });
            return false;
        }
        var out: [160]u8 = undefined;
        const text = std.fmt.bufPrint(&out, "{{\"{s}\":\"{s}\"}}\n", .{ action, items[4] }) catch return false;
        emitRaw(text);
        return true;
    }
    std.debug.print("snapshot: unknown action '{s}'\n", .{action});
    return false;
}

fn cmdAlign(items: [][:0]const u8) bool {
    if (items.len < 4) {
        std.debug.print("align: usage: holotheca align <haystack-file> <needle> [--min <bp>]\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    const path = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(path);
    const bytes = readFileBytesLimited(allocator, path, 64 * 1024 * 1024) orelse {
        std.debug.print("align: cannot read {s}\n", .{items[2]});
        return false;
    };
    defer allocator.free(bytes);
    const haystack = allocSentinel(allocator, bytes) orelse return false;
    defer allocator.free(haystack);
    const needle = allocSentinel(allocator, items[3]) orelse return false;
    defer allocator.free(needle);
    var min_ratio: c_uint = 8000;
    var index: usize = 4;
    while (index < items.len) : (index += 1) {
        if (std.mem.eql(u8, items[index], "--min") and index + 1 < items.len) {
            min_ratio = std.fmt.parseInt(u16, items[index + 1], 10) catch 8000;
            index += 1;
        }
    }
    var result = HoloAlignResult{ .start = 0, .end = 0, .ratio = 0, .status = 2 };
    if (holo_align(haystack.ptr, needle.ptr, min_ratio, &result) != 0) {
        std.debug.print("align: invalid arguments\n", .{});
        return false;
    }
    const status = switch (result.status) {
        0 => "exact",
        1 => "fuzzy",
        else => "ungrounded",
    };
    var out: [256]u8 = undefined;
    const text = std.fmt.bufPrint(&out, "{{\"status\":\"{s}\",\"ratio\":{d},\"start\":{d},\"end\":{d}}}\n", .{ status, result.ratio, result.start, result.end }) catch return false;
    emitRaw(text);
    return true;
}
fn searchFail(code: []const u8, msg: []const u8, exit_code: u8) noreturn {
    std.debug.print("holotheca: {s}: {s}\n", .{ code, msg });
    std.process.exit(exit_code);
}

fn searchAppendSqlIdent(list: *std.ArrayList(u8), allocator: std.mem.Allocator, name: []const u8) bool {
    list.append(allocator, '"') catch return false;
    for (name) |c| {
        if (c == '"') list.append(allocator, '"') catch return false;
        list.append(allocator, c) catch return false;
    }
    list.append(allocator, '"') catch return false;
    return true;
}

fn searchAppendSqlLiteral(list: *std.ArrayList(u8), allocator: std.mem.Allocator, text: []const u8) bool {
    list.append(allocator, '\'') catch return false;
    for (text) |c| {
        if (c == '\'') list.append(allocator, '\'') catch return false;
        list.append(allocator, c) catch return false;
    }
    list.append(allocator, '\'') catch return false;
    return true;
}

const ProductPlugin = struct {
    registry: ?*anyopaque,
    selected: c_int,
    cap: [64]u8,
    lock_path: []const u8,

    fn open(lock_path: []const u8, comptime capability: [:0]const u8) ?ProductPlugin {
        const allocator = std.heap.page_allocator;
        const registry = holo_registry_new() orelse {
            std.debug.print("holotheca: E_PLUGIN_INIT: cannot allocate plugin registry\n", .{});
            return null;
        };
        const lock_z = allocSentinel(allocator, lock_path) orelse {
            holo_registry_free(registry);
            std.debug.print("holotheca: E_PLUGIN_INIT: out of memory\n", .{});
            return null;
        };
        defer allocator.free(lock_z);
        var error_buf: [1024]u8 = undefined;
        if (holo_registry_load_lock(registry, lock_z.ptr, &error_buf, error_buf.len) != 0) {
            std.debug.print("holotheca: E_PLUGIN_LOAD: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            holo_registry_free(registry);
            return null;
        }
        const count = holo_registry_count(registry);
        if (count <= 0) {
            std.debug.print("holotheca: E_PLUGIN_LOAD: lock contains no plugin: {s}\n", .{lock_path});
            holo_registry_free(registry);
            return null;
        }
        var pi: c_int = 0;
        while (pi < count) : (pi += 1) {
            if (holo_registry_probe(registry, pi, &error_buf, error_buf.len) != 0) {
                std.debug.print("holotheca: E_PLUGIN_PROBE: index={d} {s}\n", .{ pi, std.mem.sliceTo(&error_buf, 0) });
                holo_registry_free(registry);
                return null;
            }
        }
        var capbuf: [64]u8 = undefined;
        @memset(&capbuf, 0);
        if (capability.len >= capbuf.len) {
            holo_registry_free(registry);
            return null;
        }
        @memcpy(capbuf[0..capability.len], capability);
        capbuf[capability.len] = 0;
        const selected = holo_registry_select(registry, @ptrCast(&capbuf), &error_buf, error_buf.len);
        if (selected < 0) {
            std.debug.print("holotheca: E_PLUGIN_SELECT: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            holo_registry_free(registry);
            return null;
        }
        var self: ProductPlugin = .{ .registry = registry, .selected = selected, .cap = undefined, .lock_path = lock_path };
        @memset(&self.cap, 0);
        @memcpy(self.cap[0..capability.len], capability);
        self.cap[capability.len] = 0;
        std.debug.print("holotheca: plugin-enabled {s} via {s} selected={d}\n", .{ capability, lock_path, selected });
        return self;
    }

    fn close(self: *ProductPlugin) void {
        if (self.registry) |r| holo_registry_free(r);
        self.registry = null;
    }

    fn call(self: *ProductPlugin, comptime op: [:0]const u8, args: []const u8, out: *?[*]u8, out_len: *usize) bool {
        var error_buf: [1024]u8 = undefined;
        const rc = holo_registry_call_checked(self.registry, self.selected, op.ptr, @ptrCast(&self.cap),
            if (args.len == 0) null else args.ptr, args.len, out, out_len, &error_buf, error_buf.len);
        if (rc != 0) {
            std.debug.print("holotheca: E_PLUGIN_CALL: op={s} rc={d}: {s}\n", .{ op, rc, std.mem.sliceTo(&error_buf, 0) });
            return false;
        }
        return true;
    }
};

var g_search_cancel: std.atomic.Value(bool) = .init(false);
fn productSourcesCancel(_: ?*anyopaque) callconv(.c) c_int {
    return if (g_search_cancel.load(.seq_cst)) 1 else 0;
}
fn searchCancelHandler(sig: c_int) callconv(.c) void {
    _ = sig;
    g_search_cancel.store(true, .seq_cst);
}
extern fn signal(sig: c_int, handler: ?*const fn (c_int) callconv(.c) void) ?*const fn (c_int) callconv(.c) void;
extern fn GetTickCount64() u64;

fn productReadFile(allocator: std.mem.Allocator, path: []const u8, max: usize) ?[]u8 {
    const path_z = allocSentinel(allocator, path) orelse return null;
    defer allocator.free(path_z);
    const handle = holo_fopen(path_z.ptr, "rb") orelse return null;
    defer _ = fclose(handle);
    if (fseek(handle, 0, SEEK_END) != 0) return null;
    const size = ftell(handle);
    if (size < 0 or @as(usize, @intCast(size)) > max) return null;
    if (fseek(handle, 0, SEEK_SET) != 0) return null;
    const buf = allocator.alloc(u8, @intCast(size)) catch return null;
    if (buf.len > 0 and fread(buf.ptr, 1, buf.len, handle) != buf.len) {
        allocator.free(buf);
        return null;
    }
    return buf;
}

fn productAppendFrame(list: *std.ArrayList(u8), allocator: std.mem.Allocator, bytes: []const u8) bool {
    var lb: [4]u8 = undefined;
    putU32(&lb, @intCast(bytes.len));
    list.appendSlice(allocator, &lb) catch return false;
    list.appendSlice(allocator, bytes) catch return false;
    return true;
}

fn productBuildPluginArgs(allocator: std.mem.Allocator, query: []const u8, table_bytes: []const u8, domain: ?[]const u8) ?std.ArrayList(u8) {
    var list: std.ArrayList(u8) = .empty;
    if (!productAppendFrame(&list, allocator, query) or !productAppendFrame(&list, allocator, table_bytes) or
        (domain != null and !productAppendFrame(&list, allocator, domain.?)))
    {
        list.deinit(allocator);
        return null;
    }
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(table_bytes, &digest, .{});
    list.appendSlice(allocator, &digest) catch {
        list.deinit(allocator);
        return null;
    };
    return list;
}

const PluginCosineCtx = struct {
    plugin: *ProductPlugin,
};

fn productCosineCallback(a: [*]const f64, b: [*]const f64, dim: c_int, raw_ctx: ?*anyopaque) callconv(.c) f64 {
    const nan = std.math.nan(f64);
    const raw = raw_ctx orelse return nan;
    const ctx: *PluginCosineCtx = @ptrCast(@alignCast(raw));
    if (dim <= 0 or dim > 4096) return nan;
    const d: usize = @intCast(dim);
    const allocator = std.heap.page_allocator;
    const args = allocator.alloc(u8, 4 + 8 * d) catch return nan;
    defer allocator.free(args);
    std.mem.writeInt(u32, args[0..4], @intCast(d), .little);
    var i: usize = 0;
    while (i < d) : (i += 1) {
        const af: f32 = @floatCast(a[i]);
        const bf: f32 = @floatCast(b[i]);
        std.mem.writeInt(u32, args[4 + 4 * i ..][0..4], @bitCast(af), .little);
        std.mem.writeInt(u32, args[4 + 4 * d + 4 * i ..][0..4], @bitCast(bf), .little);
    }
    var out: ?[*]u8 = null;
    var out_len: usize = 0;
    if (!ctx.plugin.call("cosine", args, &out, &out_len)) return nan;
    defer if (out) |p| holo_registry_free_response(p);
    if (out == null or out_len != 8) {
        std.debug.print("holotheca: E_PLUGIN_CALL: semantic cosine returned {d} bytes (want 8)\n", .{out_len});
        return nan;
    }
    const v: f64 = @bitCast(std.mem.readInt(u64, out.?[0..8], .little));
    if (!std.math.isFinite(v)) return nan;
    return v;
}

fn cmdSearchSemantic(items: [][:0]const u8) void {
    const allocator = std.heap.page_allocator;
    var index: ?[]const u8 = null; var qvec: ?[]const u8 = null;
    var plugin_lock: ?[]const u8 = null;
    var channel: []const u8 = "semantic"; var top: usize = 10; var offset: usize = 0; var kconst: usize = 60; var allow_fb = false; var i: usize = 3;
    while (i < items.len) : (i += 1) {
        const arg = std.mem.span(items[i].ptr);
        if (std.mem.eql(u8, arg, "--query-vector")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--query-vector needs a value", 2); i += 1; qvec = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--channel")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--channel needs semantic|lexical|hybrid", 2); i += 1; channel = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--top")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--top needs a value", 2); i += 1; top = std.fmt.parseInt(usize, std.mem.span(items[i].ptr), 10) catch searchFail("E_USAGE", "invalid --top", 2); continue; }
        if (std.mem.eql(u8, arg, "--offset")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--offset needs a value", 2); i += 1; offset = std.fmt.parseInt(usize, std.mem.span(items[i].ptr), 10) catch searchFail("E_USAGE", "invalid --offset", 2); continue; }
        if (std.mem.eql(u8, arg, "--k")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--k needs a value", 2); i += 1; kconst = std.fmt.parseInt(usize, std.mem.span(items[i].ptr), 10) catch searchFail("E_USAGE", "invalid --k", 2); continue; }
        if (std.mem.eql(u8, arg, "--allow-lexical-fallback")) { allow_fb = true; continue; }
        if (std.mem.eql(u8, arg, "--plugin-lock")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--plugin-lock needs a path", 2); i += 1; plugin_lock = std.mem.span(items[i].ptr); continue; }
        if (std.mem.startsWith(u8, arg, "--")) searchFail("E_USAGE", "unsupported search semantic option", 2);
        if (index == null) { index = arg; continue; }
        searchFail("E_USAGE", "unexpected argument", 2);
    }
    if (index == null or qvec == null) searchFail("E_USAGE", "usage: holotheca search semantic <index.json> --query-vector x,y [--channel semantic|lexical|hybrid] [--top K] [--offset N] [--k 60] [--allow-lexical-fallback]", 2);
    const iz = allocSentinel(allocator, index.?) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(iz);
    const qz = allocSentinel(allocator, qvec.?) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(qz);
    const cz = allocSentinel(allocator, channel) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(cz);
    var errbuf: [1024]u8 = undefined; var out_json: ?[*:0]u8 = null;
    var rc: c_int = 0;
    var plugin_storage: ProductPlugin = undefined;
    var plugin_active = false;
    defer if (plugin_active) plugin_storage.close();
    if (plugin_lock) |lock| {
        plugin_storage = ProductPlugin.open(lock, "text_semantic.v1") orelse std.process.exit(5);
        plugin_active = true;
        var cos_ctx: PluginCosineCtx = .{ .plugin = &plugin_storage };
        rc = holo_semantic_search_plugin_json(iz.ptr, qz.ptr, cz.ptr, @intCast(top), @intCast(offset), @intCast(kconst), if (allow_fb) 1 else 0, productCosineCallback, &cos_ctx, &out_json, &errbuf, errbuf.len);
    } else {
        rc = holo_semantic_search_json(iz.ptr, qz.ptr, cz.ptr, @intCast(top), @intCast(offset), @intCast(kconst), if (allow_fb) 1 else 0, &out_json, &errbuf, errbuf.len);
    }
    if (rc != 0) { std.debug.print("holotheca: E_SEMANTIC: {s}\n", .{std.mem.sliceTo(&errbuf, 0)}); std.process.exit(1); }
    emitRaw(std.mem.span(out_json.?)); emitRaw("\n"); holo_semantic_free(out_json);
    if (!sqlOutputOk()) std.process.exit(1);
}

fn cmdSearchPinyin(items: [][:0]const u8) void {
    const allocator = std.heap.page_allocator;
    var bundle: ?[]const u8 = null; var table: ?[]const u8 = null; var column: ?[]const u8 = null;
    var query: ?[]const u8 = null; var ptable: ?[]const u8 = null;
    var plugin_lock: ?[]const u8 = null;
    var input_mode: []const u8 = "pinyin"; var tone_mode: []const u8 = "strict"; var top: usize = 10; var i: usize = 3;
    while (i < items.len) : (i += 1) {
        const arg = std.mem.span(items[i].ptr);
        if (std.mem.eql(u8, arg, "--table")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--table needs a value", 2); i += 1; table = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--column")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--column needs a value", 2); i += 1; column = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--query")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--query needs a value", 2); i += 1; query = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--pinyin-table")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--pinyin-table needs a value", 2); i += 1; ptable = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--input")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--input needs pinyin|latin", 2); i += 1; input_mode = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--tone")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--tone needs strict|ignore", 2); i += 1; tone_mode = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--top")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--top needs a value", 2); i += 1; top = std.fmt.parseInt(usize, std.mem.span(items[i].ptr), 10) catch searchFail("E_USAGE", "invalid --top", 2); continue; }
        if (std.mem.eql(u8, arg, "--plugin-lock")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--plugin-lock needs a path", 2); i += 1; plugin_lock = std.mem.span(items[i].ptr); continue; }
        if (std.mem.startsWith(u8, arg, "--")) searchFail("E_USAGE", "unsupported search pinyin option", 2);
        if (bundle == null) { bundle = arg; continue; }
        searchFail("E_USAGE", "unexpected argument", 2);
    }
    if (bundle == null or table == null or column == null or query == null or ptable == null) searchFail("E_USAGE", "usage: holotheca search pinyin <bundle> --table T --column C --query Q --pinyin-table <tsv> [--input pinyin|latin] [--tone strict|ignore] [--top K]", 2);
    const bz = allocSentinel(allocator, bundle.?) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(bz);
    const tz = allocSentinel(allocator, table.?) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(tz);
    const cz = allocSentinel(allocator, column.?) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(cz);
    const qz = allocSentinel(allocator, query.?) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(qz);
    const pz = allocSentinel(allocator, ptable.?) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(pz);
    const iz = allocSentinel(allocator, input_mode) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(iz);
    const tz2 = allocSentinel(allocator, tone_mode) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(tz2);
    var errbuf: [1024]u8 = undefined; var out_json: ?[*:0]u8 = null;
    var rc: c_int = 0;
    if (plugin_lock) |lock| {
        if (!std.mem.eql(u8, input_mode, "pinyin") or !std.mem.eql(u8, tone_mode, "strict"))
            searchFail("E_UNSUPPORTED", "plugin pinyin lookup supports --input pinyin --tone strict only", 2);
        var plugin_storage = ProductPlugin.open(lock, "text_pinyin.v1") orelse std.process.exit(5);
        defer plugin_storage.close();
        const table_bytes = productReadFile(allocator, ptable.?, 64 * 1024 * 1024) orelse searchFail("E_PINYIN", "cannot read pinyin table for plugin", 1);
        defer allocator.free(table_bytes);
        var args = productBuildPluginArgs(allocator, query.?, table_bytes, null) orelse searchFail("E_INTERNAL", "out of memory building pinyin plugin args", 1);
        defer args.deinit(allocator);
        var raw_out: ?[*]u8 = null;
        var raw_len: usize = 0;
        if (!plugin_storage.call("lookup", args.items, &raw_out, &raw_len)) std.process.exit(5);
        defer if (raw_out) |p| holo_registry_free_response(p);
        const raw = raw_out orelse searchFail("E_PLUGIN_RESPONSE", "pinyin plugin returned no response", 5);
        if (raw_len < 4) searchFail("E_PLUGIN_RESPONSE", "pinyin plugin response is truncated", 5);
        rc = holo_pinyin_plugin_search_json(bz.ptr, tz.ptr, cz.ptr, qz.ptr, pz.ptr, iz.ptr, tz2.ptr, raw, raw_len, @intCast(top), &out_json, &errbuf, errbuf.len);
    } else {
        rc = holo_pinyin_search_json(bz.ptr, tz.ptr, cz.ptr, qz.ptr, pz.ptr, iz.ptr, tz2.ptr, @intCast(top), &out_json, &errbuf, errbuf.len);
    }
    if (rc != 0) { std.debug.print("holotheca: E_PINYIN: {s}\n", .{std.mem.sliceTo(&errbuf, 0)}); std.process.exit(1); }
    emitRaw(std.mem.span(out_json.?)); emitRaw("\n"); holo_pinyin_free(out_json);
    if (!sqlOutputOk()) std.process.exit(1);
}

fn cmdSearchSynonyms(items: [][:0]const u8) void {
    const allocator = std.heap.page_allocator;
    var bundle: ?[]const u8 = null;
    var table: ?[]const u8 = null;
    var column: ?[]const u8 = null;
    var query: ?[]const u8 = null;
    var dict_path: ?[]const u8 = null;
    var plugin_lock: ?[]const u8 = null;
    var domain: []const u8 = "*";
    var profile: []const u8 = "original";
    var all_terms = false;
    var max_per: usize = 16;
    var max_total: usize = 64;
    var top: usize = 10;
    var i: usize = 3;
    while (i < items.len) : (i += 1) {
        const arg = std.mem.span(items[i].ptr);
        if (std.mem.eql(u8, arg, "--table")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--table needs a value", 2); i += 1; table = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--column")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--column needs a value", 2); i += 1; column = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--query")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--query needs a value", 2); i += 1; query = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--dict")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--dict needs a value", 2); i += 1; dict_path = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--domain")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--domain needs a value", 2); i += 1; domain = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--profile")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--profile needs a value", 2); i += 1; profile = std.mem.span(items[i].ptr); continue; }
        if (std.mem.eql(u8, arg, "--all-terms")) { all_terms = true; continue; }
        if (std.mem.eql(u8, arg, "--max-expansions")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--max-expansions needs a value", 2); i += 1; max_per = std.fmt.parseInt(usize, std.mem.span(items[i].ptr), 10) catch searchFail("E_USAGE", "invalid --max-expansions", 2); continue; }
        if (std.mem.eql(u8, arg, "--max-total")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--max-total needs a value", 2); i += 1; max_total = std.fmt.parseInt(usize, std.mem.span(items[i].ptr), 10) catch searchFail("E_USAGE", "invalid --max-total", 2); continue; }
        if (std.mem.eql(u8, arg, "--top")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--top needs a value", 2); i += 1; top = std.fmt.parseInt(usize, std.mem.span(items[i].ptr), 10) catch searchFail("E_USAGE", "invalid --top", 2); continue; }
        if (std.mem.eql(u8, arg, "--plugin-lock")) { if (i + 1 >= items.len) searchFail("E_USAGE", "--plugin-lock needs a path", 2); i += 1; plugin_lock = std.mem.span(items[i].ptr); continue; }
        if (std.mem.startsWith(u8, arg, "--")) searchFail("E_USAGE", "unsupported search synonyms option", 2);
        if (bundle == null) { bundle = arg; continue; }
        searchFail("E_USAGE", "unexpected argument", 2);
    }
    if (bundle == null or table == null or column == null or query == null or dict_path == null) searchFail("E_USAGE", "usage: holotheca search synonyms <bundle> --table T --column C --query Q --dict <tsv> [--domain D] [--profile ...] [--all-terms] [--max-expansions N] [--max-total N] [--top K]", 2);
    const profile_id: c_int = if (std.mem.eql(u8, profile, "original")) 0 else if (std.mem.eql(u8, profile, "nfc")) 1 else if (std.mem.eql(u8, profile, "compat")) 2 else searchFail("E_USAGE", "--profile must be original, nfc or compat", 2);
    const bz = allocSentinel(allocator, bundle.?) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(bz);
    const tz = allocSentinel(allocator, table.?) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(tz);
    const cz = allocSentinel(allocator, column.?) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(cz);
    const qz = allocSentinel(allocator, query.?) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(qz);
    const dz = allocSentinel(allocator, dict_path.?) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(dz);
    const domz = allocSentinel(allocator, domain) orelse searchFail("E_INTERNAL", "out of memory", 1); defer allocator.free(domz);
    var errbuf: [1024]u8 = undefined;
    var out_json: ?[*:0]u8 = null;
    var rc: c_int = 0;
    if (plugin_lock) |lock| {
        if (max_per != 16 or max_total != 64) searchFail("E_UNSUPPORTED", "plugin synonym expand uses its fixed limit (max 64 total)", 2);
        var plugin_storage = ProductPlugin.open(lock, "text_synonym.v1") orelse std.process.exit(5);
        defer plugin_storage.close();
        const table_bytes = productReadFile(allocator, dict_path.?, 64 * 1024 * 1024) orelse searchFail("E_SYNONYM", "cannot read synonym table for plugin", 1);
        defer allocator.free(table_bytes);
        // The plugin is a raw byte/TSV operator. Normalize both query and
        // rule term fields under the selected profile before the checked call
        // so query-side and dictionary-side spellings trigger identically.
        var norm_query: ?[*]u8 = null;
        var norm_query_len: usize = 0;
        defer if (norm_query) |p| holo_synonym_bytes_free(p);
        var norm_table: ?[*]u8 = null;
        var norm_table_len: usize = 0;
        defer if (norm_table) |p| holo_synonym_bytes_free(p);
        if (profile_id != 0) {
            if (holo_synonym_normalize_utf8(query.?.ptr, query.?.len, profile_id, &norm_query, &norm_query_len, &errbuf, errbuf.len) != 0)
                searchFail("E_SYNONYM", std.mem.sliceTo(&errbuf, 0), 1);
            if (holo_synonym_normalize_tsv(table_bytes.ptr, table_bytes.len, profile_id, &norm_table, &norm_table_len, &errbuf, errbuf.len) != 0)
                searchFail("E_SYNONYM", std.mem.sliceTo(&errbuf, 0), 1);
        }
        const plugin_query: []const u8 = if (norm_query) |p| p[0..norm_query_len] else query.?;
        const plugin_table: []const u8 = if (norm_table) |p| p[0..norm_table_len] else table_bytes;
        var args = productBuildPluginArgs(allocator, plugin_query, plugin_table, domain) orelse searchFail("E_INTERNAL", "out of memory building synonym plugin args", 1);
        defer args.deinit(allocator);
        var raw_out: ?[*]u8 = null;
        var raw_len: usize = 0;
        if (!plugin_storage.call("expand_rules", args.items, &raw_out, &raw_len)) std.process.exit(5);
        defer if (raw_out) |p| holo_registry_free_response(p);
        const raw = raw_out orelse searchFail("E_PLUGIN_RESPONSE", "synonym plugin returned no response", 5);
        if (raw_len < 4) searchFail("E_PLUGIN_RESPONSE", "synonym plugin response is truncated", 5);
        var syn_sha_buf: [65]u8 = undefined;
        holo_sha256_hex(table_bytes.ptr, table_bytes.len, &syn_sha_buf);
        const syn_sha_z = allocSentinel(allocator, &syn_sha_buf) orelse searchFail("E_INTERNAL", "out of memory", 1);
        defer allocator.free(syn_sha_z);
        rc = holo_synonyms_terms_search_json(bz.ptr, tz.ptr, cz.ptr, qz.ptr, domz.ptr, raw, raw_len, profile_id,
            if (all_terms) 1 else 0, 1, syn_sha_z.ptr, @intCast(top), &out_json, &errbuf, errbuf.len);
    } else {
        rc = holo_synonyms_search_json(bz.ptr, tz.ptr, cz.ptr, qz.ptr, dz.ptr, domz.ptr, profile_id,
            if (all_terms) 1 else 0, @intCast(max_per), @intCast(max_total), @intCast(top), &out_json, &errbuf, errbuf.len);
    }
    if (rc != 0) { std.debug.print("holotheca: E_SYNONYM: {s}\n", .{std.mem.sliceTo(&errbuf, 0)}); std.process.exit(1); }
    emitRaw(std.mem.span(out_json.?)); emitRaw("\n"); holo_synonyms_free(out_json);
    if (!sqlOutputOk()) std.process.exit(1);
}

fn cmdSearchSources(items: [][:0]const u8) void {
    const allocator = std.heap.page_allocator;
    var manifest: ?[]const u8 = null;
    var query: ?[]const u8 = null;
    var profile: []const u8 = "original";
    var dict_path: ?[]const u8 = null;
    var fuzzy_threshold: c_int = -1;
    var top: usize = 10;
    var offset: usize = 0;
    var page_token: ?[]const u8 = null;
    var allow_partial = false;
    var group_by_content = false;
    var max_handles: usize = 0;
    var max_steps: i64 = 0;
    var timeout_ms: i64 = 0;
    var cache_dir: ?[]const u8 = null;
    var i: usize = 3;
    while (i < items.len) : (i += 1) {
        const arg = std.mem.span(items[i].ptr);
        if (std.mem.eql(u8, arg, "--query")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--query needs a string", 2);
            i += 1; query = std.mem.span(items[i].ptr); continue;
        }
        if (std.mem.eql(u8, arg, "--profile")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--profile needs original|nfc|compat", 2);
            i += 1; profile = std.mem.span(items[i].ptr); continue;
        }
        if (std.mem.eql(u8, arg, "--dict")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--dict needs a dictionary path", 2);
            i += 1; dict_path = std.mem.span(items[i].ptr); continue;
        }
        if (std.mem.eql(u8, arg, "--fuzzy")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--fuzzy needs 0|1|2", 2);
            i += 1;
            const ft = std.fmt.parseInt(c_int, std.mem.span(items[i].ptr), 10) catch
                searchFail("E_USAGE", "--fuzzy needs 0|1|2", 2);
            if (ft < 0 or ft > 2) searchFail("E_USAGE", "--fuzzy needs 0|1|2", 2);
            fuzzy_threshold = ft; continue;
        }
        if (std.mem.eql(u8, arg, "--top")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--top needs a positive integer", 2);
            i += 1; top = std.fmt.parseInt(usize, std.mem.span(items[i].ptr), 10) catch
                searchFail("E_USAGE", "--top needs a positive integer", 2);
            if (top == 0) searchFail("E_USAGE", "--top must be positive", 2);
            continue;
        }
        if (std.mem.eql(u8, arg, "--offset")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--offset needs a non-negative integer", 2);
            i += 1; offset = std.fmt.parseInt(usize, std.mem.span(items[i].ptr), 10) catch
                searchFail("E_USAGE", "--offset needs a non-negative integer", 2);
            continue;
        }
        if (std.mem.eql(u8, arg, "--page-token")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--page-token needs a token", 2);
            i += 1; page_token = std.mem.span(items[i].ptr); continue;
        }
        if (std.mem.eql(u8, arg, "--allow-partial")) { allow_partial = true; continue; }
        if (std.mem.eql(u8, arg, "--group-by-content")) { group_by_content = true; continue; }
        if (std.mem.eql(u8, arg, "--max-handles")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--max-handles needs an integer", 2);
            i += 1; max_handles = std.fmt.parseInt(usize, std.mem.span(items[i].ptr), 10) catch
                searchFail("E_USAGE", "--max-handles needs an integer", 2);
            continue;
        }
        if (std.mem.eql(u8, arg, "--max-steps")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--max-steps needs an integer", 2);
            i += 1; max_steps = std.fmt.parseInt(i64, std.mem.span(items[i].ptr), 10) catch
                searchFail("E_USAGE", "--max-steps needs an integer", 2);
            continue;
        }
        if (std.mem.eql(u8, arg, "--timeout-ms")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--timeout-ms needs a positive integer", 2);
            i += 1; timeout_ms = std.fmt.parseInt(i64, std.mem.span(items[i].ptr), 10) catch
                searchFail("E_USAGE", "--timeout-ms needs an integer", 2);
            if (timeout_ms <= 0) searchFail("E_USAGE", "--timeout-ms must be positive", 2);
            continue;
        }
        if (std.mem.eql(u8, arg, "--cache-dir")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--cache-dir needs a directory path", 2);
            i += 1; cache_dir = std.mem.span(items[i].ptr); continue;
        }
        if (std.mem.startsWith(u8, arg, "--")) searchFail("E_USAGE", "unsupported search sources option", 2);
        if (manifest == null) { manifest = arg; continue; }
        searchFail("E_USAGE", "unexpected argument", 2);
    }
    if (manifest == null or query == null) searchFail("E_USAGE", "usage: holotheca search sources <manifest.json> --query Q [--profile ...] [--dict ...] [--fuzzy 0|1|2] [--top K] [--offset N] [--page-token T] [--allow-partial] [--group-by-content] [--max-handles N] [--max-steps N]", 2);
    const old_sigint = signal(2, &searchCancelHandler);
    const old_sigbreak = signal(21, &searchCancelHandler);
    defer {
        _ = signal(2, old_sigint);
        _ = signal(21, old_sigbreak);
        holo_sources_set_cancel_callback(null, null);
    }
    g_search_cancel.store(false, .seq_cst);
    holo_sources_set_cancel_callback(productSourcesCancel, null);
    const profile_id: c_int = if (std.mem.eql(u8, profile, "original")) 0
        else if (std.mem.eql(u8, profile, "nfc")) 1
        else if (std.mem.eql(u8, profile, "compat")) 2
        else searchFail("E_USAGE", "--profile must be original, nfc or compat", 2);
    const manifest_z = allocSentinel(allocator, manifest.?) orelse searchFail("E_INTERNAL", "out of memory", 1);
    defer allocator.free(manifest_z);
    const query_z = allocSentinel(allocator, query.?) orelse searchFail("E_INTERNAL", "out of memory", 1);
    defer allocator.free(query_z);
    const dict_z: ?[:0]u8 = if (dict_path) |p| (allocSentinel(allocator, p) orelse searchFail("E_INTERNAL", "out of memory", 1)) else null;
    defer if (dict_z) |p| allocator.free(p);
    const token_z: ?[:0]u8 = if (page_token) |p| (allocSentinel(allocator, p) orelse searchFail("E_INTERNAL", "out of memory", 1)) else null;
    defer if (token_z) |p| allocator.free(p);
    const cache_z: ?[:0]u8 = if (cache_dir) |p| (allocSentinel(allocator, p) orelse searchFail("E_INTERNAL", "out of memory", 1)) else null;
    defer if (cache_z) |p| allocator.free(p);
    var errbuf: [1024]u8 = undefined;
    var out_json: ?[*:0]u8 = null;
    const rc = if (cache_z) |cz| holo_sources_search_cached_json(manifest_z.ptr, query_z.ptr, profile_id,
        if (dict_z) |p| p.ptr else null, fuzzy_threshold, @intCast(top), @intCast(offset),
        if (token_z) |p| p.ptr else null, if (allow_partial) 1 else 0, if (group_by_content) 1 else 0,
        @intCast(max_handles), @intCast(max_steps), @intCast(timeout_ms), cz.ptr, &out_json, &errbuf, errbuf.len)
        else holo_sources_search_json(manifest_z.ptr, query_z.ptr, profile_id,
        if (dict_z) |p| p.ptr else null, fuzzy_threshold, @intCast(top), @intCast(offset),
        if (token_z) |p| p.ptr else null, if (allow_partial) 1 else 0, if (group_by_content) 1 else 0,
        @intCast(max_handles), @intCast(max_steps), @intCast(timeout_ms), &out_json, &errbuf, errbuf.len);
    if (rc != 0) {
        std.debug.print("holotheca: E_SOURCES: {s}\n", .{std.mem.sliceTo(&errbuf, 0)});
        std.process.exit(1);
    }
    emitRaw(std.mem.span(out_json.?));
    emitRaw("\n");
    holo_sources_free(out_json);
    if (!sqlOutputOk()) std.process.exit(1);
}

fn cmdSearchText(items: [][:0]const u8) void {
    const allocator = std.heap.page_allocator;
    // T01 freeze: holotheca search text <bundle> --table T --column C
    //   --query Q --rank bm25 [--profile original] [--top K] [--evidence]
    //   [--all-terms] [--lines]
    var bundle: ?[]const u8 = null;
    var table: ?[]const u8 = null;
    var column: ?[]const u8 = null;
    var query: ?[]const u8 = null;
    var rank: ?[]const u8 = null;
    var profile: []const u8 = "original";
    var transform: []const u8 = "none";
    var dict_path: ?[]const u8 = null;
    var fuzzy_threshold: ?usize = null;
    var top: usize = 10;
    var want_evidence = false;
    var want_lines = false;
    var all_terms = false;
    var allow_partial = false;
    var timeout_ms: u64 = 0;
    var max_rows: u64 = 0;
    var i: usize = 3;
    while (i < items.len) : (i += 1) {
        const arg = std.mem.span(items[i].ptr);
        if (std.mem.eql(u8, arg, "--table")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--table needs a table name", 2);
            i += 1; table = std.mem.span(items[i].ptr);
            continue;
        }
        if (std.mem.eql(u8, arg, "--column")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--column needs a column name", 2);
            i += 1; column = std.mem.span(items[i].ptr);
            continue;
        }
        if (std.mem.eql(u8, arg, "--query")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--query needs a query string", 2);
            i += 1; query = std.mem.span(items[i].ptr);
            continue;
        }
        if (std.mem.eql(u8, arg, "--rank")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--rank needs bm25", 2);
            i += 1; rank = std.mem.span(items[i].ptr);
            continue;
        }
        if (std.mem.eql(u8, arg, "--profile")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--profile needs original|nfc|compat", 2);
            i += 1; profile = std.mem.span(items[i].ptr);
            continue;
        }
        if (std.mem.eql(u8, arg, "--transform")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--transform needs none|tradsimpl", 2);
            i += 1; transform = std.mem.span(items[i].ptr);
            continue;
        }
        if (std.mem.eql(u8, arg, "--dict")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--dict needs a local dictionary path", 2);
            i += 1; dict_path = std.mem.span(items[i].ptr);
            continue;
        }
        if (std.mem.eql(u8, arg, "--fuzzy")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--fuzzy needs 0|1|2", 2);
            i += 1;
            const ft = std.fmt.parseInt(usize, std.mem.span(items[i].ptr), 10) catch
                searchFail("E_USAGE", "--fuzzy needs 0|1|2", 2);
            if (ft > 2) searchFail("E_USAGE", "--fuzzy needs 0|1|2", 2);
            fuzzy_threshold = ft;
            continue;
        }
        if (std.mem.eql(u8, arg, "--top")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--top needs a positive integer", 2);
            i += 1;
            top = std.fmt.parseInt(usize, std.mem.span(items[i].ptr), 10) catch
                searchFail("E_USAGE", "--top needs a positive integer", 2);
            if (top == 0 or top > 1000000) searchFail("E_USAGE", "--top must be between 1 and 1000000", 2);
            continue;
        }
        if (std.mem.eql(u8, arg, "--evidence")) { want_evidence = true; continue; }
        if (std.mem.eql(u8, arg, "--lines")) { want_lines = true; continue; }
        if (std.mem.eql(u8, arg, "--all-terms")) { all_terms = true; continue; }
        if (std.mem.eql(u8, arg, "--allow-partial")) { allow_partial = true; continue; }
        if (std.mem.eql(u8, arg, "--timeout-ms")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--timeout-ms needs a positive integer", 2);
            i += 1;
            timeout_ms = std.fmt.parseInt(u64, std.mem.span(items[i].ptr), 10) catch
                searchFail("E_USAGE", "--timeout-ms needs a positive integer", 2);
            if (timeout_ms == 0) searchFail("E_USAGE", "--timeout-ms must be positive", 2);
            continue;
        }
        if (std.mem.eql(u8, arg, "--max-rows")) {
            if (i + 1 >= items.len) searchFail("E_USAGE", "--max-rows needs a positive integer", 2);
            i += 1;
            max_rows = std.fmt.parseInt(u64, std.mem.span(items[i].ptr), 10) catch
                searchFail("E_USAGE", "--max-rows needs a positive integer", 2);
            if (max_rows == 0) searchFail("E_USAGE", "--max-rows must be positive", 2);
            continue;
        }
        if (std.mem.startsWith(u8, arg, "--")) {
            std.debug.print("holotheca: E_USAGE: unsupported option for search text in T01: {s}\n", .{arg});
            std.process.exit(2);
        }
        if (bundle == null) { bundle = arg; continue; }
        std.debug.print("holotheca: E_USAGE: unexpected argument: {s}\n", .{arg});
        std.process.exit(2);
    }
    if (bundle == null or table == null or column == null or query == null or rank == null) {
        std.debug.print("holotheca: E_USAGE: usage: holotheca search text <bundle> --table T --column C --query Q --rank bm25 [--profile original|nfc|compat] [--top K] [--evidence] [--all-terms] [--lines]\n", .{});
        std.process.exit(2);
    }
    if (!std.mem.eql(u8, rank.?, "bm25")) {
        std.debug.print("holotheca: E_USAGE: T01 only supports --rank bm25\n", .{});
        std.process.exit(2);
    }
    if (allow_partial and want_lines) searchFail("E_USAGE", "--allow-partial requires JSON output (omit --lines)", 2);
    const profile_id: c_int = if (std.mem.eql(u8, profile, "original")) 0
        else if (std.mem.eql(u8, profile, "nfc")) 1
        else if (std.mem.eql(u8, profile, "compat")) 2
        else searchFail("E_USAGE", "--profile must be original, nfc or compat", 2);
    const transform_off = std.mem.eql(u8, transform, "none");
    const transform_on = std.mem.eql(u8, transform, "tradsimpl") or std.mem.eql(u8, transform, "t2s") or
        std.mem.eql(u8, transform, "s2t") or std.mem.eql(u8, transform, "s2tw") or
        std.mem.eql(u8, transform, "s2twp") or std.mem.eql(u8, transform, "s2hk");
    if (!transform_off and !transform_on)
        searchFail("E_USAGE", "--transform must be none, tradsimpl, t2s, s2t, s2tw, s2twp or s2hk", 2);
    if (transform_on and dict_path == null) {
        std.debug.print("holotheca: E_CAPABILITY_UNAVAILABLE: tradsimpl dictionary resource missing (--dict)\n", .{});
        std.process.exit(3);
    }
    const dict_z: ?[:0]u8 = if (transform_on)
        (allocSentinel(allocator, dict_path.?) orelse searchFail("E_INTERNAL", "out of memory", 1))
    else null;
    defer if (dict_z) |p| allocator.free(p);
    const search_start_ms = GetTickCount64();
    const old_sigint = signal(2, &searchCancelHandler);
    const old_sigbreak = signal(21, &searchCancelHandler);
    defer {
        _ = signal(2, old_sigint);
        _ = signal(21, old_sigbreak);
    }
    g_search_cancel.store(false, .seq_cst);
    _ = holo_bundle_io_stats_begin();
    defer holo_bundle_io_stats_end();
    var error_buf: [1024]u8 = undefined;
    const catalog = holo_query_catalog_new() orelse searchFail("E_INTERNAL", "out of memory", 1);
    defer holo_query_catalog_free(catalog);
    const dir = allocSentinel(allocator, bundle.?) orelse searchFail("E_INTERNAL", "out of memory", 1);
    defer allocator.free(dir);
    if (holo_query_catalog_add_bundle(catalog, null, dir.ptr, &error_buf, error_buf.len) != 0) {
        std.debug.print("holotheca: E_SOURCE_OFFLINE: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        std.process.exit(4);
    }
    // Build the single SQL statement that reuses the executor ranking logic.
    var sql: std.ArrayList(u8) = .empty;
    defer sql.deinit(allocator);
    const app = struct {
        fn s(list: *std.ArrayList(u8), a: std.mem.Allocator, text: []const u8) bool {
            list.appendSlice(a, text) catch return false;
            return true;
        }
    }.s;
    if (!app(&sql, allocator, "SELECT *, BM25(") or !searchAppendSqlIdent(&sql, allocator, column.?)) searchFail("E_INTERNAL", "out of memory building SQL", 1);
    if (!app(&sql, allocator, ", ") or !searchAppendSqlLiteral(&sql, allocator, query.?)) searchFail("E_INTERNAL", "out of memory building SQL", 1);
    if (!app(&sql, allocator, ") AS score")) searchFail("E_INTERNAL", "out of memory building SQL", 1);
    if (fuzzy_threshold) |ft| {
        var ft_buf: [16]u8 = undefined;
        const ft_s = std.fmt.bufPrint(&ft_buf, "{d}", .{ft}) catch searchFail("E_INTERNAL", "number formatting failed", 1);
        if (!app(&sql, allocator, ", FUZZY_DISTANCE(") or !searchAppendSqlIdent(&sql, allocator, column.?) or
            !app(&sql, allocator, ", ") or !searchAppendSqlLiteral(&sql, allocator, query.?) or
            !app(&sql, allocator, ", ") or !app(&sql, allocator, ft_s) or !app(&sql, allocator, ") AS fdist")) searchFail("E_INTERNAL", "out of memory building SQL", 1);
        if (!app(&sql, allocator, " FROM ") or !searchAppendSqlIdent(&sql, allocator, table.?)) searchFail("E_INTERNAL", "out of memory building SQL", 1);
        if (!app(&sql, allocator, " WHERE MATCH_FUZZY(") or !searchAppendSqlIdent(&sql, allocator, column.?) or
            !app(&sql, allocator, ", ") or !searchAppendSqlLiteral(&sql, allocator, query.?) or
            !app(&sql, allocator, ", ") or !app(&sql, allocator, ft_s) or
            !app(&sql, allocator, ") ORDER BY fdist ASC, ")) searchFail("E_INTERNAL", "out of memory building SQL", 1);
        if (transform_on) {
            if (!app(&sql, allocator, "(INSTR(") or !searchAppendSqlIdent(&sql, allocator, column.?) or
                !app(&sql, allocator, ", ") or !searchAppendSqlLiteral(&sql, allocator, query.?) or
                !app(&sql, allocator, ") > 0) DESC, ")) searchFail("E_INTERNAL", "out of memory building SQL", 1);
        }
        if (!app(&sql, allocator, "score DESC LIMIT ")) searchFail("E_INTERNAL", "out of memory building SQL", 1);
    } else {
        if (!app(&sql, allocator, " FROM ") or !searchAppendSqlIdent(&sql, allocator, table.?)) searchFail("E_INTERNAL", "out of memory building SQL", 1);
        if (!app(&sql, allocator, if (all_terms) " WHERE MATCH(" else " WHERE MATCH_ANY(") or
            !searchAppendSqlIdent(&sql, allocator, column.?) or !app(&sql, allocator, ", ") or
            !searchAppendSqlLiteral(&sql, allocator, query.?) or !app(&sql, allocator, ")")) searchFail("E_INTERNAL", "out of memory building SQL", 1);
        if (transform_on) {
            if (!app(&sql, allocator, " ORDER BY (INSTR(") or !searchAppendSqlIdent(&sql, allocator, column.?) or
                !app(&sql, allocator, ", ") or !searchAppendSqlLiteral(&sql, allocator, query.?) or
                !app(&sql, allocator, ") > 0) DESC, score DESC LIMIT ")) searchFail("E_INTERNAL", "out of memory building SQL", 1);
        } else {
            if (!app(&sql, allocator, " ORDER BY score DESC LIMIT ")) searchFail("E_INTERNAL", "out of memory building SQL", 1);
        }
    }
    var lim_buf: [32]u8 = undefined;
    const lim = std.fmt.bufPrint(&lim_buf, "{d}", .{top + 1}) catch searchFail("E_INTERNAL", "number formatting failed", 1);
    if (!app(&sql, allocator, lim)) searchFail("E_INTERNAL", "out of memory building SQL", 1);
    const sql_z = allocSentinel(allocator, sql.items) orelse searchFail("E_INTERNAL", "out of memory", 1);
    defer allocator.free(sql_z);
    const qopts = QueryOptionsV2{
        .base = .{
            .flags = 2, // HOLO_QUERY_OPEN_EVIDENCE_V2
            .memory_limit_bytes = 0,
            .temp_dir = null,
            .hash_memory_limit_bytes = 0,
            .text_profile = profile_id,
            .tradsimpl_dict = if (dict_z) |p| p.ptr else null,
        },
        .struct_size = @sizeOf(QueryOptionsV2),
        .max_scan_rows = @intCast(max_rows),
    };
    const cursor = holo_query_open_options_v2(catalog, sql_z.ptr, &qopts, &error_buf, error_buf.len) orelse {
        const msg = std.mem.sliceTo(&error_buf, 0);
        if (std.mem.indexOf(u8, msg, "no tokens") != null) {
            std.debug.print("holotheca: E_NO_TOKENS: {s}\n", .{msg});
            std.process.exit(1);
        }
        if (std.mem.indexOf(u8, msg, "tradsimpl dictionary resource missing") != null) {
            std.debug.print("holotheca: E_CAPABILITY_UNAVAILABLE: {s}\n", .{msg});
            std.process.exit(3);
        }
        if (std.mem.indexOf(u8, msg, "BM25") != null) {
            std.debug.print("holotheca: E_UNSUPPORTED_SQL_SHAPE: {s}\n", .{msg});
            std.process.exit(2);
        }
        std.debug.print("holotheca: E_QUERY: {s}\n", .{msg});
        std.process.exit(1);
    };
    defer holo_query_close(cursor);
    const rowbuf = allocator.alloc(u8, 16 * 1024 * 1024) catch searchFail("E_INTERNAL", "out of memory", 1);
    defer allocator.free(rowbuf);
    const SearchSourceView = struct {
        repo: []const u8,
        package: []const u8,
        catalog_sha256: []const u8,
    };
    const SearchResultView = struct {
        row: std.json.Value,
        source: SearchSourceView,
        score: std.json.Value,
    };
    const SearchResultEvidenceView = struct {
        row: std.json.Value,
        source: SearchSourceView,
        score: std.json.Value,
        evidence: std.json.Value,
    };
    var results: std.ArrayList([]u8) = .empty;
    defer {
        for (results.items) |b| allocator.free(b);
        results.deinit(allocator);
    }
    var incomplete_reason: ?[]const u8 = null;
    while (true) {
        if (g_search_cancel.load(.seq_cst)) { incomplete_reason = "cancelled"; break; }
        if (timeout_ms > 0 and GetTickCount64() - search_start_ms >= timeout_ms) { incomplete_reason = "timeout"; break; }
        const step = holo_query_next(cursor, rowbuf.ptr, rowbuf.len, &error_buf, error_buf.len);
        if (step < 0) {
            std.debug.print("holotheca: E_QUERY: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            std.process.exit(1);
        }
        if (step == 0) break;
        const row_len = std.mem.indexOfScalar(u8, rowbuf, 0) orelse rowbuf.len;
        const parsed = std.json.parseFromSlice(std.json.Value, allocator, rowbuf[0..row_len], .{}) catch
            searchFail("E_INTERNAL", "query engine produced invalid JSON", 1);
        defer parsed.deinit();
        if (parsed.value != .object) searchFail("E_INTERNAL", "query envelope is not an object", 1);
        const env = parsed.value.object;
        const row_val = env.get("row") orelse searchFail("E_INTERNAL", "query envelope has no row", 1);
        const ev_val = env.get("evidence") orelse searchFail("E_INTERNAL", "query envelope has no evidence", 1);
        if (ev_val != .object) searchFail("E_INTERNAL", "query evidence is not an object", 1);
        const ev_obj = ev_val.object;
        const src_val = ev_obj.get("source") orelse searchFail("E_INTERNAL", "evidence has no source", 1);
        if (src_val != .object) searchFail("E_INTERNAL", "evidence source is not an object", 1);
        const src_obj = src_val.object;
        const repo_val = src_obj.get("repo") orelse searchFail("E_INTERNAL", "evidence source has no repo", 1);
        const pkg_val = src_obj.get("package_id") orelse searchFail("E_INTERNAL", "evidence source has no package_id", 1);
        const sha_val = src_obj.get("catalog_sha256") orelse searchFail("E_INTERNAL", "evidence source has no catalog_sha256", 1);
        if (repo_val != .string or pkg_val != .string or sha_val != .string) searchFail("E_INTERNAL", "evidence source fields have wrong types", 1);
        const score_val = ev_obj.get("score") orelse searchFail("E_INTERNAL", "evidence has no score", 1);
        const src_view = SearchSourceView{ .repo = repo_val.string, .package = pkg_val.string, .catalog_sha256 = sha_val.string };
        const out_bytes = if (want_evidence)
            std.json.Stringify.valueAlloc(allocator, SearchResultEvidenceView{ .row = row_val, .source = src_view, .score = score_val, .evidence = ev_val }, .{}) catch
                searchFail("E_INTERNAL", "out of memory serializing result", 1)
        else
            std.json.Stringify.valueAlloc(allocator, SearchResultView{ .row = row_val, .source = src_view, .score = score_val }, .{}) catch
                searchFail("E_INTERNAL", "out of memory serializing result", 1);
        results.append(allocator, out_bytes) catch searchFail("E_INTERNAL", "out of memory collecting results", 1);
    }
    if (incomplete_reason == null and holo_query_scan_budget_hit(cursor) != 0) incomplete_reason = "max-rows";
    const rows_scanned = holo_query_rows_scanned(cursor);
    if (incomplete_reason) |why| {
        if (!allow_partial) {
            std.debug.print("holotheca: E_INCOMPLETE: search ended before completion ({s}); explicit --allow-partial required for partial results\n", .{why});
            std.process.exit(1);
        }
    }
    const shown = @min(results.items.len, top);
    const truncated = results.items.len > top;
    if (want_lines) {
        for (results.items[0..shown]) |line| {
            emitRaw(line);
            emitRaw("\n");
        }
        if (!sqlOutputOk()) std.process.exit(1);
        return;
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    if (!app(&out, allocator, "{\"kind\":\"holo.search.text.v1\",\"returned\":")) searchFail("E_INTERNAL", "out of memory", 1);
    var cnt_buf: [32]u8 = undefined;
    const cnt = std.fmt.bufPrint(&cnt_buf, "{d}", .{shown}) catch searchFail("E_INTERNAL", "number formatting failed", 1);
    if (!app(&out, allocator, cnt) or !app(&out, allocator, ",\"truncated\":") or
        !app(&out, allocator, if (truncated) "true" else "false")) searchFail("E_INTERNAL", "out of memory", 1);
    var scan_buf: [160]u8 = undefined;
    const scan_json = std.fmt.bufPrint(&scan_buf, ",\"scan\":{{\"rows_scanned\":{d},\"max_rows\":{d},\"exhausted\":{s}}}", .{
        rows_scanned, max_rows, if (incomplete_reason != null and std.mem.eql(u8, incomplete_reason.?, "max-rows")) "true" else "false",
    }) catch searchFail("E_INTERNAL", "number formatting failed", 1);
    if (!app(&out, allocator, scan_json)) searchFail("E_INTERNAL", "out of memory", 1);
    if (incomplete_reason) |why| {
        if (!app(&out, allocator, ",\"partial\":true,\"incomplete_reason\":\"")) searchFail("E_INTERNAL", "out of memory", 1);
        if (!app(&out, allocator, why) or !app(&out, allocator, "\"")) searchFail("E_INTERNAL", "out of memory", 1);
    }
    if (!app(&out, allocator, ",\"results\":[")) searchFail("E_INTERNAL", "out of memory", 1);
    for (results.items[0..shown], 0..) |line, idx| {
        if (idx > 0 and !app(&out, allocator, ",")) searchFail("E_INTERNAL", "out of memory", 1);
        if (!app(&out, allocator, line)) searchFail("E_INTERNAL", "out of memory", 1);
    }
    if (!app(&out, allocator, "]}\n")) searchFail("E_INTERNAL", "out of memory", 1);
    emitRaw(out.items);
    if (!sqlOutputOk()) std.process.exit(1);
}

fn cmdSql(items: [][:0]const u8) bool {
    if (items.len < 4) {
        std.debug.print("sql: usage: holotheca sql <store-dir | file.holobundle | file.csv | file.json | file.jsonl | file.zim | file.zimaa> [--store-unified] [--units <dir>] [--lines] [--attach alias=path] [--abort-after N] [--evidence] [--memory-limit BYTES] [--hash-memory-limit BYTES] [--temp-dir DIR] [--zim-driver PATH] \"SELECT ...\"\n", .{});
        return false;
    }
    _ = holo_bundle_io_stats_begin();
    defer holo_bundle_io_stats_end();
    const allocator = std.heap.page_allocator;
    const dir = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(dir);
    var units: ?[:0]u8 = null;
    defer if (units) |u| allocator.free(u);
    var statement: ?[:0]u8 = null;
    defer if (statement) |s| allocator.free(s);
    var lines = false;
    var evidence = false;
    var memory_limit: ?usize = null;
    var hash_memory_limit: ?usize = null;
    var temp_dir: ?[]const u8 = null;
    var zim_driver_path: ?[]const u8 = null;
    var zim_search_query: ?[]const u8 = null;
    var zim_xapian_adapter: ?[]const u8 = null;
    var zim_search_limit: c_int = 20;
    var zim_search_limit_given = false;
    var zim_search_offset: c_int = 0;
    var zim_search_offset_given = false;
    var backend: ?c_int = null;
    var store_unified = false;
    var text_profile_id: c_int = 0;
    var tradsimpl_dict_z: ?[:0]u8 = null;
    var transform_tradsimpl = false;
    var abort_after: ?usize = null;
    var attaches: std.ArrayList([]const u8) = .empty;
    defer attaches.deinit(allocator);
    var index: usize = 3;
    while (index < items.len) : (index += 1) {
        if (std.mem.eql(u8, items[index], "--backend")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --backend needs auto|scan|legacy|v1\n", .{});
                return false;
            }
            backend = backendFromName(items[index + 1]) orelse {
                std.debug.print("sql: unknown --backend {s}\n", .{items[index + 1]});
                return false;
            };
            index += 1;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--units")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --units needs a directory\n", .{});
                return false;
            }
            if (units != null) {
                std.debug.print("sql: --units given twice\n", .{});
                return false;
            }
            units = allocSentinel(allocator, items[index + 1]) orelse return false;
            index += 1;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--store-unified")) {
            store_unified = true;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--lines")) {
            lines = true;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--abort-after")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --abort-after needs a non-negative row count\n", .{});
                return false;
            }
            abort_after = std.fmt.parseInt(usize, items[index + 1], 10) catch {
                std.debug.print("sql: invalid --abort-after value {s}\n", .{items[index + 1]});
                return false;
            };
            index += 1;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--attach")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --attach needs alias=path\n", .{});
                return false;
            }
            attaches.append(allocator, items[index + 1]) catch return false;
            index += 1;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--evidence")) {
            evidence = true;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--text-profile")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --text-profile needs original|nfc|compat\n", .{});
                return false;
            }
            index += 1;
            const tp = std.mem.span(items[index].ptr);
            if (std.mem.eql(u8, tp, "original")) text_profile_id = 0
            else if (std.mem.eql(u8, tp, "nfc")) text_profile_id = 1
            else if (std.mem.eql(u8, tp, "compat")) text_profile_id = 2
            else {
                std.debug.print("sql: --text-profile must be original, nfc or compat\n", .{});
                return false;
            }
            continue;
        }
        if (std.mem.eql(u8, items[index], "--transform")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --transform needs none|tradsimpl\n", .{});
                return false;
            }
            index += 1;
            const tr = std.mem.span(items[index].ptr);
            if (std.mem.eql(u8, tr, "none")) transform_tradsimpl = false
            else if (std.mem.eql(u8, tr, "tradsimpl")) transform_tradsimpl = true
            else {
                std.debug.print("sql: --transform must be none or tradsimpl\n", .{});
                return false;
            }
            continue;
        }
        if (std.mem.eql(u8, items[index], "--dict")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --dict needs a local dictionary path\n", .{});
                return false;
            }
            index += 1;
            tradsimpl_dict_z = allocSentinel(allocator, std.mem.span(items[index].ptr)) orelse return false;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--memory-limit")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --memory-limit needs a byte count\n", .{});
                return false;
            }
            memory_limit = std.fmt.parseInt(usize, items[index + 1], 10) catch {
                std.debug.print("sql: invalid --memory-limit value {s}\n", .{items[index + 1]});
                return false;
            };
            if (memory_limit.? == 0) {
                std.debug.print("sql: --memory-limit must be greater than zero\n", .{});
                return false;
            }
            index += 1;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--temp-dir")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --temp-dir needs a directory path\n", .{});
                return false;
            }
            temp_dir = items[index + 1];
            index += 1;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--hash-memory-limit")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --hash-memory-limit needs a byte count\n", .{});
                return false;
            }
            hash_memory_limit = std.fmt.parseInt(usize, items[index + 1], 10) catch {
                std.debug.print("sql: invalid --hash-memory-limit value {s}\n", .{items[index + 1]});
                return false;
            };
            if (hash_memory_limit.? == 0) {
                std.debug.print("sql: --hash-memory-limit must be greater than zero\n", .{});
                return false;
            }
            index += 1;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--zim-driver")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --zim-driver needs a shared library path\n", .{});
                return false;
            }
            zim_driver_path = items[index + 1];
            index += 1;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--zim-search")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --zim-search needs a query string\n", .{});
                return false;
            }
            if (items[index + 1].len == 0) {
                std.debug.print("sql: --zim-search query is empty\n", .{});
                return false;
            }
            zim_search_query = items[index + 1];
            index += 1;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--zim-search-limit")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --zim-search-limit needs a row count\n", .{});
                return false;
            }
            zim_search_limit = std.fmt.parseInt(c_int, items[index + 1], 10) catch {
                std.debug.print("sql: invalid --zim-search-limit value {s}\n", .{items[index + 1]});
                return false;
            };
            if (zim_search_limit < 1 or zim_search_limit > 10000) {
                std.debug.print("sql: --zim-search-limit must be between 1 and 10000\n", .{});
                return false;
            }
            zim_search_limit_given = true;
            index += 1;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--zim-search-offset")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --zim-search-offset needs a hit count\n", .{});
                return false;
            }
            zim_search_offset = std.fmt.parseInt(c_int, items[index + 1], 10) catch {
                std.debug.print("sql: invalid --zim-search-offset value {s}\n", .{items[index + 1]});
                return false;
            };
            if (zim_search_offset < 0 or zim_search_offset > 10000) {
                std.debug.print("sql: --zim-search-offset must be between 0 and 10000\n", .{});
                return false;
            }
            zim_search_offset_given = true;
            index += 1;
            continue;
        }
        if (std.mem.eql(u8, items[index], "--zim-xapian-adapter")) {
            if (index + 1 >= items.len) {
                std.debug.print("sql: --zim-xapian-adapter needs a shared library path\n", .{});
                return false;
            }
            zim_xapian_adapter = items[index + 1];
            index += 1;
            continue;
        }
        if (statement != null) {
            std.debug.print("sql: unexpected argument {s} (quote the statement)\n", .{items[index]});
            return false;
        }
        statement = allocSentinel(allocator, items[index]) orelse return false;
    }
    if (statement == null) {
        std.debug.print("sql: missing statement\n", .{});
        return false;
    }
    if (zim_search_limit_given and zim_search_query == null) {
        std.debug.print("sql: --zim-search-limit requires --zim-search\n", .{});
        return false;
    }
    if (zim_search_offset_given and zim_search_query == null) {
        std.debug.print("sql: --zim-search-offset requires --zim-search\n", .{});
        return false;
    }
    if (zim_search_query != null and zim_search_offset + zim_search_limit > 10000) {
        std.debug.print("sql: --zim-search-offset + --zim-search-limit must be <= 10000\n", .{});
        return false;
    }
    if (zim_xapian_adapter != null and zim_search_query == null) {
        std.debug.print("sql: --zim-xapian-adapter requires --zim-search\n", .{});
        return false;
    }
    var error_buf: [1024]u8 = undefined;
    // Single-file sources (Holobundle and delimited tables) use the unified
    // read-only query engine directly on the file.  Store directories keep the
    // existing SQL path unless attachments or --store-unified request the
    // unified catalog.
    const path_kind = querySourceKind(dir);
    if (store_unified and path_kind != 2) {
        std.debug.print("sql: --store-unified requires a Store directory primary source\n", .{});
        return false;
    }
    if (path_kind == 1 or (path_kind == 2 and (attaches.items.len > 0 or store_unified))) {
        if (units != null or backend != null) {
            if (path_kind == 2) {
                std.debug.print("sql: --units/--backend cannot be combined with --attach or --store-unified\n", .{});
            } else {
                std.debug.print("sql: --units and --backend are only valid for Store directories\n", .{});
            }
            return false;
        }
        const is_zim = isZimPath(items[2]);
        var any_zim = is_zim;
        for (attaches.items) |spec| {
            if (isZimPath(spec)) any_zim = true;
        }
        if (zim_driver_path != null and !any_zim) {
            std.debug.print("sql: --zim-driver is only valid when a .zim source is used\n", .{});
            return false;
        }
        if ((zim_search_query != null or zim_xapian_adapter != null) and !any_zim) {
            std.debug.print("sql: --zim-search/--zim-xapian-adapter are only valid when a .zim source is used\n", .{});
            return false;
        }
        const catalog = holo_query_catalog_new() orelse {
            std.debug.print("sql: out of memory\n", .{});
            return false;
        };
        var zim_runtime = ZimRuntime{ .allocator = allocator };
        zim_runtime.search_query = zim_search_query;
        zim_runtime.search_adapter = zim_xapian_adapter;
        zim_runtime.search_limit = zim_search_limit;
        zim_runtime.search_offset = zim_search_offset;
        defer {
            holo_query_catalog_free(catalog);
            zim_runtime.deinit();
        }
        const primary_alias: ?[*:0]const u8 = if (attaches.items.len > 0) "main" else null;
        const is_csv = std.ascii.endsWithIgnoreCase(items[2], ".csv") or
            std.ascii.endsWithIgnoreCase(items[2], ".tsv");
        const is_json = std.ascii.endsWithIgnoreCase(items[2], ".json") or
            std.ascii.endsWithIgnoreCase(items[2], ".jsonl") or
            std.ascii.endsWithIgnoreCase(items[2], ".ndjson");
        if (path_kind == 2) {
            if (holo_query_catalog_add_store(catalog, primary_alias, dir.ptr, &error_buf, error_buf.len) != 0) {
                std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
                return false;
            }
        } else if (is_csv) {
            if (holo_query_catalog_add_csv(catalog, primary_alias, null, dir.ptr, 0, 1, &error_buf, error_buf.len) != 0) {
                std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
                return false;
            }
        } else if (is_json) {
            if (holo_query_catalog_add_json(catalog, primary_alias, null, dir.ptr, &error_buf, error_buf.len) != 0) {
                std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
                return false;
            }
        } else if (is_zim) {
            if (!zim_runtime.register(catalog, dir.ptr, primary_alias, zim_driver_path)) return false;
        } else if (holo_query_catalog_add_bundle(catalog, primary_alias, dir.ptr, &error_buf, error_buf.len) != 0) {
            std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        for (attaches.items) |spec| {
            const eq = std.mem.indexOfScalar(u8, spec, '=') orelse {
                std.debug.print("sql: --attach expects alias=path (got {s})\n", .{spec});
                return false;
            };
            if (eq == 0 or eq + 1 >= spec.len) {
                std.debug.print("sql: --attach expects alias=path (got {s})\n", .{spec});
                return false;
            }
            const alias = allocSentinel(allocator, spec[0..eq]) orelse return false;
            defer allocator.free(alias);
            const apath = allocSentinel(allocator, spec[eq + 1 ..]) orelse return false;
            defer allocator.free(apath);
            const apath_kind = querySourceKind(apath);
            if (apath_kind != 1 and apath_kind != 2) {
                std.debug.print("sql: attach {s}: not a regular file or Store directory\n", .{spec});
                return false;
            }
            const a_csv = std.ascii.endsWithIgnoreCase(apath, ".csv") or
                std.ascii.endsWithIgnoreCase(apath, ".tsv");
            const a_json = std.ascii.endsWithIgnoreCase(apath, ".json") or
                std.ascii.endsWithIgnoreCase(apath, ".jsonl") or
                std.ascii.endsWithIgnoreCase(apath, ".ndjson");
            if (isZimPath(apath)) {
                if (!zim_runtime.register(catalog, apath.ptr, alias.ptr, zim_driver_path)) return false;
            } else {
                const arc = if (apath_kind == 2)
                    holo_query_catalog_add_store(catalog, alias.ptr, apath.ptr, &error_buf, error_buf.len)
                else if (a_csv)
                    holo_query_catalog_add_csv(catalog, alias.ptr, null, apath.ptr, 0, 1, &error_buf, error_buf.len)
                else if (a_json)
                    holo_query_catalog_add_json(catalog, alias.ptr, null, apath.ptr, &error_buf, error_buf.len)
                else
                    holo_query_catalog_add_bundle(catalog, alias.ptr, apath.ptr, &error_buf, error_buf.len);
                if (arc != 0) {
                    std.debug.print("sql: attach {s}: {s}\n", .{ spec, std.mem.sliceTo(&error_buf, 0) });
                    return false;
                }
            }
        }
        var temp_sentinel: ?[:0]u8 = null;
        defer if (temp_sentinel) |p| allocator.free(p);
        if (temp_dir) |td| {
            temp_sentinel = allocSentinel(allocator, td) orelse return false;
            if (holo_query_path_kind(temp_sentinel.?.ptr) != 2) {
                std.debug.print("sql: --temp-dir is not a directory: {s}\n", .{td});
                return false;
            }
        }
        if (transform_tradsimpl and tradsimpl_dict_z == null) {
            std.debug.print("sql: tradsimpl dictionary resource missing (--dict)\n", .{});
            return false;
        }
        const qopts = QueryOptions{
            .flags = if (evidence) 1 else 0,
            .memory_limit_bytes = memory_limit orelse 0,
            .temp_dir = if (temp_sentinel) |p| p.ptr else null,
            .hash_memory_limit_bytes = hash_memory_limit orelse 0,
            .text_profile = text_profile_id,
            .tradsimpl_dict = if (transform_tradsimpl and tradsimpl_dict_z != null) tradsimpl_dict_z.?.ptr else null,
        };
        const cursor = holo_query_open_options(catalog, statement.?.ptr, &qopts, &error_buf, error_buf.len) orelse {
            std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        };
        defer holo_query_close(cursor);
        const is_explain = holo_query_is_explain(cursor) != 0;
        const rowbuf = allocator.alloc(u8, 16 * 1024 * 1024) catch {
            std.debug.print("sql: out of memory\n", .{});
            return false;
        };
        defer allocator.free(rowbuf);
        var pending: std.ArrayList(u8) = .empty;
        defer pending.deinit(allocator);
        var prefix_written = false;
        var first = true;
        var ok = true;
        var emitted: usize = 0;
        var cancelled = false;
        while (true) {
            if (abort_after) |max_rows| {
                if (emitted >= max_rows) {
                    cancelled = true;
                    break;
                }
            }
            const step = holo_query_next(cursor, rowbuf.ptr, rowbuf.len, &error_buf, error_buf.len);
            if (step < 0) {
                if (pending.items.len > 0) emitRaw(pending.items);
                if (!sqlOutputOk()) return false;
                std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
                ok = false;
                break;
            }
            if (step == 0) break;
            const row_len = std.mem.indexOfScalar(u8, rowbuf, 0) orelse rowbuf.len;
            const row = rowbuf[0..row_len];
            if (lines or is_explain) {
                pending.appendSlice(allocator, row) catch {
                    ok = false;
                    break;
                };
                pending.append(allocator, '\n') catch {
                    ok = false;
                    break;
                };
            } else {
                if (!first) pending.append(allocator, ',') catch {
                    ok = false;
                    break;
                };
                first = false;
                pending.appendSlice(allocator, row) catch {
                    ok = false;
                    break;
                };
            }
            if (emitted == 0 or pending.items.len >= 64 * 1024) {
                if (!lines and !is_explain and !prefix_written) {
                    emitRaw("[");
                    prefix_written = true;
                }
                emitRaw(pending.items);
                pending.clearRetainingCapacity();
                if (!sqlOutputOk()) return false;
            }
            emitted += 1;
            if (is_explain) break;
        }
        if (ok) {
            if (!lines and !is_explain and !prefix_written) {
                emitRaw("[");
                prefix_written = true;
            }
            if (pending.items.len > 0) emitRaw(pending.items);
            if (!lines and !is_explain) emitRaw("]\n");
        } else if (prefix_written and !lines and !is_explain) {
            // Keep already-streamed rows as a valid JSON array even when a
            // later row fails to evaluate.  The non-zero exit status still
            // signals that the result is incomplete.
            emitRaw("]\n");
        }
        if (!sqlOutputOk()) return false;
        if (cancelled) {
            std.debug.print("sql: cancelled by consumer after {d} row(s)\n", .{emitted});
            return false;
        }
        return ok;
    }
    if (attaches.items.len > 0) {
        std.debug.print("sql: --attach requires a readable primary file or Store directory\n", .{});
        return false;
    }
    if (evidence) {
        std.debug.print("sql: --evidence requires a single-file Holobundle primary source\n", .{});
        return false;
    }
    if (memory_limit != null or temp_dir != null) {
        std.debug.print("sql: --memory-limit/--temp-dir require a single-file primary source\n", .{});
        return false;
    }
    if (hash_memory_limit != null) {
        std.debug.print("sql: --hash-memory-limit requires a single-file primary source\n", .{});
        return false;
    }
    if (zim_driver_path != null) {
        std.debug.print("sql: --zim-driver requires a .zim primary source\n", .{});
        return false;
    }
    const store = holo_store_open(dir.ptr, &error_buf, error_buf.len);
    if (store == null) {
        std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        return false;
    }
    defer holo_store_free(store);
    if (backend) |b| {
        _ = holo_store_set_text_backend(store, b);
    }
    var tables: ?*anyopaque = null;
    if (units) |u| {
        tables = holo_sql_tables_open(store, u.ptr, &error_buf, error_buf.len);
        if (tables == null) {
            std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
    }
    defer if (tables) |t| holo_sql_tables_free(t);
    // Legacy Store SQL EXPLAIN has a single plan object, not a row cursor.
    // Run the normal planner/executor, then apply the abort boundary.
    if (legacySqlStartsWithExplain(statement.?)) {
        const out = allocator.alloc(u8, 1024 * 1024) catch return false;
        defer allocator.free(out);
        if (holo_sql_run_with_tables(store, tables, statement.?.ptr, out.ptr, out.len, &error_buf, error_buf.len) != 0) {
            std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        if (abort_after) |max_rows| {
            if (max_rows == 0) {
                std.debug.print("sql: cancelled by consumer after 0 row(s)\n", .{});
                return false;
            }
        }
        emitRaw(std.mem.sliceTo(out, 0));
        if (!sqlOutputOk()) return false;
        if (holo_store_last_query_status(store) == 1) {
            std.debug.print("sql: degraded: {s}\n", .{std.mem.sliceTo(holo_store_last_query_reason(store), 0)});
        }
        return true;
    }
    if (lines) {
        const cursor = holo_sql_cursor_open(store, tables, statement.?.ptr, &error_buf, error_buf.len);
        if (cursor == null) {
            std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        defer holo_sql_cursor_close(cursor);
        var row: [64 * 1024]u8 = undefined;
        // Batch stdout writes: one syscall per row made 100k rows take a
        // minute, while the memory bound stays at 64 KiB.
        var pending: std.ArrayList(u8) = .empty;
        defer pending.deinit(allocator);
        var emitted: usize = 0;
        var cancelled = false;
        while (true) {
            if (abort_after) |max_rows| {
                if (emitted >= max_rows) {
                    cancelled = true;
                    break;
                }
            }
            const step = holo_sql_cursor_next(cursor, &row, row.len, &error_buf, error_buf.len);
            if (step < 0) {
                std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
                return false;
            }
            if (step == 0) break;
            pending.appendSlice(allocator, std.mem.sliceTo(&row, 0)) catch return false;
            pending.append(allocator, '\n') catch return false;
            if (pending.items.len >= 64 * 1024) {
                emitRaw(pending.items);
                pending.clearRetainingCapacity();
                if (!sqlOutputOk()) return false;
            }
            emitted += 1;
        }
        if (pending.items.len > 0) {
            emitRaw(pending.items);
        }
        if (!sqlOutputOk()) return false;
        if (cancelled) {
            std.debug.print("sql: cancelled by consumer after {d} row(s)\n", .{emitted});
            return false;
        }
        if (holo_store_last_query_status(store) == 1) {
            std.debug.print("sql: degraded: {s}\n", .{std.mem.sliceTo(holo_store_last_query_reason(store), 0)});
        }
        return true;
    }
    if (abort_after) |max_rows| {
        const cursor = holo_sql_cursor_open(store, tables, statement.?.ptr, &error_buf, error_buf.len);
        if (cursor == null) {
            std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
        defer holo_sql_cursor_close(cursor);
        var row: [64 * 1024]u8 = undefined;
        var pending: std.ArrayList(u8) = .empty;
        defer pending.deinit(allocator);
        var prefix_written = false;
        var first = true;
        var emitted: usize = 0;
        var cancelled = false;
        var ok = true;
        while (true) {
            if (emitted >= max_rows) {
                cancelled = true;
                break;
            }
            const step = holo_sql_cursor_next(cursor, &row, row.len, &error_buf, error_buf.len);
            if (step < 0) {
                if (pending.items.len > 0) emitRaw(pending.items);
                if (!sqlOutputOk()) return false;
                std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
                ok = false;
                break;
            }
            if (step == 0) break;
            const row_len = std.mem.indexOfScalar(u8, &row, 0) orelse row.len;
            if (!first) {
                pending.append(allocator, ',') catch {
                    ok = false;
                    break;
                };
            }
            first = false;
            pending.appendSlice(allocator, row[0..row_len]) catch {
                ok = false;
                break;
            };
            if (emitted == 0 or pending.items.len >= 64 * 1024) {
                if (!prefix_written) {
                    emitRaw("[");
                    prefix_written = true;
                }
                emitRaw(pending.items);
                pending.clearRetainingCapacity();
                if (!sqlOutputOk()) return false;
            }
            emitted += 1;
        }
        if (ok) {
            if (!prefix_written) {
                emitRaw("[");
                prefix_written = true;
            }
            if (pending.items.len > 0) emitRaw(pending.items);
            emitRaw("]\n");
        } else if (prefix_written) {
            if (pending.items.len > 0) emitRaw(pending.items);
            emitRaw("]\n");
        }
        if (!sqlOutputOk()) return false;
        if (cancelled) {
            std.debug.print("sql: cancelled by consumer after {d} row(s)\n", .{emitted});
            return false;
        }
        if (!ok) return false;
        if (holo_store_last_query_status(store) == 1) {
            std.debug.print("sql: degraded: {s}\n", .{std.mem.sliceTo(holo_store_last_query_reason(store), 0)});
        }
        return true;
    }
    const out = allocator.alloc(u8, 1024 * 1024) catch return false;
    defer allocator.free(out);
    if (holo_sql_run_with_tables(store, tables, statement.?.ptr, out.ptr, out.len, &error_buf, error_buf.len) != 0) {
        std.debug.print("sql: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        return false;
    }
    emitRaw(std.mem.sliceTo(out, 0));
    if (!sqlOutputOk()) return false;
    if (holo_store_last_query_status(store) == 1) {
        std.debug.print("sql: degraded: {s}\n", .{std.mem.sliceTo(holo_store_last_query_reason(store), 0)});
    }
    return true;
}
fn cmdStoreIndex(items: [][:0]const u8) bool {
    if (items.len < 3) {
        std.debug.print("store-index: usage: holotheca store-index <store-dir>\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    const dir = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(dir);
    var error_buf: [1024]u8 = undefined;
    if (holo_store_build_index(dir.ptr, &error_buf, error_buf.len) != 0) {
        std.debug.print("store-index: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        return false;
    }
    emitRaw("{\"indexed\":true}\n");
    return true;
}
fn cmdStoreEdgeProp(items: [][:0]const u8) bool {
    if (items.len < 7) {
        std.debug.print("store-edge-prop: usage: holotheca store-edge-prop <dir> <src> <label> <dst> <key>\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    const dir = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(dir);
    const src = allocSentinel(allocator, items[3]) orelse return false;
    defer allocator.free(src);
    const label = allocSentinel(allocator, items[4]) orelse return false;
    defer allocator.free(label);
    const dst = allocSentinel(allocator, items[5]) orelse return false;
    defer allocator.free(dst);
    const key = allocSentinel(allocator, items[6]) orelse return false;
    defer allocator.free(key);
    var error_buf: [1024]u8 = undefined;
    const store = holo_store_open(dir.ptr, &error_buf, error_buf.len);
    if (store == null) {
        std.debug.print("store-edge-prop: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        return false;
    }
    defer holo_store_free(store);
    const value = holo_store_edge_prop_string(store, src.ptr, label.ptr, dst.ptr, key.ptr);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    out.appendSlice(allocator, "{\"value\":") catch return false;
    if (value) |text| {
        appendEscaped(&out, allocator, std.mem.span(text)) catch return false;
    } else {
        out.appendSlice(allocator, "null") catch return false;
    }
    out.appendSlice(allocator, "}\n") catch return false;
    emitRaw(out.items);
    return true;
}
fn cmdStoreTextIndex(items: [][:0]const u8) bool {
    if (items.len < 3) {
        std.debug.print("store-text-index: usage: holotheca store-text-index <store-dir> [property]\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    const dir = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(dir);
    const key = allocSentinel(allocator, if (items.len > 3) items[3] else "text") orelse return false;
    defer allocator.free(key);
    var error_buf: [1024]u8 = undefined;
    if (holo_store_build_text_index(dir.ptr, key.ptr, &error_buf, error_buf.len) != 0) {
        std.debug.print("store-text-index: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        return false;
    }
    emitRaw("{\"text_indexed\":true}\n");
    return true;
}
fn cmdStoreProp(items: [][:0]const u8) bool {
    if (items.len < 5) {
        std.debug.print("store-prop: usage: holotheca store-prop <store-dir> <id> <key>\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    const dir = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(dir);
    const id = allocSentinel(allocator, items[3]) orelse return false;
    defer allocator.free(id);
    const key = allocSentinel(allocator, items[4]) orelse return false;
    defer allocator.free(key);
    var error_buf: [1024]u8 = undefined;
    const store = holo_store_open(dir.ptr, &error_buf, error_buf.len);
    if (store == null) {
        std.debug.print("store-prop: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        return false;
    }
    defer holo_store_free(store);
    const index = holo_store_find_id(store, id.ptr);
    if (index < 0) {
        std.debug.print("store-prop: no node {s}\n", .{items[3]});
        return false;
    }
    const value = holo_store_prop_string(store, @intCast(index), key.ptr);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    out.appendSlice(allocator, "{\"id\":") catch return false;
    appendEscaped(&out, allocator, items[3]) catch return false;
    out.appendSlice(allocator, ",\"key\":") catch return false;
    appendEscaped(&out, allocator, items[4]) catch return false;
    out.appendSlice(allocator, ",\"value\":") catch return false;
    if (value) |text| {
        appendEscaped(&out, allocator, std.mem.span(text)) catch return false;
    } else {
        out.appendSlice(allocator, "null") catch return false;
    }
    out.appendSlice(allocator, "}\n") catch return false;
    emitRaw(out.items);
    return true;
}
fn cmdStoreFind(items: [][:0]const u8) bool {
    if (items.len < 5) {
        std.debug.print("store-find: usage: holotheca store-find <store-dir> <key> <value>\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    const dir = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(dir);
    const key = allocSentinel(allocator, items[3]) orelse return false;
    defer allocator.free(key);
    const value = allocSentinel(allocator, items[4]) orelse return false;
    defer allocator.free(value);
    var error_buf: [1024]u8 = undefined;
    const store = holo_store_open(dir.ptr, &error_buf, error_buf.len);
    if (store == null) {
        std.debug.print("store-find: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        return false;
    }
    defer holo_store_free(store);
    const total = holo_store_find_prop(store, key.ptr, value.ptr, null, 0);
    const indices = allocator.alloc(usize, total) catch return false;
    defer allocator.free(indices);
    const found = holo_store_find_prop(store, key.ptr, value.ptr, indices.ptr, total);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    out.appendSlice(allocator, "{\"count\":") catch return false;
    var number: [32]u8 = undefined;
    const count_text = std.fmt.bufPrint(&number, "{d}", .{found}) catch return false;
    out.appendSlice(allocator, count_text) catch return false;
    out.appendSlice(allocator, ",\"ids\":[") catch return false;
    for (indices[0..found], 0..) |index, position| {
        if (position > 0) {
            out.append(allocator, ',') catch return false;
        }
        const id = holo_store_node_id(store, index) orelse continue;
        out.append(allocator, '"') catch return false;
        const id_slice = std.mem.span(id);
        for (id_slice) |c| {
            if (c == '"' or c == '\\') {
                out.append(allocator, '\\') catch return false;
            }
            out.append(allocator, c) catch return false;
        }
        out.append(allocator, '"') catch return false;
    }
    out.appendSlice(allocator, "]}\n") catch return false;
    emitRaw(out.items);
    return true;
}
fn cmdTableStat(items: [][:0]const u8) bool {
    if (items.len < 3) {
        std.debug.print("table-stat: usage: holotheca table-stat <file.csv>\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    const path = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(path);
    var error_buf: [1024]u8 = undefined;
    const table = holo_table_open(path.ptr, &error_buf, error_buf.len);
    if (table == null) {
        std.debug.print("table-stat: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        return false;
    }
    defer holo_table_free(table);
    var out: [256]u8 = undefined;
    const text = std.fmt.bufPrint(&out, "{{\"rows\":{d}}}\n", .{holo_table_rows(table)}) catch return false;
    emitRaw(text);
    return true;
}
fn cmdHolosetCat(items: [][:0]const u8) bool {
    if (items.len < 4) {
        std.debug.print("holoset-cat: usage: holotheca holoset-cat <manifest.holoset> <object> [--out <file>]\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    const manifest_path = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(manifest_path);
    const manifest_bytes = readFileBytesLimited(allocator, manifest_path, 64 * 1024 * 1024) orelse {
        std.debug.print("holoset-cat: cannot read {s}\n", .{items[2]});
        return false;
    };
    defer allocator.free(manifest_bytes);
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, manifest_bytes, .{}) catch {
        std.debug.print("holoset-cat: manifest is not valid JSON\n", .{});
        return false;
    };
    defer parsed.deinit();
    if (parsed.value != .object) return false;
    const objects = parsed.value.object.get("objects") orelse return false;
    if (objects != .object) return false;
    const entry = objects.object.get(items[3]) orelse {
        std.debug.print("holoset-cat: manifest has no object {s}\n", .{items[3]});
        return false;
    };
    if (entry != .object) return false;
    // v2 objects point at a content-addressed blob; v1 stored the location
    // directly on the object.
    var location = entry;
    if (entry.object.get("blob")) |blob_value| {
        if (blob_value != .string) return false;
        const blobs = parsed.value.object.get("blobs") orelse {
            std.debug.print("holoset-cat: manifest has no blobs table\n", .{});
            return false;
        };
        if (blobs != .object) return false;
        location = blobs.object.get(blob_value.string) orelse {
            std.debug.print("holoset-cat: manifest has no blob {s}\n", .{blob_value.string});
            return false;
        };
        if (location != .object) return false;
    }
    const chunk_value = location.object.get("chunk") orelse return false;
    const offset_value = location.object.get("offset") orelse return false;
    const length_value = location.object.get("length") orelse return false;
    if (chunk_value != .integer or offset_value != .integer or length_value != .integer) return false;
    const chunks = parsed.value.object.get("chunks") orelse return false;
    if (chunks != .array) return false;
    const chunk_index: usize = @intCast(chunk_value.integer);
    if (chunk_index >= chunks.array.items.len) return false;
    const chunk = chunks.array.items[chunk_index];
    if (chunk != .object) return false;
    const chunk_path_value = chunk.object.get("path") orelse return false;
    if (chunk_path_value != .string) return false;

    const dir = std.fs.path.dirname(items[2]) orelse ".";
    const joined = std.fs.path.join(allocator, &.{ dir, chunk_path_value.string }) catch return false;
    defer allocator.free(joined);
    const full = allocSentinel(allocator, joined) orelse return false;
    defer allocator.free(full);

    var data: ?[*]u8 = null;
    var out_len: usize = 0;
    var error_buf: [1024]u8 = undefined;
    if (holo_chunk_read_at(full.ptr, @intCast(offset_value.integer), @intCast(length_value.integer), &data, &out_len, &error_buf, error_buf.len) != 0) {
        std.debug.print("holoset-cat: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        return false;
    }
    defer holo_registry_free_response(data);

    var out_path: ?[]const u8 = null;
    var arg_index: usize = 4;
    while (arg_index < items.len) : (arg_index += 1) {
        if (std.mem.eql(u8, items[arg_index], "--out") and arg_index + 1 < items.len) {
            out_path = items[arg_index + 1];
            arg_index += 1;
        }
    }
    if (out_path) |path_text| {
        const path = allocSentinel(allocator, path_text) orelse return false;
        defer allocator.free(path);
        const file = holo_fopen(path.ptr, "wb") orelse {
            std.debug.print("holoset-cat: cannot write {s}\n", .{path_text});
            return false;
        };
        const written = fwrite(data.?, 1, out_len, file);
        const closed = fclose(file);
        if (written != out_len or closed != 0) return false;
    } else {
        if (out_len > 0) {
            emitRaw((data.?)[0..out_len]);
        }
    }
    return true;
}
fn cmdHolosetGc(items: [][:0]const u8) bool {
    if (items.len < 3) {
        std.debug.print("holoset-gc: usage: holotheca holoset-gc <manifest.holoset> [--apply]\n", .{});
        return false;
    }
    var apply = false;
    for (items[3..]) |item| {
        if (std.mem.eql(u8, item, "--apply")) {
            apply = true;
        }
    }
    const allocator = std.heap.page_allocator;
    const manifest_path = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(manifest_path);
    const manifest_bytes = readFileBytesLimited(allocator, manifest_path, 64 * 1024 * 1024) orelse {
        std.debug.print("holoset-gc: cannot read {s}\n", .{items[2]});
        return false;
    };
    defer allocator.free(manifest_bytes);
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, manifest_bytes, .{}) catch {
        std.debug.print("holoset-gc: manifest is not valid JSON\n", .{});
        return false;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        return false;
    }
    const chunks = parsed.value.object.get("chunks") orelse {
        std.debug.print("holoset-gc: manifest has no chunks\n", .{});
        return false;
    };
    if (chunks != .array) {
        return false;
    }
    var referenced = std.StringHashMap(void).init(allocator);
    defer referenced.deinit();
    for (chunks.array.items) |chunk| {
        if (chunk != .object) return false;
        const path_value = chunk.object.get("path") orelse return false;
        if (path_value != .string) return false;
        referenced.put(path_value.string, {}) catch return false;
    }

    const base_with_ext = std.fs.path.basename(items[2]);
    const stem = if (std.mem.endsWith(u8, base_with_ext, ".holoset"))
        base_with_ext[0 .. base_with_ext.len - ".holoset".len]
    else
        base_with_ext;
    const prefix = std.fmt.allocPrint(allocator, "{s}.part-", .{stem}) catch return false;
    defer allocator.free(prefix);
    const dir_text = std.fs.path.dirname(items[2]) orelse ".";
    const dir_abs = std.fs.path.resolve(allocator, &.{dir_text}) catch return false;
    defer allocator.free(dir_abs);
    var dir = std.Io.Dir.openDirAbsolute(g_io, dir_abs, .{ .iterate = true }) catch {
        std.debug.print("holoset-gc: cannot open {s}\n", .{dir_abs});
        return false;
    };
    defer dir.close(g_io);
    var iterator = dir.iterate();
    var unreferenced: usize = 0;
    var kept: usize = 0;
    while (iterator.next(g_io) catch return false) |entry| {
        if (entry.kind != .file) {
            continue;
        }
        if (!std.mem.startsWith(u8, entry.name, prefix)) {
            continue;
        }
        if (!std.mem.endsWith(u8, entry.name, ".chunk")) {
            continue;
        }
        if (referenced.contains(entry.name)) {
            kept += 1;
            continue;
        }
        if (apply) {
            dir.deleteFile(g_io, entry.name) catch {
                std.debug.print("holoset-gc: cannot delete {s}\n", .{entry.name});
                return false;
            };
        }
        std.debug.print("{s} {s}\n", .{ if (apply) "removed" else "unreferenced", entry.name });
        unreferenced += 1;
    }
    if (apply) {
        std.debug.print("holoset-gc: removed {d} unreferenced chunk(s), kept {d}\n", .{ unreferenced, kept });
    } else {
        std.debug.print("holoset-gc: {d} unreferenced chunk(s) (dry run; pass --apply), kept {d}\n", .{ unreferenced, kept });
    }
    return true;
}

fn cmdHolosetVerify(items: [][:0]const u8) bool {
    if (items.len < 3) {
        std.debug.print("holoset-verify: usage: holotheca holoset-verify <manifest.holoset>\n", .{});
        return false;
    }
    const allocator = std.heap.page_allocator;
    const path = allocSentinel(allocator, items[2]) orelse return false;
    defer allocator.free(path);
    const bytes = readFileBytesLimited(allocator, path, 64 * 1024 * 1024) orelse {
        std.debug.print("holoset-verify: cannot read {s}\n", .{items[2]});
        return false;
    };
    defer allocator.free(bytes);
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, bytes, .{}) catch {
        std.debug.print("holoset-verify: manifest is not valid JSON\n", .{});
        return false;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        std.debug.print("holoset-verify: manifest is not an object\n", .{});
        return false;
    }
    // A manifest we cannot interpret must be rejected, not silently walked: a
    // future v2 (codec/blobs) has to be recognised as "not mine" here rather
    // than pass because the checker only looked at `chunks` (G7).
    const version_value = parsed.value.object.get("version") orelse {
        std.debug.print("holoset-verify: manifest has no version\n", .{});
        return false;
    };
    if (version_value != .integer or (version_value.integer != 1 and version_value.integer != 2)) {
        std.debug.print("holoset-verify: unsupported manifest version (want 1 or 2)\n", .{});
        return false;
    }
    const manifest_version: i64 = version_value.integer;
    const kind_value = parsed.value.object.get("kind") orelse {
        std.debug.print("holoset-verify: manifest has no kind\n", .{});
        return false;
    };
    if (kind_value != .string or !std.mem.eql(u8, kind_value.string, "holoset")) {
        std.debug.print("holoset-verify: manifest kind is not holoset\n", .{});
        return false;
    }
    const chunks_value = parsed.value.object.get("chunks") orelse {
        std.debug.print("holoset-verify: manifest has no chunks\n", .{});
        return false;
    };
    if (chunks_value != .array) {
        std.debug.print("holoset-verify: chunks is not an array\n", .{});
        return false;
    }
    const dir = std.fs.path.dirname(items[2]) orelse ".";
    var failures: usize = 0;
    var checked: usize = 0;
    var chunk_sizes: std.ArrayList(usize) = .empty;
    defer chunk_sizes.deinit(allocator);
    for (chunks_value.array.items, 0..) |chunk, index| {
        if (chunk != .object) {
            std.debug.print("holoset-verify: chunk {d} is not an object\n", .{index});
            failures += 1;
            continue;
        }
        const name_value = chunk.object.get("path") orelse {
            failures += 1;
            continue;
        };
        if (name_value != .string) {
            failures += 1;
            continue;
        }
        const joined = std.fs.path.join(allocator, &.{ dir, name_value.string }) catch return false;
        defer allocator.free(joined);
        const full = allocSentinel(allocator, joined) orelse return false;
        defer allocator.free(full);
        var error_buf: [1024]u8 = undefined;
        var ok = true;
        if (holo_chunk_verify(full.ptr, &error_buf, error_buf.len) != 0) {
            std.debug.print("holoset-verify: {s}: {s}\n", .{ name_value.string, std.mem.sliceTo(&error_buf, 0) });
            ok = false;
        }
        if (ok) {
            if (chunk.object.get("bytes")) |size_value| {
                if (size_value == .integer) {
                    const actual = fileSizeOf(full) orelse 0;
                    if (actual != @as(usize, @intCast(size_value.integer))) {
                        std.debug.print("holoset-verify: {s}: size mismatch\n", .{name_value.string});
                        ok = false;
                    }
                }
            }
        }
        if (!ok) {
            failures += 1;
        } else {
            checked += 1;
            chunk_sizes.append(allocator, fileSizeOf(full) orelse 0) catch return false;
        }
    }
    const objects_value = parsed.value.object.get("objects") orelse {
        std.debug.print("holoset-verify: manifest has no objects\n", .{});
        return false;
    };
    if (objects_value != .object) {
        std.debug.print("holoset-verify: objects is not an object\n", .{});
        return false;
    }
    const blobs_value = parsed.value.object.get("blobs");
    var objects_checked: usize = 0;
    for (objects_value.object.keys()) |key| {
        var location = objects_value.object.get(key).?;
        if (location != .object) {
            failures += 1;
            continue;
        }
        if (manifest_version == 2) {
            const blob_value = location.object.get("blob") orelse {
                std.debug.print("holoset-verify: object {s} has no blob\n", .{key});
                failures += 1;
                continue;
            };
            if (blob_value != .string or blobs_value == null or blobs_value.? != .object) {
                failures += 1;
                continue;
            }
            location = blobs_value.?.object.get(blob_value.string) orelse {
                std.debug.print("holoset-verify: object {s} points at a missing blob\n", .{key});
                failures += 1;
                continue;
            };
            if (location != .object) {
                failures += 1;
                continue;
            }
        }
        const chunk_value = location.object.get("chunk") orelse {
            failures += 1;
            continue;
        };
        const offset_value = location.object.get("offset") orelse {
            failures += 1;
            continue;
        };
        const length_value = location.object.get("length") orelse {
            failures += 1;
            continue;
        };
        if (chunk_value != .integer or offset_value != .integer or length_value != .integer) {
            failures += 1;
            continue;
        }
        const chunk_index: usize = @intCast(chunk_value.integer);
        if (chunk_index >= chunk_sizes.items.len) {
            std.debug.print("holoset-verify: object {s} names chunk {d}, out of range\n", .{ key, chunk_index });
            failures += 1;
            continue;
        }
        const offset: usize = @intCast(offset_value.integer);
        const length: usize = @intCast(length_value.integer);
        if (offset + length > chunk_sizes.items[chunk_index]) {
            std.debug.print("holoset-verify: object {s} exceeds its chunk\n", .{key});
            failures += 1;
            continue;
        }
        objects_checked += 1;
    }
    var out_buf: [256]u8 = undefined;
    const summary = std.fmt.bufPrint(
        &out_buf,
        "{{\"verified\":{s},\"chunks_ok\":{d},\"objects_ok\":{d},\"failures\":{d}}}\n",
        .{ if (failures == 0) "true" else "false", checked, objects_checked, failures },
    ) catch return false;
    emitRaw(summary);
    return failures == 0;
}
fn cmdVerifySig(items: [][:0]const u8) bool {
    if (items.len < 4) {
        std.debug.print("verify-sig: usage: holotheca verify-sig <public-key-hex> <file>\n", .{});
        return false;
    }
    const key = parseKey(items[2]) orelse {
        std.debug.print("verify-sig: public key must be 64 hex chars\n", .{});
        return false;
    };
    if (holo_sig_verify_file(@ptrCast(&key), items[3].ptr) != 0) {
        std.debug.print("verify-sig: no valid signature for {s}\n", .{items[3]});
        return false;
    }
    return true;
}
// Loading a lock without a trust anchor verifies nothing; say so instead of
// looking successful.
fn applyTrust(registry: ?*anyopaque, path: [:0]const u8) void {
    if (g_allow_unsigned) {
        return;
    }
    if (g_public_key) |*key| {
        _ = holo_registry_set_public_key(registry, @ptrCast(key));
    } else {
        std.debug.print("load {s}: unsigned mode (no public key configured); signatures are not verified\n", .{path});
    }
}
// Every command that takes plugin paths also accepts a plugins.lock file.
fn loadSource(registry: ?*anyopaque, path: [:0]const u8) bool {
    if (std.mem.endsWith(u8, path, ".lock")) {
        var error_buf: [1024]u8 = undefined;
        applyTrust(registry, path);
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

fn callOp(
    registry: ?*anyopaque,
    index: c_int,
    op: [:0]const u8,
    args: []const u8,
    out: *?[*]u8,
    out_len: *usize,
) bool {
    return callOpChecked(registry, index, op, args, null, out, out_len);
}

fn callOpChecked(
    registry: ?*anyopaque,
    index: c_int,
    op: [:0]const u8,
    args: []const u8,
    required_capability: ?[:0]const u8,
    out: *?[*]u8,
    out_len: *usize,
) bool {
    var error_buf: [1024]u8 = undefined;
    const rc = holo_registry_call_checked(
        registry,
        index,
        op.ptr,
        if (required_capability) |value| value.ptr else null,
        if (args.len == 0) null else args.ptr,
        args.len,
        out,
        out_len,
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
    return true;
}

fn emitPage(page: u32, text: []const u8) void {
    const allocator = std.heap.page_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    var header: [64]u8 = undefined;
    const prefix = std.fmt.bufPrint(&header, "{{\"op\":\"get_page\",\"page\":{d},\"text\":", .{page}) catch return;
    out.appendSlice(allocator, prefix) catch return;
    appendJsonString(&out, allocator, text);
    out.appendSlice(allocator, "}") catch return;
    emitResponse(out.items);
}

fn emitCount(count: u32) void {
    var buffer: [64]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{{\"op\":\"filter\",\"count\":{d}}}", .{count}) catch return;
    emitResponse(text);
}

fn emitTextOp(op: []const u8, text: []const u8) void {
    const allocator = std.heap.page_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    out.appendSlice(allocator, "{\"op\":") catch return;
    appendJsonString(&out, allocator, op);
    out.appendSlice(allocator, ",\"text\":") catch return;
    appendJsonString(&out, allocator, text);
    out.appendSlice(allocator, "}") catch return;
    emitResponse(out.items);
}

fn readU64(bytes: []const u8) u64 {
    return sdk.readU64le(bytes);
}

fn readU32(bytes: []const u8) u32 {
    return sdk.readU32le(bytes);
}

fn putU32(bytes: []u8, value: u32) void {
    sdk.writeU32le(bytes, value);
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
    if (!call(registry, 0, "get_page", &[_]u8{ 2, 0, 0, 0 })) return false;
    const needle = "abc";
    const text = "abcabc";
    var filter_args: std.ArrayList(u8) = .empty;
    defer filter_args.deinit(std.heap.page_allocator);
    var length_bytes: [4]u8 = undefined;
    putU32(&length_bytes, needle.len);
    filter_args.appendSlice(std.heap.page_allocator, &length_bytes) catch return false;
    filter_args.appendSlice(std.heap.page_allocator, needle) catch return false;
    putU32(&length_bytes, text.len);
    filter_args.appendSlice(std.heap.page_allocator, &length_bytes) catch return false;
    filter_args.appendSlice(std.heap.page_allocator, text) catch return false;
    if (!call(registry, 1, "filter", filter_args.items)) return false;
    return true;
}

fn call(registry: ?*anyopaque, index: c_int, op: []const u8, args: []const u8) bool {
    var out: ?[*]u8 = null;
    var out_len: usize = 0;
    var op_z: [32]u8 = undefined;
    if (op.len >= op_z.len) return false;
    @memcpy(op_z[0..op.len], op);
    op_z[op.len] = 0;
    const op_name: [:0]const u8 = op_z[0..op.len :0];
    if (!callOp(registry, index, op_name, args, &out, &out_len)) return false;
    if (out) |value| {
        if (std.mem.eql(u8, op, "get_page")) {
            emitPage(readU32(args[0..4]), value[0..out_len]);
        } else if (std.mem.eql(u8, op, "filter")) {
            if (out_len >= 4) emitCount(readU32(value[0..4]));
        } else {
            emitTextOp(op, value[0..out_len]);
        }
        holo_registry_free_response(value);
    }
    return true;
}

fn cmdPluginCall(items: []const [:0]const u8) bool {
    const allocator = std.heap.page_allocator;
    const multi = std.mem.eql(u8, std.mem.span(items[1].ptr), "plugin-multi-call");
    const no_probe = std.mem.eql(u8, std.mem.span(items[1].ptr), "plugin-call-noprobe");
    const min_items: usize = if (multi) 6 else 5;
    if (items.len < min_items) {
        std.debug.print("usage: holotheca plugin-call <plugin.dll|plugins.lock> <capability> <op> [hex-args]\n", .{});
        return false;
    }
    var source_z: ?[:0]u8 = null;
    defer if (source_z) |p| allocator.free(p);
    if (!multi) source_z = allocSentinel(allocator, std.mem.span(items[2].ptr)) orelse return false;
    const cap_index: usize = if (multi) 2 else 3;
    const op_index: usize = if (multi) 3 else 4;
    const arg_index: usize = if (multi) 4 else 5;
    const cap_z = allocSentinel(allocator, std.mem.span(items[cap_index].ptr)) orelse return false;
    defer allocator.free(cap_z);
    const op_z = allocSentinel(allocator, std.mem.span(items[op_index].ptr)) orelse return false;
    defer allocator.free(op_z);
    var args: []u8 = &[_]u8{};
    if (items.len > arg_index) {
        const hex = std.mem.span(items[arg_index].ptr);
        if (hex.len > 0 and hex[0] == '@') {
            const path_z = allocSentinel(allocator, hex[1..]) orelse return false;
            defer allocator.free(path_z);
            const handle = holo_fopen(path_z.ptr, "rb") orelse {
                std.debug.print("plugin-call: cannot open args file {s}\n", .{path_z});
                return false;
            };
            defer _ = fclose(handle);
            if (fseek(handle, 0, 2) != 0) return false;
            const size = ftell(handle);
            if (size < 0 or size > 64 * 1024 * 1024) return false;
            if (fseek(handle, 0, 0) != 0) return false;
            args = allocator.alloc(u8, @intCast(size)) catch return false;
            if (args.len > 0 and fread(args.ptr, 1, args.len, handle) != args.len) return false;
        } else {
            if (hex.len % 2 != 0) return false;
            args = allocator.alloc(u8, hex.len / 2) catch return false;
            var k: usize = 0;
            while (k < args.len) : (k += 1) {
                const hi = std.fmt.charToDigit(hex[2 * k], 16) catch return false;
                const lo = std.fmt.charToDigit(hex[2 * k + 1], 16) catch return false;
                args[k] = (hi << 4) | lo;
            }
        }
    }
    defer if (args.len > 0) allocator.free(args);
    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);
    var error_buf: [1024]u8 = undefined;
    if (multi) {
        for (items[5..]) |src_item| {
            const pz = allocSentinel(allocator, std.mem.span(src_item.ptr)) orelse return false;
            defer allocator.free(pz);
            if (!loadSource(registry, pz)) return false;
        }
        const loaded = holo_registry_count(registry);
        var pi: c_int = 0;
        while (pi < loaded) : (pi += 1) {
            if (holo_registry_probe(registry, pi, &error_buf, error_buf.len) != 0) {
                std.debug.print("plugin-multi-call probe failed index {d}: {s}\n", .{ pi, std.mem.sliceTo(&error_buf, 0) });
                return false;
            }
        }
    } else {
        if (!loadSource(registry, source_z.?)) return false;
        if (!no_probe) {
            const prc = holo_registry_probe(registry, 0, &error_buf, error_buf.len);
            if (prc != 0) {
                std.debug.print("plugin-call probe failed: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
                return false;
            }
        }
    }
    var selected: c_int = 0;
    if (!no_probe) {
        selected = holo_registry_select(registry, cap_z.ptr, &error_buf, error_buf.len);
        if (selected < 0) {
            std.debug.print("plugin-call select failed: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
            return false;
        }
    }
    var out: ?[*]u8 = null;
    var out_len: usize = 0;
    const crc = holo_registry_call_checked(registry, selected, op_z.ptr, cap_z.ptr,
        if (args.len == 0) null else args.ptr, args.len, &out, &out_len, &error_buf, error_buf.len);
    if (crc != 0) {
        std.debug.print("plugin-call op failed ({d}): {s}\n", .{ crc, std.mem.sliceTo(&error_buf, 0) });
        return false;
    }
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(allocator);
    text.appendSlice(allocator, "{\"selected\":") catch return false;
    var num: [32]u8 = undefined;
    text.appendSlice(allocator, std.fmt.bufPrint(&num, "{d}", .{selected}) catch return false) catch return false;
    text.appendSlice(allocator, ",\"len\":") catch return false;
    text.appendSlice(allocator, std.fmt.bufPrint(&num, "{d}", .{out_len}) catch return false) catch return false;
    text.appendSlice(allocator, ",\"hex\":\"") catch return false;
    if (out) |raw| {
        var j: usize = 0;
        while (j < out_len) : (j += 1) {
            text.appendSlice(allocator, std.fmt.bufPrint(&num, "{x:0>2}", .{raw[j]}) catch return false) catch return false;
        }
    }
    text.appendSlice(allocator, "\"}\n") catch return false;
    emitRaw(text.items);
    if (out) |raw| holo_registry_free_response(raw);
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
    const allocator = std.heap.page_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    out.appendSlice(allocator, "{\"loaded\":") catch return false;
    var number: [32]u8 = undefined;
    const count_text = std.fmt.bufPrint(&number, "{d}", .{count}) catch return false;
    out.appendSlice(allocator, count_text) catch return false;
    out.appendSlice(allocator, ",\"plugins\":[") catch return false;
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
        out.append(allocator, '}') catch return false;
    }
    out.appendSlice(allocator, "]}") catch return false;
    emitResponse(out.items);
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

    var required: ?[:0]const u8 = null;
    var option_index: usize = 5;
    while (option_index < args.len) : (option_index += 1) {
        if (std.mem.eql(u8, args[option_index], "--require")) {
            if (option_index + 1 >= args.len) {
                std.debug.print("query: --require needs a capability name\n", .{});
                return false;
            }
            required = args[option_index + 1];
            option_index += 1;
        } else {
            std.debug.print("query: unknown option {s}\n", .{args[option_index]});
            return false;
        }
    }
    // Gating needs observed capabilities; probe first so that --require has
    // something real to compare against.
    if (required != null) {
        var probe_error: [1024]u8 = undefined;
        if (holo_registry_probe(registry, 0, &probe_error, probe_error.len) != 0) {
            std.debug.print("query: probe failed: {s}\n", .{
                std.mem.sliceTo(&probe_error, 0),
            });
            return false;
        }
    }

    const allocator = std.heap.page_allocator;
    // "@path" reads the request from a file; this avoids shell quoting on
    // Windows, where embedded double quotes in native arguments get mangled.
    var request_from_file: ?[]u8 = null;
    defer if (request_from_file) |bytes| allocator.free(bytes);
    const request_text: []const u8 = if (args[4].len > 0 and args[4][0] == '@') blk: {
        const path = allocSentinel(allocator, args[4][1..]) orelse {
            std.debug.print("query: out of memory\n", .{});
            return false;
        };
        defer allocator.free(path);
        const bytes = readFileBytes(allocator, path) orelse {
            std.debug.print("query: cannot read request file {s}\n", .{args[4][1..]});
            return false;
        };
        request_from_file = bytes;
        break :blk bytes;
    } else args[4];
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, request_text, .{}) catch {
        std.debug.print("query: request is not valid JSON\n", .{});
        return false;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        std.debug.print("query: request must be a JSON object\n", .{});
        return false;
    }
    const root = parsed.value.object;
    const op_value = root.get("op") orelse {
        std.debug.print("query: missing op\n", .{});
        return false;
    };
    if (op_value != .string) {
        std.debug.print("query: op must be a string\n", .{});
        return false;
    }
    const op = op_value.string;
    var out: ?[*]u8 = null;
    var out_len: usize = 0;

    if (std.mem.eql(u8, op, "get_page")) {
        const page_value = root.get("page") orelse {
            std.debug.print("query: missing page\n", .{});
            return false;
        };
        if (page_value != .integer or page_value.integer < 0 or page_value.integer > 0xFFFFFFFF) {
            std.debug.print("query: page must be a u32\n", .{});
            return false;
        }
        const page: u32 = @intCast(page_value.integer);
        var buffer: [4]u8 = undefined;
        putU32(&buffer, page);
        if (!callOpChecked(registry, 0, "get_page", &buffer, required, &out, &out_len)) return false;
        if (out) |value| {
            emitPage(page, value[0..out_len]);
            holo_registry_free_response(value);
        }
        return true;
    }

    if (std.mem.eql(u8, op, "filter")) {
        const needle_value = root.get("needle") orelse {
            std.debug.print("query: missing needle\n", .{});
            return false;
        };
        const text_value = root.get("text") orelse {
            std.debug.print("query: missing text\n", .{});
            return false;
        };
        if (needle_value != .string or text_value != .string) {
            std.debug.print("query: needle and text must be strings\n", .{});
            return false;
        }
        const needle = needle_value.string;
        const text = text_value.string;
        var list: std.ArrayList(u8) = .empty;
        defer list.deinit(allocator);
        var length_bytes: [4]u8 = undefined;
        putU32(&length_bytes, @intCast(needle.len));
        list.appendSlice(allocator, &length_bytes) catch return false;
        list.appendSlice(allocator, needle) catch return false;
        putU32(&length_bytes, @intCast(text.len));
        list.appendSlice(allocator, &length_bytes) catch return false;
        list.appendSlice(allocator, text) catch return false;
        if (!callOpChecked(registry, 0, "filter", list.items, required, &out, &out_len)) return false;
        if (out) |value| {
            if (out_len >= 4) {
                emitCount(readU32(value[0..4]));
            }
            holo_registry_free_response(value);
        }
        return true;
    }

    if (std.mem.eql(u8, op, "search")) {
        const needle_value = root.get("needle") orelse {
            std.debug.print("query: missing needle\n", .{});
            return false;
        };
        if (needle_value != .string) {
            std.debug.print("query: needle must be a string\n", .{});
            return false;
        }
        var list: std.ArrayList(u8) = .empty;
        defer list.deinit(allocator);
        var length_bytes: [4]u8 = undefined;
        putU32(&length_bytes, @intCast(needle_value.string.len));
        list.appendSlice(allocator, &length_bytes) catch return false;
        list.appendSlice(allocator, needle_value.string) catch return false;
        if (!callOpChecked(registry, 0, "search", list.items, required, &out, &out_len)) return false;
        if (out) |value| {
            if (out_len >= 4) {
                const count = readU32(value[0..4]);
                var buffer: std.ArrayList(u8) = .empty;
                defer buffer.deinit(allocator);
                buffer.appendSlice(allocator, "{\"op\":\"search\",\"count\":") catch return false;
                var number: [128]u8 = undefined;
                const count_text = std.fmt.bufPrint(&number, "{d}", .{count}) catch return false;
                buffer.appendSlice(allocator, count_text) catch return false;
                buffer.appendSlice(allocator, ",\"hits\":[") catch return false;
                var index: usize = 0;
                while (index < count and 4 + (index + 1) * 12 <= out_len) : (index += 1) {
                    const base = 4 + index * 12;
                    const hit = std.fmt.bufPrint(&number, "{s}{{\"page\":{d},\"offset\":{d}}}", .{
                        if (index == 0) "" else ",",
                        readU32(value[base .. base + 4]),
                        readU64(value[base + 4 .. base + 12]),
                    }) catch return false;
                    buffer.appendSlice(allocator, hit) catch return false;
                }
                buffer.appendSlice(allocator, "]}\n") catch return false;
                emitRaw(buffer.items);
            }
            holo_registry_free_response(value);
        }
        return true;
    }

    if (std.mem.eql(u8, op, "align")) {
        const needle_value = root.get("needle") orelse {
            std.debug.print("query: missing needle\n", .{});
            return false;
        };
        const haystack_value = root.get("haystack") orelse {
            std.debug.print("query: missing haystack\n", .{});
            return false;
        };
        if (needle_value != .string or haystack_value != .string) {
            std.debug.print("query: needle and haystack must be strings\n", .{});
            return false;
        }
        var list: std.ArrayList(u8) = .empty;
        defer list.deinit(allocator);
        list.appendSlice(allocator, "{\"needle\":") catch return false;
        appendEscaped(&list, allocator, needle_value.string) catch return false;
        list.appendSlice(allocator, ",\"haystack\":") catch return false;
        appendEscaped(&list, allocator, haystack_value.string) catch return false;
        if (root.get("min")) |min_value| {
            if (min_value == .integer) {
                var number: [32]u8 = undefined;
                const text = std.fmt.bufPrint(&number, ",\"min\":{d}", .{min_value.integer}) catch return false;
                list.appendSlice(allocator, text) catch return false;
            }
        }
        list.appendSlice(allocator, "}") catch return false;
        if (!callOpChecked(registry, 0, "align", list.items, required, &out, &out_len)) return false;
        if (out) |value| {
            var header: [64]u8 = undefined;
            const prefix = std.fmt.bufPrint(&header, "{{\"op\":\"align\",\"result\":", .{}) catch return false;
            emitRaw(prefix);
            emitRaw(value[0..out_len]);
            emitRaw("}\n");
            holo_registry_free_response(value);
        }
        return true;
    }

    if (std.mem.eql(u8, op, "read")) {
        const path_value = root.get("path") orelse {
            std.debug.print("query: missing path\n", .{});
            return false;
        };
        if (path_value != .string) {
            std.debug.print("query: path must be a string\n", .{});
            return false;
        }
        if (!callOpChecked(registry, 0, "read", path_value.string, required, &out, &out_len)) return false;
        if (out) |value| {
            emitTextOp("read", value[0..out_len]);
            holo_registry_free_response(value);
        }
        return true;
    }

    std.debug.print("query: unsupported op {s}\n", .{op});
    return false;
}

extern fn holo_registry_stream(
    registry: ?*anyopaque,
    index: c_int,
    op: [*:0]const u8,
    args: ?[*]const u8,
    args_len: usize,
    sink: *const fn (?*anyopaque, ?[*]const u8, usize, u64, c_int) callconv(.c) c_int,
    sink_ctx: ?*anyopaque,
    max_chunks: usize,
    out_stopped: *c_int,
    error_out: [*]u8,
    error_len: usize,
) c_int;

/// Writes one stream block to a file descriptor, optionally decoding the
/// search record layout into text lines. The host never interprets the block;
/// the CLI may, because its output format is user facing.
const StreamSink = struct {
    records: bool,
    v2: bool,
    bytes: u64 = 0,
    blocks: usize = 0,
    failed: bool = false,
    started_ms: i64 = 0,
    first_block_ms: i64 = -1,
    decoder: recmod.Decoder = .{ .v2 = false },
};

const builtin = @import("builtin");

const Timespec = extern struct { tv_sec: c_longlong, tv_nsec: c_long };
extern fn timespec_get(ts: *Timespec, base: c_int) c_int;

/// Wall-clock milliseconds for the "time to first block" line. Zig 0.17 moved
/// clocks behind std.Io, so the C11 call is used directly.
fn nowMs() i64 {
    var ts: Timespec = .{ .tv_sec = 0, .tv_nsec = 0 };
    if (timespec_get(&ts, 1) == 0) return 0;
    return @as(i64, ts.tv_sec) * 1000 + @divTrunc(@as(i64, ts.tv_nsec), 1_000_000);
}

extern fn _write(fd: c_int, buf: *const anyopaque, count: c_uint) c_int;
extern fn write(fd: c_int, buf: *const anyopaque, count: usize) isize;
extern fn _setmode(fd: c_int, mode: c_int) c_int;

/// How the Windows CRT is switched to binary mode on a file descriptor.
const win_binary_mode: c_int = 0x8000;

/// The stream command's stdout is a byte channel, not text: without binary
/// mode the CRLF translation would turn every 0x0A byte in a page, count or
/// offset into 0x0D 0x0A.
fn makeStdoutBinary() bool {
    if (comptime builtin.os.tag == .windows) {
        return _setmode(1, win_binary_mode) != -1;
    }
    return true;
}

/// Writes raw bytes to stdout. The stream command only ever writes to stdout;
/// callers redirect it (`holotheca stream ... > page.bin`). Zig 0.17 routes
/// file I/O through std.Io, so libc's write is used directly here.
fn writeStdout(bytes: []const u8) bool {
    if (bytes.len == 0) return true;
    if (comptime builtin.os.tag == .windows) {
        var written: usize = 0;
        while (written < bytes.len) {
            const chunk = @min(bytes.len - written, 1 << 20);
            const n = _write(1, bytes.ptr + written, @intCast(chunk));
            if (n <= 0) return false;
            written += @intCast(n);
        }
        return true;
    } else {
        var written: usize = 0;
        while (written < bytes.len) {
            const n = write(1, bytes.ptr + written, bytes.len - written);
            if (n <= 0) return false;
            written += @intCast(n);
        }
        return true;
    }
}

fn streamSink(ctx: ?*anyopaque, data: ?[*]const u8, len: usize, cursor: u64, more: c_int) callconv(.c) c_int {
    _ = cursor;
    const state: *StreamSink = @ptrCast(@alignCast(ctx.?));
    state.blocks += 1;
    if (state.first_block_ms < 0) {
        state.first_block_ms = nowMs() - state.started_ms;
    }
    if (len == 0) {
        if (!state.records) return 0;
        // In records mode an empty block is only legal where the layout allows
        // it: a v1 continuation block, never v1's first block and never v2
        // (which always carries its 4-byte count). The decoder decides.
        _ = state.decoder.feed(&[_]u8{}, more != 0) orelse {
            state.failed = true;
            return -1;
        };
        if (more == 0 and !state.decoder.finish()) {
            state.failed = true;
            return -1;
        }
        return 0;
    }
    if (data == null) {
        state.failed = true;
        return -1;
    }
    const bytes = data.?[0..len];
    state.bytes += len;
    if (!state.records) {
        return if (writeStdout(bytes)) 0 else -1;
    }
    const payload = state.decoder.feed(bytes, more != 0) orelse {
        state.failed = true;
        return -1;
    };
    const rec: usize = if (state.v2) 20 else 12;
    var offset: usize = 0;
    var line: [96]u8 = undefined;
    while (offset < payload.len) : (offset += rec) {
        const page = readU32(payload[offset..][0..4]);
        const text = if (state.v2)
            std.fmt.bufPrint(&line, "{d}\t{d}\t{d}\n", .{
                page,
                readU64(payload[offset + 4 ..][0..8]),
                readU64(payload[offset + 12 ..][0..8]),
            }) catch return -1
        else
            std.fmt.bufPrint(&line, "{d}\t{d}\n", .{
                page,
                readU64(payload[offset + 4 ..][0..8]),
            }) catch return -1;
        if (!writeStdout(text)) return -1;
    }
    if (more == 0 and !state.decoder.finish()) {
        state.failed = true;
        return -1;
    }
    return 0;
}

fn isChunkedOp(op: []const u8) bool {
    return std.mem.eql(u8, op, "get_page") or
        std.mem.eql(u8, op, "search") or
        std.mem.eql(u8, op, "search.v2");
}

/// `holotheca stream <plugin.dll> <unit-root> <json|@file>
///  [--require <capability>] [--max-chunks <n>] [--records]`
///
/// Drives one chunked op to completion and writes the bytes to stdout
/// (redirect to a file for big pages). `--records` decodes search records
/// into text lines instead of writing the raw block layout. Exit codes: 0
/// complete, 1 failed, 3 stopped early (max-chunks or a closed consumer).
fn cmdStream(args: []const [:0]const u8) bool {
    if (args.len < 5) {
        usage();
        return false;
    }
    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);
    _ = holo_registry_set_unit_root(registry, args[3].ptr);
    if (!load(registry, args[2])) return false;

    var required: ?[:0]const u8 = null;
    var records = false;
    var max_chunks: usize = 0;
    var option: usize = 5;
    while (option < args.len) : (option += 1) {
        if (std.mem.eql(u8, args[option], "--require")) {
            if (option + 1 >= args.len) {
                std.debug.print("stream: --require needs a capability\n", .{});
                return false;
            }
            required = args[option + 1];
            option += 1;
        } else if (std.mem.eql(u8, args[option], "--max-chunks")) {
            if (option + 1 >= args.len) {
                std.debug.print("stream: --max-chunks needs a number\n", .{});
                return false;
            }
            max_chunks = std.fmt.parseInt(usize, args[option + 1], 10) catch {
                std.debug.print("stream: --max-chunks needs a number\n", .{});
                return false;
            };
            option += 1;
        } else if (std.mem.eql(u8, args[option], "--records")) {
            records = true;
        } else {
            std.debug.print("stream: unknown option {s}\n", .{args[option]});
            return false;
        }
    }
    if (required != null) {
        var probe_error: [1024]u8 = undefined;
        if (holo_registry_probe(registry, 0, &probe_error, probe_error.len) != 0) {
            std.debug.print("stream: probe failed: {s}\n", .{std.mem.sliceTo(&probe_error, 0)});
            return false;
        }
    }

    const allocator = std.heap.page_allocator;
    var request_from_file: ?[]u8 = null;
    defer if (request_from_file) |bytes| allocator.free(bytes);
    const request_text: []const u8 = if (args[4].len > 0 and args[4][0] == '@') blk: {
        const path = allocSentinel(allocator, args[4][1..]) orelse {
            std.debug.print("stream: out of memory\n", .{});
            return false;
        };
        defer allocator.free(path);
        const bytes = readFileBytes(allocator, path) orelse {
            std.debug.print("stream: cannot read request file {s}\n", .{args[4][1..]});
            return false;
        };
        request_from_file = bytes;
        break :blk bytes;
    } else args[4];
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, request_text, .{}) catch {
        std.debug.print("stream: request is not valid JSON\n", .{});
        return false;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        std.debug.print("stream: request is not an object\n", .{});
        return false;
    }
    const op_value = parsed.value.object.get("op") orelse {
        std.debug.print("stream: missing op\n", .{});
        return false;
    };
    if (op_value != .string) {
        std.debug.print("stream: op must be a string\n", .{});
        return false;
    }
    const op = op_value.string;
    if (!isChunkedOp(op)) {
        std.debug.print("stream: op {s} is not chunked; use query\n", .{op});
        return false;
    }
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(allocator);
    if (std.mem.eql(u8, op, "get_page")) {
        const page_value = parsed.value.object.get("page") orelse {
            std.debug.print("stream: missing page\n", .{});
            return false;
        };
        if (page_value != .integer or page_value.integer < 0 or page_value.integer > 0xFFFFFFFF) {
            std.debug.print("stream: page must be a u32\n", .{});
            return false;
        }
        var buffer: [4]u8 = undefined;
        putU32(&buffer, @intCast(page_value.integer));
        list.appendSlice(allocator, &buffer) catch return false;
    } else {
        const needle_value = parsed.value.object.get("needle") orelse {
            std.debug.print("stream: missing needle\n", .{});
            return false;
        };
        if (needle_value != .string) {
            std.debug.print("stream: needle must be a string\n", .{});
            return false;
        }
        var length_bytes: [4]u8 = undefined;
        putU32(&length_bytes, @intCast(needle_value.string.len));
        list.appendSlice(allocator, &length_bytes) catch return false;
        list.appendSlice(allocator, needle_value.string) catch return false;
    }

    var op_z: [64]u8 = undefined;
    if (op.len >= op_z.len) return false;
    @memcpy(op_z[0..op.len], op);
    op_z[op.len] = 0;
    const op_name: [:0]const u8 = op_z[0..op.len :0];

    if (!makeStdoutBinary()) {
        std.debug.print("stream: cannot switch stdout to binary mode\n", .{});
        return false;
    }
    var sink = StreamSink{
        .records = records,
        .v2 = std.mem.eql(u8, op, "search.v2"),
        .started_ms = nowMs(),
        .decoder = .{ .v2 = std.mem.eql(u8, op, "search.v2") },
    };
    var stopped: c_int = 0;
    var error_buf: [1024]u8 = undefined;
    const rc = holo_registry_stream(
        registry,
        0,
        op_name.ptr,
        if (list.items.len == 0) null else list.items.ptr,
        list.items.len,
        streamSink,
        &sink,
        max_chunks,
        &stopped,
        &error_buf,
        error_buf.len,
    );
    if (rc != 0) {
        std.debug.print("stream failed ({d}): {s}\n", .{ rc, std.mem.sliceTo(&error_buf, 0) });
        return false;
    }
    if (sink.failed) {
        std.debug.print("stream failed: block is not a valid record frame\n", .{});
        return false;
    }
    std.debug.print("stream: blocks={d} bytes={d} first_block_ms={d} {s}\n", .{
        sink.blocks,
        sink.bytes,
        sink.first_block_ms,
        if (stopped != 0) "stopped" else "complete",
    });
    if (stopped != 0) {
        std.process.exit(3);
    }
    return true;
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

fn cmdProbe(args: []const [:0]const u8) bool {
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

    const allocator = std.heap.page_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    out.appendSlice(allocator, "{\"unit\":") catch return false;
    const unit_id = holo_registry_unit_id(registry);
    appendJsonString(&out, allocator, if (unit_id) |value| std.mem.span(value) else "");
    out.appendSlice(allocator, ",\"plugins\":[") catch return false;

    var all_ok = true;
    const count = holo_registry_count(registry);
    var index: c_int = 0;
    while (index < count) : (index += 1) {
        if (index > 0) {
            out.append(allocator, ',') catch return false;
        }
        out.appendSlice(allocator, "{\"id\":") catch return false;
        const id = holo_registry_plugin_id(registry, index);
        appendJsonString(&out, allocator, if (id) |value| std.mem.span(value) else "");

        var error_buf: [1024]u8 = undefined;
        const rc = holo_registry_probe(registry, index, &error_buf, error_buf.len);
        out.appendSlice(allocator, ",\"observed\":") catch return false;
        if (rc == 0) {
            out.append(allocator, '[') catch return false;
            const observed = holo_registry_plugin_observed_count(registry, index);
            var k: usize = 0;
            while (k < observed) : (k += 1) {
                if (k > 0) {
                    out.append(allocator, ',') catch return false;
                }
                const name = holo_registry_plugin_observed(registry, index, k);
                appendJsonString(&out, allocator, if (name) |value| std.mem.span(value) else "");
            }
            out.append(allocator, ']') catch return false;
        } else {
            // No probe, no observation: say so instead of echoing declared.
            all_ok = false;
            out.appendSlice(allocator, "\"unverified\",\"error\":") catch return false;
            appendJsonString(&out, allocator, std.mem.sliceTo(&error_buf, 0));
        }
        out.appendSlice(allocator, "}") catch return false;
    }
    out.appendSlice(allocator, "]}") catch return false;
    emitResponse(out.items);
    return all_ok;
}

fn cmdSelect(args: []const [:0]const u8) bool {
    if (args.len < 5) {
        usage();
        return false;
    }
    var capability: ?[:0]const u8 = null;
    var sources_end: usize = args.len;
    var arg_index: usize = 3;
    while (arg_index < args.len) : (arg_index += 1) {
        if (std.mem.eql(u8, args[arg_index], "--cap")) {
            if (arg_index + 1 >= args.len) {
                std.debug.print("select: --cap needs a capability name\n", .{});
                return false;
            }
            capability = args[arg_index + 1];
            sources_end = arg_index;
            break;
        }
    }
    const wanted = capability orelse {
        std.debug.print("select: --cap is required\n", .{});
        return false;
    };
    if (sources_end <= 3) {
        std.debug.print("select: at least one plugin is required\n", .{});
        return false;
    }

    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);
    _ = holo_registry_set_unit_root(registry, args[2].ptr);
    var source_index: usize = 3;
    while (source_index < sources_end) : (source_index += 1) {
        if (!loadSource(registry, args[source_index])) return false;
    }
    if (!openUnit(registry, args[2])) return false;

    var error_buf: [1024]u8 = undefined;
    const selected = holo_registry_select(registry, wanted.ptr, &error_buf, error_buf.len);
    if (selected < 0) {
        std.debug.print("select failed: {s}\n", .{std.mem.sliceTo(&error_buf, 0)});
        return false;
    }

    const id = holo_registry_plugin_id(registry, selected);
    const allocator = std.heap.page_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    out.appendSlice(allocator, "{\"capability\":") catch return false;
    appendJsonString(&out, allocator, std.mem.span(wanted.ptr));
    out.appendSlice(allocator, ",\"plugin\":") catch return false;
    appendJsonString(&out, allocator, if (id) |value| std.mem.span(value) else "");
    var buffer: [48]u8 = undefined;
    const tail = std.fmt.bufPrint(&buffer, ",\"index\":{d}}}", .{selected}) catch return false;
    out.appendSlice(allocator, tail) catch return false;
    emitResponse(out.items);
    return true;
}

const Verdict = struct {
    ok: bool = false,
    detail: [256]u8 = undefined,
    detail_len: usize = 0,
};

fn setDetail(verdict: *Verdict, comptime format: []const u8, values: anytype) void {
    const text = std.fmt.bufPrint(&verdict.detail, format, values) catch {
        verdict.detail_len = 0;
        return;
    };
    verdict.detail_len = text.len;
}

fn callCapture(
    registry: ?*anyopaque,
    op: [:0]const u8,
    args: []const u8,
    out: *?[*]u8,
    out_len: *usize,
    error_buf: *[1024]u8,
) c_int {
    return holo_registry_call_checked(
        registry,
        0,
        op.ptr,
        null,
        if (args.len == 0) null else args.ptr,
        args.len,
        out,
        out_len,
        error_buf,
        error_buf.len,
    );
}

fn appendLe32(list: *std.ArrayList(u8), allocator: std.mem.Allocator, value: u32) !void {
    var buffer: [4]u8 = undefined;
    std.mem.writeInt(u32, &buffer, value, .little);
    try list.appendSlice(allocator, &buffer);
}

fn evalAssertion(
    allocator: std.mem.Allocator,
    registry: ?*anyopaque,
    query: std.json.Value,
    expect: std.json.Value,
) Verdict {
    var verdict: Verdict = .{};
    if (query != .object or expect != .object) {
        setDetail(&verdict, "assertion needs object query and expect", .{});
        return verdict;
    }
    const op_value = query.object.get("op") orelse {
        setDetail(&verdict, "query has no op", .{});
        return verdict;
    };
    if (op_value != .string) {
        setDetail(&verdict, "query op is not a string", .{});
        return verdict;
    }
    const op = op_value.string;

    var args: std.ArrayList(u8) = .empty;
    defer args.deinit(allocator);
    if (std.mem.eql(u8, op, "get_page")) {
        const page = query.object.get("page") orelse {
            setDetail(&verdict, "get_page needs page", .{});
            return verdict;
        };
        if (page != .integer or page.integer < 0) {
            setDetail(&verdict, "page is not a non-negative integer", .{});
            return verdict;
        }
        appendLe32(&args, allocator, @intCast(page.integer)) catch return verdict;
    } else if (std.mem.eql(u8, op, "filter")) {
        const needle = query.object.get("needle") orelse {
            setDetail(&verdict, "filter needs needle", .{});
            return verdict;
        };
        const text = query.object.get("text") orelse {
            setDetail(&verdict, "filter needs text", .{});
            return verdict;
        };
        if (needle != .string or text != .string) {
            setDetail(&verdict, "needle and text must be strings", .{});
            return verdict;
        }
        appendLe32(&args, allocator, @intCast(needle.string.len)) catch return verdict;
        args.appendSlice(allocator, needle.string) catch return verdict;
        appendLe32(&args, allocator, @intCast(text.string.len)) catch return verdict;
        args.appendSlice(allocator, text.string) catch return verdict;
    } else if (std.mem.eql(u8, op, "read")) {
        const path = query.object.get("path") orelse {
            setDetail(&verdict, "read needs path", .{});
            return verdict;
        };
        if (path != .string) {
            setDetail(&verdict, "path must be a string", .{});
            return verdict;
        }
        args.appendSlice(allocator, path.string) catch return verdict;
    } else {
        setDetail(&verdict, "unsupported assertion op \"{s}\"", .{op});
        return verdict;
    }

    const op_z = allocator.allocSentinel(u8, op.len, 0) catch return verdict;
    defer allocator.free(op_z);
    @memcpy(op_z[0..op.len], op);

    var response: ?[*]u8 = null;
    var response_len: usize = 0;
    var error_buf: [1024]u8 = undefined;
    error_buf[0] = 0;
    const rc = callCapture(registry, op_z, args.items, &response, &response_len, &error_buf);
    defer if (response != null) holo_registry_free_response(response);
    const data: []const u8 = if (response) |ptr| ptr[0..response_len] else "";

    // expect.error: the query must fail (optionally with a message substring).
    if (expect.object.get("error")) |error_expect| {
        if (rc == 0) {
            setDetail(&verdict, "expected an error, the query succeeded", .{});
            return verdict;
        }
        if (error_expect == .string) {
            const message = std.mem.sliceTo(&error_buf, 0);
            if (std.mem.indexOf(u8, message, error_expect.string) == null) {
                setDetail(&verdict, "error does not contain \"{s}\"", .{error_expect.string});
                return verdict;
            }
        }
        verdict.ok = true;
        setDetail(&verdict, "failed as expected", .{});
        return verdict;
    }

    if (rc != 0) {
        setDetail(&verdict, "query failed: {s}", .{std.mem.sliceTo(&error_buf, 0)});
        return verdict;
    }

    if (expect.object.get("count")) |count_value| {
        if (count_value != .integer or data.len != 4) {
            setDetail(&verdict, "count expectation needs a 4-byte result", .{});
            return verdict;
        }
        const actual = std.mem.readInt(u32, data[0..4], .little);
        if (actual != @as(u32, @intCast(count_value.integer))) {
            setDetail(&verdict, "expected count {d}, got {d}", .{
                count_value.integer,
                actual,
            });
            return verdict;
        }
        verdict.ok = true;
        setDetail(&verdict, "count is {d}", .{actual});
        return verdict;
    }
    if (expect.object.get("count_at_least") orelse expect.object.get("count_at_most")) |bound_value| {
        if (bound_value != .integer or data.len != 4) {
            setDetail(&verdict, "count bound needs a 4-byte result", .{});
            return verdict;
        }
        const actual = std.mem.readInt(u32, data[0..4], .little);
        const bound: u32 = @intCast(bound_value.integer);
        const is_least = expect.object.get("count_at_least") != null;
        if (is_least and actual < bound) {
            setDetail(&verdict, "expected count at least {d}, got {d}", .{ bound, actual });
            return verdict;
        }
        if (!is_least and actual > bound) {
            setDetail(&verdict, "expected count at most {d}, got {d}", .{ bound, actual });
            return verdict;
        }
        verdict.ok = true;
        setDetail(&verdict, "count is {d}", .{actual});
        return verdict;
    }
    if (expect.object.get("text_equals")) |text_value| {
        if (text_value != .string) {
            setDetail(&verdict, "text_equals must be a string", .{});
            return verdict;
        }
        if (!std.mem.eql(u8, data, text_value.string)) {
            setDetail(&verdict, "text differs", .{});
            return verdict;
        }
        verdict.ok = true;
        setDetail(&verdict, "text equals", .{});
        return verdict;
    }
    if (expect.object.get("text_prefix")) |text_value| {
        if (text_value != .string) {
            setDetail(&verdict, "text_prefix must be a string", .{});
            return verdict;
        }
        if (!std.mem.startsWith(u8, data, text_value.string)) {
            setDetail(&verdict, "text does not start with \"{s}\"", .{text_value.string});
            return verdict;
        }
        verdict.ok = true;
        setDetail(&verdict, "text starts with the prefix", .{});
        return verdict;
    }
    if (expect.object.get("text_contains")) |text_value| {
        if (text_value != .string) {
            setDetail(&verdict, "text_contains must be a string", .{});
            return verdict;
        }
        if (std.mem.indexOf(u8, data, text_value.string) == null) {
            setDetail(&verdict, "text does not contain \"{s}\"", .{text_value.string});
            return verdict;
        }
        verdict.ok = true;
        setDetail(&verdict, "text contains the substring", .{});
        return verdict;
    }
    setDetail(&verdict, "expect has no known operator", .{});
    return verdict;
}

fn cmdAssert(args: []const [:0]const u8) bool {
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

    const manifest = holo_registry_unit_manifest(registry) orelse {
        std.debug.print("assert: unit manifest is not available\n", .{});
        return false;
    };
    const allocator = std.heap.page_allocator;
    var manifest_text: []const u8 = std.mem.span(manifest);
    // std.json does not skip a BOM; the C parser does, so strip it here too.
    if (manifest_text.len >= 3 and manifest_text[0] == 0xEF and
        manifest_text[1] == 0xBB and manifest_text[2] == 0xBF)
    {
        manifest_text = manifest_text[3..];
    }
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, manifest_text, .{}) catch {
        std.debug.print("assert: unit manifest is not valid JSON\n", .{});
        return false;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        std.debug.print("assert: unit manifest is not an object\n", .{});
        return false;
    }

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    out.appendSlice(allocator, "{\"unit\":") catch return false;
    const unit_id = holo_registry_unit_id(registry);
    appendJsonString(&out, allocator, if (unit_id) |value| std.mem.span(value) else "");
    out.appendSlice(allocator, ",\"assertions\":[") catch return false;

    var declared: usize = 0;
    var failures: usize = 0;
    const assertions = parsed.value.object.get("assertions");
    if (assertions) |value| {
        if (value != .array) {
            std.debug.print("assert: assertions is not an array\n", .{});
            return false;
        }
        for (value.array.items, 0..) |item, index| {
            declared += 1;
            if (index > 0) {
                out.append(allocator, ',') catch return false;
            }
            var verdict: Verdict = .{};
            if (item != .object) {
                setDetail(&verdict, "assertion is not an object", .{});
            } else {
                const query = item.object.get("query");
                const expect = item.object.get("expect");
                if (query == null or expect == null) {
                    setDetail(&verdict, "assertion needs query and expect", .{});
                } else {
                    verdict = evalAssertion(allocator, registry, query.?, expect.?);
                }
            }
            if (!verdict.ok) {
                failures += 1;
            }
            out.appendSlice(allocator, "{\"index\":") catch return false;
            var number: [32]u8 = undefined;
            const index_text = std.fmt.bufPrint(&number, "{d}", .{index}) catch return false;
            out.appendSlice(allocator, index_text) catch return false;
            out.appendSlice(allocator, ",\"ok\":") catch return false;
            out.appendSlice(allocator, if (verdict.ok) "true" else "false") catch return false;
            out.appendSlice(allocator, ",\"detail\":") catch return false;
            appendJsonString(&out, allocator, verdict.detail[0..verdict.detail_len]);
            out.append(allocator, '}') catch return false;
        }
    }
    out.appendSlice(allocator, "],\"declared\":") catch return false;
    var count_buf: [64]u8 = undefined;
    const declared_text = std.fmt.bufPrint(&count_buf, "{d},\"failed\":{d},\"ok\":", .{ declared, failures }) catch return false;
    out.appendSlice(allocator, declared_text) catch return false;
    out.appendSlice(allocator, if (failures == 0) "true" else "false") catch return false;
    // Empty assertions are not a pass: say it explicitly rather than implying L4.
    if (declared == 0) {
        out.appendSlice(allocator, ",\"note\":\"no assertions declared; L4 is not claimed\"") catch return false;
    }
    out.append(allocator, '}') catch return false;
    emitResponse(out.items);
    return failures == 0;
}

fn cmdLock(args: []const [:0]const u8) bool {
    if (args.len < 3) {
        usage();
        return false;
    }
    const registry = holo_registry_new() orelse return false;
    defer holo_registry_free(registry);

    applyTrust(registry, args[2]);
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
    const trusted = holo_registry_is_trusted(registry) != 0;
    const header_text = std.fmt.bufPrint(
        &header,
        "{{\"loaded\":{d},\"signed\":{s},\"ids\":[",
        .{ count, if (trusted) "true" else "false" },
    ) catch return false;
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
    const trusted = holo_registry_is_trusted(registry) != 0;

    // Probe only makes sense once a unit is bound; failures leave the plugin
    // reported as unverified (never inferred from declared).
    if (unit_ok) {
        const plugin_count = holo_registry_count(registry);
        var probe_index: c_int = 0;
        while (probe_index < plugin_count) : (probe_index += 1) {
            var error_buf: [1024]u8 = undefined;
            _ = holo_registry_probe(registry, probe_index, &error_buf, error_buf.len);
            // Optional op; a plugin without it leaves absent unverified.
            _ = holo_registry_absent(registry, probe_index, &error_buf, error_buf.len);
        }
    }

    const allocator = std.heap.page_allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);

    out.appendSlice(allocator, "{\"trust\":\"") catch return false;
    out.appendSlice(allocator, if (trusted) "signed" else "unsigned") catch return false;
    out.appendSlice(allocator, "\"") catch return false;
    out.appendSlice(allocator, if (healthy) ",\"healthy\":true" else ",\"healthy\":false") catch return false;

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
        // ADR-0011: v1 runs everything in-process; say so instead of implying
        // an isolation tier that does not exist.
        out.appendSlice(allocator, ",\"isolation\":\"none\"") catch return false;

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

        // ADR-0010: observed comes only from a successful probe. Without one,
        // report "unverified" rather than repeating declared.
        const verified = holo_registry_plugin_observed_verified(registry, index) != 0;
        out.appendSlice(allocator, ",\"observed\":") catch return false;
        if (!verified) {
            out.appendSlice(allocator, "\"unverified\"") catch return false;
        } else {
            out.append(allocator, '[') catch return false;
            const observed_count = holo_registry_plugin_observed_count(registry, index);
            var k: usize = 0;
            while (k < observed_count) : (k += 1) {
                if (k > 0) {
                    out.append(allocator, ',') catch return false;
                }
                const name = holo_registry_plugin_observed(registry, index, k);
                appendJsonString(&out, allocator, if (name) |value| std.mem.span(value) else "");
            }
            out.append(allocator, ']') catch return false;
        }

        out.appendSlice(allocator, ",\"absent\":") catch return false;
        const absent_verified = holo_registry_plugin_absent_verified(registry, index) != 0;
        if (!absent_verified) {
            // No absence information is not the same as "nothing is absent".
            out.appendSlice(allocator, "\"unknown\"") catch return false;
        } else {
            out.append(allocator, '[') catch return false;
            const absent_count = holo_registry_plugin_absent_count(registry, index);
            var absent_index: usize = 0;
            while (absent_index < absent_count) : (absent_index += 1) {
                if (absent_index > 0) {
                    out.append(allocator, ',') catch return false;
                }
                const absent_name = holo_registry_plugin_absent(registry, index, absent_index);
                appendJsonString(&out, allocator, if (absent_name) |value| std.mem.span(value) else "");
            }
            out.append(allocator, ']') catch return false;
        }

        out.appendSlice(allocator, ",\"effective\":") catch return false;
        if (!verified) {
            out.appendSlice(allocator, "\"unverified\"") catch return false;
        } else {
            // Core owns the formula: (declared 閳?observed) 閳?absent.
            out.append(allocator, '[') catch return false;
            const effective_count = holo_registry_plugin_effective_count(registry, index);
            var effective_index: usize = 0;
            while (effective_index < effective_count) : (effective_index += 1) {
                if (effective_index > 0) {
                    out.append(allocator, ',') catch return false;
                }
                const effective_name = holo_registry_plugin_effective(registry, index, effective_index);
                appendJsonString(&out, allocator, if (effective_name) |value| std.mem.span(value) else "");
            }
            out.append(allocator, ']') catch return false;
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
    // A configured public key makes the archive signature mandatory, and it is
    // checked before extraction: do not unpack what we cannot attribute.
    if (!g_allow_unsigned) {
        if (g_public_key) |*key| {
            if (holo_sig_verify_file(@ptrCast(key), args[2].ptr) != 0) {
                std.debug.print("unpack refused: {s} has no valid .sig for the configured public key\n", .{args[2]});
                return false;
            }
        }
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
    // Global trust flags are stripped before command dispatch.
    var filtered: std.ArrayList([:0]const u8) = .empty;
    defer filtered.deinit(allocator);
    var flag_index: usize = 0;
    while (flag_index < args.items.len) : (flag_index += 1) {
        const text = args.items[flag_index];
        if (flag_index >= 2 and std.mem.eql(u8, text, "--allow-unsigned")) {
            g_allow_unsigned = true;
            continue;
        }
        if (flag_index >= 2 and std.mem.eql(u8, text, "--publishers")) {
            if (flag_index + 1 >= args.items.len) {
                std.debug.print("--publishers needs a file path\n", .{});
                std.process.exit(1);
            }
            flag_index += 1;
            g_public_key = loadPublishers(allocator, args.items[flag_index]) orelse {
                std.debug.print("--publishers: rejected {s}\n", .{args.items[flag_index]});
                std.process.exit(1);
            };
            continue;
        }
        if (flag_index >= 2 and std.mem.eql(u8, text, "--public-key")) {
            if (flag_index + 1 >= args.items.len) {
                std.debug.print("--public-key needs a 64-char hex value\n", .{});
                std.process.exit(1);
            }
            flag_index += 1;
            g_public_key = parseKey(args.items[flag_index]) orelse {
                std.debug.print("--public-key must be 64 hex chars\n", .{});
                std.process.exit(1);
            };
            continue;
        }
        try filtered.append(allocator, args.items[flag_index]);
    }
    const items = filtered.items;
    if (items.len < 2) {
        usage();
        return;
    }    const command = std.mem.span(items[1].ptr);
    if (std.mem.eql(u8, command, "help") or std.mem.eql(u8, command, "--help") or
        std.mem.eql(u8, command, "-h"))
    {
        usage();
        return;
    }
    if (std.mem.eql(u8, command, "volume")) {
        // The volume commands return their own exit code (10 + HOLO_VOLUME_*).
        const volume_code = volume_commands.run(items, init.io);
        if (volume_code != 0) {
            std.process.exit(@intCast(volume_code));
        }
        return;
    }
    if (std.mem.eql(u8, command, "history") or std.mem.eql(u8, command, "pool")) {
        // WP03 history/pool commands: the C dispatcher parses arguments and
        // returns the CLI exit code (0, 2 usage, or 10 + HOLO_* code).
        const hp_code = history_commands.run(items, init.io);
        if (hp_code != 0) {
            std.process.exit(@intCast(hp_code));
        }
        return;
    }
    if (std.mem.eql(u8, command, "release")) {
        // WP04 release export/verify commands (C dispatcher; exit = 10 + code).
        const release_code = release_commands.run(items, init.io);
        if (release_code != 0) {
            std.process.exit(@intCast(release_code));
        }
        return;
    }
    if (std.mem.eql(u8, command, "bundle")) {
        const bundle_code = bundle_commands.run(items, init.io);
        if (bundle_code != 0) {
            std.process.exit(@intCast(bundle_code));
        }
        return;
    }
    if (std.mem.eql(u8, command, "pilot")) {
        const pilot_code = pilot_commands.run(items);
        if (pilot_code != 0) {
            std.process.exit(@intCast(pilot_code));
        }
        return;
    }
    if (std.mem.eql(u8, command, "index")) {
        if (!cmdIndex(items)) {
            std.process.exit(1);
        }
        return;
    }
    if (std.mem.eql(u8, command, "search")) {
        if (items.len >= 3 and std.mem.eql(u8, std.mem.span(items[2].ptr), "semantic")) {
            cmdSearchSemantic(items);
            return;
        }
        if (items.len >= 3 and std.mem.eql(u8, std.mem.span(items[2].ptr), "pinyin")) {
            cmdSearchPinyin(items);
            return;
        }
        if (items.len >= 3 and std.mem.eql(u8, std.mem.span(items[2].ptr), "synonyms")) {
            cmdSearchSynonyms(items);
            return;
        }
        if (items.len >= 3 and std.mem.eql(u8, std.mem.span(items[2].ptr), "sources")) {
            cmdSearchSources(items);
            return;
        }
        if (items.len >= 3 and std.mem.eql(u8, std.mem.span(items[2].ptr), "text")) {
            cmdSearchText(items);
            return;
        }
        std.debug.print("holotheca: E_USAGE: usage: holotheca search text <bundle> --table T --column C --query Q --rank bm25 [--profile original|nfc|compat] [--top K] [--evidence] [--all-terms]\n", .{});
        std.process.exit(2);
    }
    const ok = if (std.mem.eql(u8, command, "demo"))
        cmdDemo(items)
    else if (std.mem.eql(u8, command, "unit"))
        cmdUnit(items)
    else if (std.mem.eql(u8, command, "health"))
        cmdHealth(items)
    else if (std.mem.eql(u8, command, "probe"))
        cmdProbe(items)
    else if (std.mem.eql(u8, command, "select"))
        cmdSelect(items)
    else if (std.mem.eql(u8, command, "assert"))
        cmdAssert(items)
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
    else if (std.mem.eql(u8, command, "stream"))
        cmdStream(items)
    else if (std.mem.eql(u8, command, "pubkey"))
        cmdPublicKey(items)
    else if (std.mem.eql(u8, command, "sign"))
        cmdSign(items)
    else if (std.mem.eql(u8, command, "holoset-pack"))
        cmdHolosetPack(items)
    else if (std.mem.eql(u8, command, "store-stat"))
        cmdStoreStat(items)
    else if (std.mem.eql(u8, command, "store-query"))
        cmdStoreQuery(items)
    else if (std.mem.eql(u8, command, "snapshot"))
        cmdSnapshot(items)
    else if (std.mem.eql(u8, command, "align"))
        cmdAlign(items)
    else if (std.mem.eql(u8, command, "sql"))
        cmdSql(items)
    else if (std.mem.eql(u8, command, "plugin-call"))
        cmdPluginCall(items)
    else if (std.mem.eql(u8, command, "plugin-multi-call"))
        cmdPluginCall(items)
    else if (std.mem.eql(u8, command, "plugin-call-noprobe"))
        cmdPluginCall(items)
    else if (std.mem.eql(u8, command, "store-edge-prop"))
        cmdStoreEdgeProp(items)
    else if (std.mem.eql(u8, command, "store-text-index"))
        cmdStoreTextIndex(items)
    else if (std.mem.eql(u8, command, "store-index"))
        cmdStoreIndex(items)
    else if (std.mem.eql(u8, command, "store-prop"))
        cmdStoreProp(items)
    else if (std.mem.eql(u8, command, "store-find"))
        cmdStoreFind(items)
    else if (std.mem.eql(u8, command, "table-stat"))
        cmdTableStat(items)
    else if (std.mem.eql(u8, command, "holoset-cat"))
        cmdHolosetCat(items)
    else if (std.mem.eql(u8, command, "holoset-verify"))
        cmdHolosetVerify(items)
    else if (std.mem.eql(u8, command, "holoset-gc"))
        cmdHolosetGc(items)
    else if (std.mem.eql(u8, command, "sign-hex"))
        cmdSignHex(items)
    else if (std.mem.eql(u8, command, "verify-sig"))
        cmdVerifySig(items)
    else if (std.mem.eql(u8, command, "object"))
        object_actions.run(items, init.io)
    else blk: {
        usage();
        break :blk false;
    };
    if (!ok) {
        std.process.exit(1);
    }
}
