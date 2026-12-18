// SPDX-License-Identifier: Apache-2.0
// C ABI declarations used by the A05 object command module.
//
// The signatures and struct layouts mirror the pinned headers of the
// components already linked into the CLI:
//   include/holo/object_refs.h   (A02 object registry)
//   include/holo/region_map.h    (A03 region table / hit -> region)
//   include/holo/composition.h   (A04 composition store)
// plus core.c (runtime plugin registry), components-base io/sha256 helpers and
// the platform registry entry points. Nothing here is a new product ABI: the
// CLI is a plain C consumer.

const std = @import("std");

pub const HoloObjRefOutcome = c_int;
pub const HoloObjRefError = c_int;
pub const HoloRegionError = c_int;
pub const HoloCompError = c_int;

// ---------------------------------------------------------------------------
// A02: object_refs.h
// ---------------------------------------------------------------------------
pub const HoloObjRefRegistry = opaque {};
pub const HoloRegionMap = opaque {};
pub const HoloCompositionStore = opaque {};

pub const HoloObjRefRepoSpec = extern struct {
    repo: ?[*:0]const u8,
    kind: ?[*:0]const u8,
    status: ?[*:0]const u8,
    mounted: ?[*:0]const u8,
    current: ?[*:0]const u8,
    fallback: ?[*:0]const u8,
};

pub const HoloObjRefUnitSpec = extern struct {
    unit: ?[*:0]const u8,
    generation: ?[*:0]const u8,
};

pub const HoloObjRefSourcePin = extern struct {
    source: ?[*:0]const u8,
    sha256: ?[*:0]const u8,
};

pub const HoloObjRefSnapshotSpec = extern struct {
    repo: ?[*:0]const u8,
    id: ?[*:0]const u8,
    status: ?[*:0]const u8,
    retention: ?[*:0]const u8,
    units: ?[*]const HoloObjRefUnitSpec,
    unit_count: usize,
    pins: ?[*]const HoloObjRefSourcePin,
    pin_count: usize,
};

pub const HoloObjRefFacetSpec = extern struct {
    role: ?[*:0]const u8,
    content: ?[*]const u8,
    content_len: usize,
    space: ?[*:0]const u8,
    space_bytes: ?[*]const u8,
    space_len: usize,
    has_span: c_int,
    span_start: c_longlong,
    span_end: c_longlong,
    width: c_longlong,
    height: c_longlong,
    precision: ?[*:0]const u8,
    page: c_longlong,
    doc: ?[*:0]const u8,
    region: ?[*:0]const u8,
    has_line_offset: c_int,
    line_offset: c_longlong,
};

pub const HoloObjRefObjectSpec = extern struct {
    repo: ?[*:0]const u8,
    object: ?[*:0]const u8,
    kind: ?[*:0]const u8,
    unit: ?[*:0]const u8,
    generation: ?[*:0]const u8,
    default_facet: ?[*:0]const u8,
    facets: ?[*]const HoloObjRefFacetSpec,
    facet_count: usize,
    introduced: ?[*]const ?[*:0]const u8,
    introduced_count: usize,
};

pub const HoloObjRefResult = extern struct {
    outcome: HoloObjRefOutcome,
    err_code: HoloObjRefError,
    error_name: [40]u8,
    error_detail: [256]u8,
    repo: [65]u8,
    object: [129]u8,
    facet: [32]u8,
    unit: [65]u8,
    resolved_snapshot: [129]u8,
    resolved_generation: [128]u8,
    content_sha256: [65]u8,
    selected_sha256: [65]u8,
    selected: ?[*]u8,
    selected_len: usize,
    has_selector_range: c_int,
    selected_start: c_longlong,
    selected_end: c_longlong,
    has_logical_span: c_int,
    span_start: c_longlong,
    span_end: c_longlong,
    has_logical_space: c_int,
    logical_space: [192]u8,
    has_mapping: c_int,
    page: c_longlong,
    doc: [64]u8,
    region: [128]u8,
    has_line_offset: c_int,
    line_offset: c_longlong,
    has_rect: c_int,
    rect_x: c_longlong,
    rect_y: c_longlong,
    rect_w: c_longlong,
    rect_h: c_longlong,
    precision: [16]u8,
    image_width: c_longlong,
    image_height: c_longlong,
    promoted: c_int,
    promoted_repo: [65]u8,
    promoted_object: [129]u8,
    promoted_facet: [32]u8,
    promoted_snapshot: [129]u8,
};

pub const HoloObjRefStats = extern struct {
    repos: usize,
    snapshots: usize,
    spaces: usize,
    objects: usize,
    bindings: usize,
    blobs: usize,
    provenance: usize,
    index_entries: usize,
    annotations: usize,
};

pub const HoloObjRefBlobInfo = extern struct {
    sha256: [65]u8,
    bytes: c_longlong,
    stored_copies: c_int,
    binding_count: c_int,
    space_count: c_int,
    object_count: c_int,
};

pub extern fn holo_objref_open(dir: [*:0]const u8, create: c_int, out: *?*HoloObjRefRegistry, error_out: ?[*]u8, error_len: usize) HoloObjRefError;
pub extern fn holo_objref_close(reg: ?*HoloObjRefRegistry) void;
pub extern fn holo_objref_add_repo(reg: *HoloObjRefRegistry, spec: *const HoloObjRefRepoSpec, error_out: ?[*]u8, error_len: usize) HoloObjRefError;
pub extern fn holo_objref_add_snapshot(reg: *HoloObjRefRegistry, spec: *const HoloObjRefSnapshotSpec, error_out: ?[*]u8, error_len: usize) HoloObjRefError;
pub extern fn holo_objref_register_object(reg: *HoloObjRefRegistry, spec: *const HoloObjRefObjectSpec, error_out: ?[*]u8, error_len: usize) HoloObjRefError;
pub extern fn holo_objref_resolve(reg: *const HoloObjRefRegistry, ref_json: [*:0]const u8, result: *HoloObjRefResult, error_out: ?[*]u8, error_len: usize) HoloObjRefError;
pub extern fn holo_objref_result_clear(result: *HoloObjRefResult) void;
pub extern fn holo_objref_stats(reg: *const HoloObjRefRegistry, out: *HoloObjRefStats) HoloObjRefError;
pub extern fn holo_objref_blob_info(reg: *const HoloObjRefRegistry, sha256: [*:0]const u8, out: *HoloObjRefBlobInfo) HoloObjRefError;
pub extern fn holo_objref_annotation_count(reg: *const HoloObjRefRegistry, repo: [*:0]const u8, object: [*:0]const u8) usize;
pub extern fn holo_objref_annotation_key(reg: *const HoloObjRefRegistry, repo: [*:0]const u8, object: [*:0]const u8, index: usize) ?[*:0]const u8;
pub extern fn holo_objref_annotation_value(reg: *const HoloObjRefRegistry, repo: [*:0]const u8, object: [*:0]const u8, index: usize) ?[*:0]const u8;
pub extern fn holo_objref_error_name(error_code: HoloObjRefError) [*:0]const u8;
pub extern fn holo_objref_error_outcome(error_code: HoloObjRefError) HoloObjRefOutcome;
pub extern fn holo_objref_outcome_name(outcome: HoloObjRefOutcome) [*:0]const u8;

// ---------------------------------------------------------------------------
// A03: region_map.h
// ---------------------------------------------------------------------------
pub const HoloRegionMapConfig = extern struct {
    table_json: ?[*]const u8,
    table_len: usize,
    table_path: ?[*:0]const u8,
    table_sha256: ?[*:0]const u8,
    text_bytes: ?[*]const u8,
    text_len: usize,
    root_dir: ?[*:0]const u8,
    registry: ?*const HoloObjRefRegistry,
    registry_snapshot: ?[*:0]const u8,
    repo_status: ?[*:0]const u8,
};

pub const HoloRegionQuery = extern struct {
    unit: ?[*:0]const u8,
    generation: ?[*:0]const u8,
    snapshot: ?[*:0]const u8,
    text_sha256: ?[*:0]const u8,
    page: c_longlong,
    line_offset: c_longlong,
    match_offset: c_longlong,
    match_len: c_longlong,
    needle: ?[*:0]const u8,
    region: ?[*:0]const u8,
    precision: ?[*:0]const u8,
    want: c_int,
};

pub const HoloRegionResult = extern struct {
    outcome: HoloObjRefOutcome,
    err_code: HoloRegionError,
    error_name: [40]u8,
    error_detail: [256]u8,
    reason: [48]u8,
    repo: [65]u8,
    unit: [65]u8,
    generation: [128]u8,
    snapshot: [129]u8,
    content_version: [200]u8,
    text_sha256: [65]u8,
    has_hit: c_int,
    page: c_longlong,
    line_offset: c_longlong,
    match_offset: c_longlong,
    match_len: c_longlong,
    row_start: c_longlong,
    row_end: c_longlong,
    text_start: c_longlong,
    text_end: c_longlong,
    doc: [64]u8,
    has_region: c_int,
    region: [129]u8,
    line_start: c_longlong,
    line_end: c_longlong,
    text_col_start: c_longlong,
    text_col_end: c_longlong,
    rect_x: c_longlong,
    rect_y: c_longlong,
    rect_w: c_longlong,
    rect_h: c_longlong,
    coordinate_space: [32]u8,
    precision: [16]u8,
    requested_precision: [16]u8,
    region_text_sha256: [65]u8,
    region_text_bytes: c_longlong,
    page_image_state: c_int,
    page_image_error: HoloRegionError,
    page_image_reason: [48]u8,
    page_image_ref: [256]u8,
    page_image_sha256: [65]u8,
    page_rgb_sha256: [65]u8,
    page_width: c_longlong,
    page_height: c_longlong,
    page_rgb: ?[*]u8,
    page_rgb_len: usize,
    region_image_state: c_int,
    region_image_error: HoloRegionError,
    region_image_reason: [48]u8,
    region_image_source: [32]u8,
    region_image_ref: [256]u8,
    crop_rgb_sha256: [65]u8,
    crop_bytes: c_longlong,
    crop_rgb: ?[*]u8,
    crop_rgb_len: usize,
};

pub extern fn holo_region_map_open(cfg: *const HoloRegionMapConfig, out: *?*HoloRegionMap, error_out: ?[*]u8, error_len: usize) HoloRegionError;
pub extern fn holo_region_map_close(map: ?*HoloRegionMap) void;
pub extern fn holo_region_map_repo(map: *const HoloRegionMap) ?[*:0]const u8;
pub extern fn holo_region_map_unit(map: *const HoloRegionMap) ?[*:0]const u8;
pub extern fn holo_region_map_generation(map: *const HoloRegionMap) ?[*:0]const u8;
pub extern fn holo_region_map_snapshot(map: *const HoloRegionMap) ?[*:0]const u8;
pub extern fn holo_region_map_image_retention(map: *const HoloRegionMap) ?[*:0]const u8;
pub extern fn holo_region_map_table_sha256(map: *const HoloRegionMap) ?[*:0]const u8;
pub extern fn holo_region_map_region_count(map: *const HoloRegionMap) usize;
pub extern fn holo_region_map_page_image_count(map: *const HoloRegionMap) usize;
pub extern fn holo_region_locate(map: *const HoloRegionMap, query: *const HoloRegionQuery, result: *HoloRegionResult, error_out: ?[*]u8, error_len: usize) HoloRegionError;
pub extern fn holo_region_result_clear(result: *HoloRegionResult) void;
pub extern fn holo_region_map_register_objects(map: *const HoloRegionMap, reg: *HoloObjRefRegistry, snapshot: [*:0]const u8, error_out: ?[*]u8, error_len: usize) HoloRegionError;
pub extern fn holo_region_error_name(error_code: HoloRegionError) [*:0]const u8;
pub extern fn holo_region_error_outcome(error_code: HoloRegionError) HoloObjRefOutcome;

// ---------------------------------------------------------------------------
// A04: composition.h
// ---------------------------------------------------------------------------
pub const HoloCompDepStatus = extern struct {
    dep_id: [65]u8,
    optional: c_int,
    available: c_int,
    err_code: HoloCompError,
    error_name: [40]u8,
    item_order: c_int,
};

pub const HoloCompOccurrence = extern struct {
    visit: usize,
    depth: c_int,
    kind: c_int,
    duplicate: c_int,
    cycle_back_edge: c_int,
    order: c_int,
    node_key: [512]u8,
    path: ?[*:0]u8,
    comp_id: [65]u8,
    repo: [65]u8,
    object: [129]u8,
    facet: [32]u8,
    version_kind: [24]u8,
    version_value: [200]u8,
    resolved_snapshot: [129]u8,
    resolved_generation: [128]u8,
    note: [1024]u8,
    source_status: [48]u8,
    has_pinned: c_int,
    pinned_sha256: [65]u8,
    pinned_matches: c_int,
    content_sha256: [65]u8,
    selected_sha256: [65]u8,
    selected: ?[*]u8,
    selected_len: usize,
    has_promoted_from: c_int,
    promoted_repo: [65]u8,
    promoted_object: [129]u8,
    promoted_facet: [32]u8,
    promoted_snapshot: [129]u8,
    promoted_sha256: [65]u8,
    outcome: HoloCompOutcome,
    err_code: HoloCompError,
    error_name: [40]u8,
    deps: ?[*]HoloCompDepStatus,
    dep_count: usize,
};

pub const HoloCompOutcome = c_int;

pub const HoloCompComposeResult = extern struct {
    outcome: HoloCompOutcome,
    err_code: HoloCompError,
    error_name: [40]u8,
    error_detail: [256]u8,
    composition: [65]u8,
    repo: [65]u8,
    snapshot: [129]u8,
    title: [256]u8,
    items: ?[*]HoloCompOccurrence,
    item_count: usize,
    missing_optional: ?[*]HoloCompDepStatus,
    missing_optional_count: usize,
    local_readable: c_int,
};

pub const HoloCompTraverseRequest = extern struct {
    start: ?[*:0]const u8,
    max_depth: c_longlong,
    has_max_nodes: c_int,
    max_nodes: c_longlong,
    page_nodes: c_longlong,
    page_bytes: c_longlong,
    cursor: ?[*:0]const u8,
};

pub const HoloCompTraverseResult = extern struct {
    outcome: HoloCompOutcome,
    err_code: HoloCompError,
    error_name: [40]u8,
    error_detail: [256]u8,
    complete: c_int,
    has_more: c_int,
    next_cursor: ?[*:0]u8,
    visits: c_longlong,
    max_depth: c_longlong,
    has_max_nodes: c_int,
    max_nodes: c_longlong,
    cycle_found: c_int,
    cycle_path: ?[*:0]u8,
    budget_kind: c_int,
    occurrences: ?[*]HoloCompOccurrence,
    occurrence_count: usize,
    duplicate_reaches: ?[*]?[*:0]u8,
    duplicate_reach_count: usize,
    missing_optional: ?[*]HoloCompDepStatus,
    missing_optional_count: usize,
};

pub const HoloCompStats = extern struct {
    compositions: usize,
    dependencies: usize,
    provenance_edges: usize,
    items: usize,
    ref_nodes: usize,
    comp_nodes: usize,
};

pub const HoloCompProvenanceEdgeView = extern struct {
    edge_id: [129]u8,
    kind: [32]u8,
    from_repo: [65]u8,
    from_object: [129]u8,
    from_facet: [32]u8,
    to_repo: [65]u8,
    to_object: [129]u8,
    to_facet: [32]u8,
    to_snapshot: [129]u8,
    to_sha256: [65]u8,
    operation_ref: [128]u8,
    cycle_edge: c_int,
    unknown_target: c_int,
};

pub const HoloCompProvenanceResult = extern struct {
    outcome: HoloCompOutcome,
    @"error": HoloCompError,
    error_name: [40]u8,
    error_detail: [256]u8,
    provenance_cycle: c_int,
    blocked: c_int,
    readable: c_int,
    cycle_path: ?[*:0]u8,
    cycle_edges: ?[*]?[*:0]u8,
    cycle_edge_count: usize,
    cycle_contains: ?[*]?[*:0]u8,
    cycle_contains_count: usize,
    unknown_targets: ?[*]?[*:0]u8,
    unknown_target_count: usize,
    edges: ?[*]HoloCompProvenanceEdgeView,
    edge_count: usize,
    visited: ?[*]?[*:0]u8,
    visited_count: usize,
};

pub extern fn holo_comp_open(dir: [*:0]const u8, create: c_int, out: *?*HoloCompositionStore, error_out: ?[*]u8, error_len: usize) HoloCompError;
pub extern fn holo_comp_close(store: ?*HoloCompositionStore) void;
pub extern fn holo_comp_put_composition(store: *HoloCompositionStore, comp_json: [*:0]const u8, error_out: ?[*]u8, error_len: usize) HoloCompError;
pub extern fn holo_comp_put_dependency(store: *HoloCompositionStore, dep_json: [*:0]const u8, error_out: ?[*]u8, error_len: usize) HoloCompError;
pub extern fn holo_comp_put_provenance_edge(store: *HoloCompositionStore, edge_json: [*:0]const u8, error_out: ?[*]u8, error_len: usize) HoloCompError;
pub extern fn holo_comp_stats(store: *const HoloCompositionStore, out: *HoloCompStats) HoloCompError;
pub extern fn holo_comp_provenance_trace(store: *const HoloCompositionStore, reg: ?*const HoloObjRefRegistry, start_ref_json: [*:0]const u8, result: *HoloCompProvenanceResult, error_out: ?[*]u8, error_len: usize) HoloCompError;
pub extern fn holo_comp_provenance_result_clear(result: *HoloCompProvenanceResult) void;
pub extern fn holo_comp_compose(store: *const HoloCompositionStore, reg: ?*const HoloObjRefRegistry, composition_id: [*:0]const u8, result: *HoloCompComposeResult, error_out: ?[*]u8, error_len: usize) HoloCompError;
pub extern fn holo_comp_compose_result_clear(result: *HoloCompComposeResult) void;
pub extern fn holo_comp_traverse_request_default(request: *HoloCompTraverseRequest) void;
pub extern fn holo_comp_traverse(store: *const HoloCompositionStore, reg: ?*const HoloObjRefRegistry, request: *const HoloCompTraverseRequest, result: *HoloCompTraverseResult, error_out: ?[*]u8, error_len: usize) HoloCompError;
pub extern fn holo_comp_traverse_result_clear(result: *HoloCompTraverseResult) void;
pub extern fn holo_comp_error_name(error_code: HoloCompError) [*:0]const u8;
pub extern fn holo_comp_error_outcome(error_code: HoloCompError) HoloCompOutcome;
pub extern fn holo_comp_outcome_name(outcome: HoloCompOutcome) [*:0]const u8;

// ---------------------------------------------------------------------------
// core.c: runtime plugin registry (single explicit call path)
// ---------------------------------------------------------------------------
pub extern fn holo_registry_new() ?*anyopaque;
pub extern fn holo_registry_free(registry: ?*anyopaque) void;
pub extern fn holo_registry_add(registry: ?*anyopaque, path: [*:0]const u8, error_out: [*]u8, error_len: usize) c_int;
pub extern fn holo_registry_count(registry: ?*anyopaque) c_int;
pub extern fn holo_registry_probe(registry: ?*anyopaque, index: c_int, error_out: [*]u8, error_len: usize) c_int;
pub extern fn holo_registry_call_checked(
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
pub extern fn holo_registry_free_response(response: ?[*]u8) void;
pub extern fn holo_registry_plugin_id(registry: ?*anyopaque, index: c_int) ?[*:0]const u8;
pub extern fn holo_registry_plugin_kind(registry: ?*anyopaque, index: c_int) ?[*:0]const u8;
pub extern fn holo_registry_describe(registry: ?*anyopaque, index: c_int) ?[*:0]const u8;

// ---------------------------------------------------------------------------
// components-base io/sha256 helpers and C runtime stdio
// ---------------------------------------------------------------------------
pub extern fn holo_fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
pub extern fn fseek(stream: ?*anyopaque, offset: c_long, whence: c_int) c_int;
pub extern fn ftell(stream: ?*anyopaque) c_long;
pub extern fn fread(ptr: [*]u8, size: usize, count: usize, stream: ?*anyopaque) usize;
pub extern fn fwrite(ptr: [*]const u8, size: usize, count: usize, stream: ?*anyopaque) usize;
pub extern fn fclose(stream: ?*anyopaque) c_int;
pub extern fn holo_remove(path: [*:0]const u8) c_int;
pub extern fn holo_path_state(path: [*:0]const u8) c_int;
pub extern fn holo_file_replace_atomic(from: [*:0]const u8, to: [*:0]const u8, error_out: ?[*]u8, error_len: usize) c_int;
pub extern fn holo_sha256_hex(data: [*]const u8, len: usize, out_hex: [*]u8) void;

pub const SEEK_SET: c_int = 0;
pub const SEEK_END: c_int = 2;
