# holotheca-cli

Thin Zig shell over `holotheca-core`. It links core/platform/components but
**never** links plugins: plugins are loaded at runtime through the C ABI.

This file is the user guide for the reference CLI. It documents what the
current build actually does; the contract itself lives in `holotheca-spec`.

## Build

```
holotheca-dev/scripts/build.ps1
```

Builds all repos and assembles `.work/build/holotheca.exe` plus the plugin
DLLs and `plugins.lock`. Zig 0.17.1.

## Units and plugins

A *unit* is data (manifest + payload). A *plugin* is a DLL implementing the C
ABI. The unit names its driver; the driver must be loaded before the unit can
be bound.

```
holotheca unit     <unit-root> <plugin.dll>...|<plugins.lock>
holotheca health   <unit-root> <plugin.dll>...|<plugins.lock>
holotheca level    <unit-root> [plugin.dll|plugins.lock]...
holotheca verify   <unit-root>
holotheca switch   <unit-root> <generation>
holotheca pack     <unit-root> <out.holo> [--zip64]
holotheca unpack   <file.holo> <dest-dir>
```

`unpack` refuses an archive with no valid `<file>.holo.sig` when a public key is
configured (`--public-key`), and it checks the signature **before** extracting:

```
unpack refused: unit.holo has no valid .sig for the configured public key
```

`--allow-unsigned` opts out explicitly; without a configured key the archive is
unpacked as before and nothing is claimed to be verified.

`unit` reports the binding:

```json
{"unit":"unit-demo","driver":"driver-paged","generation":null}
```

`level` reports the conformance level actually verified (never a promise):

```json
{"level":3,"has_checksums":false,"checksums":0,"driver_loaded":true}
```

`verify` checks manifest + payload + declared checksums:

```json
{"verified":true,"checksums":0}
```

`unpack` refuses a destination that already exists, and refuses archives that
contain entries outside `manifest.json`, the payload, and `checksums` keys.

## Plugins and manifests

```
holotheca plugins  <plugin.dll>...
holotheca inspect  <plugin.dll>
holotheca validate <plugin|unit> <manifest.json>
holotheca lock     <plugins.lock>
```

`plugins` prints the loaded set to stdout:

```json
{"loaded":2,"plugins":[{"id":"driver-paged","kind":"driver"},{"id":"query-text","kind":"operator"}]}
```

`inspect` prints the full manifest a plugin reports:

```json
{"id":"driver-paged","kind":"driver","version":"0.1.0","abi":2,
"capabilities":["object_lookup.v1","text_search.v1"],
"query_ops":["get_page","probe"]}
```

`lock` loads every entry and reports how many succeeded:

```json
{"loaded":2,"ids":["driver-paged","query-text"]}
```

Lock `path` values are resolved **relative to the lock file**, not the current
directory, and every `sha256` is checked before the DLL is loaded.

## Queries

```
holotheca query <plugin.dll> <unit-root> <json-request> [--require <capability>]
```

`get_page`:

```json
{"op":"get_page","page":1,"text":"第一页：考古报告试读。"}
```

`filter` counts occurrences of `needle` in the supplied `text`:

```bash
# POSIX shells pass the JSON as one argument
$ holotheca query text.dll unit-demo '{"op":"filter","needle":"abc","text":"abcabc"}'
{"op":"filter","count":2}
```

On Windows PowerShell 5.1, embedded double quotes in native arguments are
mangled by the shell. Write the request to a file and pass `@path` instead:

```
holotheca query text.dll unit-demo @request.json
```

The trust anchor can also come from a `publishers.json` file (see
`holotheca-spec/docs/publishers-v1.md`): `--publishers publishers.json`.
v0.x requires exactly one publisher; more is an error, not a first-match.

`holotheca lock` reports whether a trust anchor was in effect:
`{"loaded":2,"signed":true,"ids":[...]}`. `signed` is about the loader, not the files:
it is `true` only when a public key was configured and every signature verified.

`@file` reads up to 1 MiB; a missing file is reported as
`cannot read request file <path>`.

`--require` gates the call on the plugin's **effective** capability set
(`(declared ∩ observed) − absent`). A declared but unobserved capability is refused:

```
$ holotheca query paged.dll unit-demo '{"op":"get_page","page":1}' --require text_search.v1
query failed (3): capability "text_search.v1" is not effective
```

`health` reports the whole chain — declared, observed, absent, effective — and
never claims more than it probed:

```json
{"trust":"unsigned","healthy":true,"unit":{"id":"unit-demo","driver":"driver-paged","status":"bound"},
 "plugins":[{"id":"driver-paged",
             "declared":["object_lookup.v1","text_search.v1"],
             "observed":["object_lookup.v1"],
             "absent":[],
             "effective":["object_lookup.v1"]}]}
```

`absent` has two shapes on purpose:

- `[]` — the plugin was asked and answered "nothing declared is unavailable
  here" (a verified statement);
- `"unknown"` — the plugin does not implement `absent` (ADR-0014), so the
  absence of entries is **not** evidence of absence.

An empty array and `"unknown"` mean different things; do not treat them alike.

## Capabilities

```
holotheca probe  <unit-root> <plugin.dll>...|<plugins.lock>
holotheca select <unit-root> <plugin.dll>...|<plugins.lock> --cap <capability>
```

`probe` asks each plugin what it can actually do on this unit (the result is
parsed, not trusted blindly):

```json
{"unit":"unit-demo","plugins":[
  {"id":"driver-paged","observed":["object_lookup.v1"]},
  {"id":"query-text","observed":["text_search.v1"]}]}
```

`select` picks the first plugin whose effective set contains the capability —
a plugin that only *declares* it does not win:

```json
{"capability":"text_search.v1","plugin":"query-text","index":1}
```

## Assertions (experimental, ADR-0013)

```
holotheca assert <unit-root> <plugin.dll>...|<plugins.lock>
```

Executes `assertions` from the unit manifest and reports each result:

```json
{"unit":"unit-demo","assertions":[
  {"index":0,"ok":true,"detail":"text starts with the prefix"},
  {"index":1,"ok":true,"detail":"text contains the substring"},
  {"index":2,"ok":true,"detail":"failed as expected"}],
 "declared":3,"failed":0,"ok":true}
```

An empty or missing `assertions` array prints
`"note":"no assertions declared; L4 is not claimed"` — it does **not** mean L4
passed. `level` still stops at L3.

## Object commands (A05)

`holotheca object <subcommand> ...` is the A05 object-command surface. It is a
thin consumer of the pinned component C APIs (`object_refs.h`, `region_map.h`,
`composition.h`, core plugin registry); it does not modify any upstream
component and does not define a new A02/A04 storage format. Derivation records
use the K1 product format `holo.derivation.v1` and source edges use A04's
`derived_from` provenance edges.

- **A03 region images**: `locate` opens a `holo.region-table.v1` table (file
  mode or through an A02 registry), maps a search hit
  (`page`/`line-offset`/`match-offset`/`match-len`, optional `--needle` or
  `--needle-hex`) to a block-precision region and, for `--want region-image` /
  `--want page-image`, returns the RGB888 bytes and digests. The response always
  reports `outcome`/`error`/`reason`, both `region_image_state` and
  `page_image_state` (with `*_error` and `*_reason`), and
  `has_character_boxes:false`; finer tiers (`line`/`word`/`char`) and tables
  that claim them are rejected. `map-register` registers a table's page and
  region objects into an A02 registry through A03's
  `holo_region_map_register_objects` (registration uses the online import view).
  `repo_kind` is read from the table JSON as data (a pretty-printed, reordered
  or otherwise non-compact table still classifies an external repo correctly);
  an external repo defaults to `offline`, so its objects are unavailable (23
  `EXTERNAL_REPO_OFFLINE`) until mounted or explicitly overridden. `--repo-kind
  local|external` is an explicit semantic override (`--repo-status` overrides
  the default status). The table is not registered as a single transaction
  (A03 is atomic per object), so an interrupted `map-register` can leave some
  objects; no A05 write relies on it.
- **A04 compositions**: `comp-init`, `dep-put`, `comp-put`, `compose`,
  `traverse` create a composition store and evaluate it against an A02
  registry: ordered items, notes, duplicate reaches, read dependencies, missing
  optional reads, offline items, cycles, budgets, and paged traversal.
  `compose`/`traverse` additionally check every `enhanced-image` occurrence
  they resolve against the same store: an incomplete derivation record/edge
  state rejects the command with 60 instead of reporting the object as
  readable.
- **One K1 section 8 registration path (`holo.derivation.v1`)**: `import-image`
  takes bytes from a user-supplied RGB888 file; `call-plugin` loads one plugin
  DLL, probes it, and invokes one op once through `holo_registry_probe` +
  `holo_registry_call_checked`. Both validate the same input version and then
  run the same registration code:
  - *Input verification*: `--src-table` and `--src-unit-root` are loaded by A03
    and `holo_region_locate` validates the hit: `--src-page`,
    `--src-line-offset` (a pages.tsv row head), `--src-match-offset`,
    `--src-match-len` (inside the row's text column, on UTF-8 boundaries) and
    the optional exact `--src-needle`/`--src-needle-hex`.
    `--src-table-sha256` must equal the actual loaded table bytes;
    `--src-text-sha256` must equal the A02 region text digest (which must agree
    with A03's table digest); `--src-crop` bytes must be the registered
    `region-image` content of the same pinned snapshot and its digest;
    `--width`/`--height` must equal the mapped region rect. The three
    `--src-*` offsets are required and never defaulted. `--src-repo`,
    `--src-snapshot`, `--src-unit`, `--src-generation` default to the fixture
    world (`repo-src`, `snap-0003`, `unit-docs`, `gen-0003`) and are
    cross-checked against A02/A03. A failure is rejected before any mutation.
  - *Record and object*: one A02 object `der-NNNN` (kind `operation`) with an
    `enhanced-image` facet (default) and a `note` facet holding the canonical
    `holo.derivation.v1` record: `format`, `id`, `output{object,facet,
    content_sha256,width,height}`, `inputs[{ref,content_sha256}]` (three pinned
    snapshot references: the `region-image` crop, the `ocr-text` region text,
    and the matched bytes selected through a `utf8-bytes` selector
    `[match_offset, match_offset+match_len)`), `operation{kind, name, model,
    params}`, `actor`, `recorded_at`, `provenance_edge`, `provenance_edges` and
    `registration_path`. `operation.kind` is `external_import` or
    `plugin_single_call`; `operation.name` defaults to `external-import` /
    the plugin op name (`--operation-name` overrides); `operation.model` is
    `--model-name[@--model-version]` or explicit `null` (there is no
    fixture-specific default model); `operation.params` is the original params
    object: the caller's `--params` JSON verbatim under `caller_params`, plus
    the verified source hit, the imported-file digest or the plugin identity /
    capability / op / args layout and digests. `--params` accepts a JSON object
    inline or a path to a JSON file (portable through PowerShell 5.1).
    `--actor` sets `actor` (`--recorded-by` is accepted as an alias);
    `--recorded-at` is `unspecified` when not given.
  - *Source edges*: one A04 `derived_from` provenance edge per input
    (`from` = output object + `enhanced-image`, `to` = the pinned input ref,
    `operation_ref` = derivation id, `recorded_at`/`recorded_by`); edge ids are
    deterministic `prov-<derivation id>-<n>`. `--comp-store` is required.
  - *Atomicity*: one `holo_objref_register_object` call commits the object, both
    facets and both blobs; then `holo_comp_put_provenance_edge` appends the
    edges. On any in-process failure the CLI restores the exact
    pre-registration bytes of `registry.json`, `blobs.chunk` and
    `compositions.json` (only files that actually changed) and returns
    non-zero; a failed registration leaves no object, record, edge or orphan
    blob. **Cross-store crash window (disclosed):** A02 and A04 are separate
    stores and A02 has no two-store transaction, so a process crash between
    the A02 commit and the A04 edge writes can leave a record without its edges
    (and an interrupted rollback can leave the reverse). Readers detect that
    state and return `INCOMPLETE_DERIVATION_RECORD` (60); no open/read ever
    auto-repairs or writes. Cross-store crash atomicity is not claimed.
  - *Id namespace and ledger*: derivation ids and output objects share the
    `der-NNNN` namespace. Auto allocation takes the first free id; a half-state
    or a plain note occupying an id does not block the next registration. Only
    objects whose note is a complete, verified `holo.derivation.v1` record
    (record fields + output bytes/digest/dimensions + resolvable inputs +
    matching edges) count in `ops`/`stats`. `--derivation-id der-NNNN` requests
    an explicit id: the same id with the same output digest is idempotent
    (nothing is written; the existing record and edges are preserved and
    reported), the same id with a different output digest is rejected 61
    `DERIVATION_CONFLICT`, and an existing object at that id that is incomplete
    is reported 60/62/63.
  - *K1 codes*: 60 `INCOMPLETE_DERIVATION_RECORD` (missing/truncated/malformed
    record, unknown record field, output object/bytes/digest/dimension
    mismatch, unresolvable input, missing/extra/mismatched source edge), 61
    `DERIVATION_CONFLICT`, 62 `AUTO_TRIGGER_FORBIDDEN`, 63
    `ORCHESTRATION_FORBIDDEN` (forbidden fields anywhere in a record), 64
    `PLUGIN_NOT_INSTALLED` (an explicit `call-plugin` whose DLL cannot be
    loaded; reading existing results never needs the plugin). Source-validation
    failures are reported as CLI-level `SOURCE_INPUT_INVALID` with the A02/A03
    cause in `error_detail`; a non-installed plugin is 64.
- **Read-only provenance and completeness checks**:
  - `show` of any `enhanced-image` object requires `--comp-store` and a
    complete record/edge state; otherwise it returns 60 and writes neither
    bytes nor `--out`. `show --facet note` returns the record bytes as text and
    as a parsed `record` field when they are valid JSON.
  - `provenance` (with `--comp-store`) returns the record, inputs, source
    edges, blob counts and an A04 `provenance_trace`
    (`readable`/`blocked`/`provenance_cycle`/edges). A plain note is the
    CLI-level `NOT_OPERATION_RECORD` (error 0, outcome rejected, valid JSON,
    non-zero exit); an enhanced-image object without a complete record is 60.
  - `ops` (with `--comp-store`) lists only complete derivations, counts by
    kind, reports `problems` (incomplete/forbidden/conflicting objects) and
    `skipped` (plain notes or non-enhanced objects in the `der-` namespace),
    and exits non-zero while `problems` is non-empty. `by_output` maps each
    output digest to every derivation id that produced it (K1 section 8.3
    reverse lookup; shared content keeps one blob but all records/edges stay
    visible). `next_derivation` is the first free id.
  - `stats` takes optional `--comp-store`: `operations` counts only complete
    records and reports `incomplete`, `complete`, `edges_verified` and `next`
    explicitly; without a store it cannot claim completeness. `comp_store`
    reports A04 composition/dependency/edge counts.
  - Reads never write, never load a plugin and never increment a count.
- **Limits / fail-safe**: the CLI snapshots `registry.json`, `blobs.chunk` and
  `compositions.json` before a registration to roll back in-process failures;
  each snapshot is capped at 64 MiB. A registry whose `blobs.chunk` (or a
  composition manifest) exceeds 64 MiB is rejected before any write (non-zero,
  fail-safe) rather than registered without a rollback path. No concurrent
  writer is coordinated: an external writer committing during a registration
  could be overwritten by a rollback; A05 does not claim multi-writer safety.
- **Cursor handling**: A04's `HCUR3` cursor is treated as untrusted input. The
  CLI only continues a cursor that is the exact cursor its `--session` file
  issued for the previous page; a valid cursor replayed from another session or
  a later page is detected as a session mismatch and the traversal restarts
  from the head. A `CURSOR_INVALID` from A04 (tampered cursor, wrong key,
  changed store, keyless store) also restarts from the head; if the restarted
  call cannot paginate (for example a keyless store) the command fails with
  `CURSOR_INVALID` instead of omitting items. Pagination requires `--session`.
  The session file is a local sidecar under the caller's control: a local key
  holder who can also edit the session file is outside this protection (A04's
  threat model trusts the store key holder).
- **No automatic triggers**: no command starts a plugin, pipeline or content
  production on open/read/reopen. A plugin runs only in an explicit
  `call-plugin` (after input validation); `show`/`provenance`/`ops`/`stats`/
  `locate`/`compose`/`traverse` work with the plugin DLL removed. A plugin call
  is one `probe` + one op; reads and failed input validation never call it.
- **Test-only half-state helper**: `register-file --note-file <path>` attaches
  an extra `note` facet verbatim (not validated at registration). It exists so
  the conformance suite and reviewers can construct the half-states and forged
  records that `show`/`provenance`/`ops`/`compose` must reject; it is not a
  product production path.

Copyable example (from the workspace root; the fixture tree is the G01
synthetic sample plus its derived region tables):

```powershell
$cli = '.\.work\build\holotheca.exe'
$fx  = 'repos\holotheca-conformance\tests\fixtures\object-actions'
$gen = "$fx\g01\local\repo-src\units\unit-docs-page-preserving\gen-0003"
& $cli object locate --table "$fx\tables\page-preserving.json" --unit-root $gen `
    --unit unit-docs --generation gen-0003 --page 7 --line-offset 520 `
    --match-offset 561 --match-len 6 --needle-hex e79686e59f9f `
    --want region-image --crop-out crop.rgb
```

The full subcommand list is printed by `holotheca object help`. Behavioural
coverage (A03 states, A04 composition/pagination/cycles/deep chains, the two
production paths, derivation records/edges/60/61/62/63/64, failure atomicity,
plugin uninstall and call-count stability) lives in
`repos/holotheca-conformance/tests/object-actions.ps1`.

## Common errors

Messages are printed verbatim by the current build; each one names the thing that
failed rather than a generic code.

| Message | Meaning | Next step |
|---|---|---|
| `no-such.dll: ... (error 126)` (OS text) | the loader could not open the file | check the path; DLLs must match the host bitness |
| `unit X requires driver Y, which is not loaded` | the unit's driver is not among the loaded plugins | pass the driver DLL / lock that contains it |
| `payload "..." is missing or unreadable` | payload path is absent, a directory, or locked | fix the manifest path or restore the file |
| `unit is not generational: no CURRENT file` | `switch` on a flat unit | only generational units can switch |
| `destination already exists; unpack into a new directory` | `unpack` refuses to merge into an existing dir | pick a fresh path |
| `checksum mismatch for <file>` | declared sha256 does not match the file | rebuild the unit or fix `checksums` |
| `plugins.lock[N]: sha256 must be 64 lowercase hex chars` | malformed lock entry | regenerate with `write-lock` |
| `op is not declared by the plugin` | the op is not in the plugin's `query_ops` | add the op to the manifest, or call the right plugin |
| `capability "X" is not effective` | declared but not observed on this unit | run `probe`; check the plugin can serve it here |
| `capability "X" is not observed yet` | no successful probe | call `probe` (or `health`) first |
| `no plugin can serve capability "X"` | `select` found nothing effective | add a plugin that really serves it |
| `query: request is not valid JSON` | CLI argument mangled by the shell | quote the JSON; see the PowerShell note above |
| `expected count 2, got 3` (assert detail) | a unit assertion failed | inspect the unit's data or the assertion |

## Output and exit codes

- JSON results go to **stdout**; diagnostics (`unit ... bound`, `loaded N plugins`)
  go to **stderr**.
- Exit code `0` means success, non-zero means failure. There is no finer code
  contract yet (except the WP02 `volume` commands below).

## Volume sets (WP02)

`holotheca volume ...` creates and maintains content-addressed volume sets
(`volume-set.json` + `volumes/vol-NNNN.json` + `volumes/vol-NNNN.part-NNNN.chunk`
+ `index/text-index.gNNNN.json`). Object identity and references are the
SHA-256 of the logical bytes, never a volume number, so repacking or changing
capacity keeps identity and references stable. The format is specified in
`holotheca-spec/docs/volume-set-v1.md`.

```
holotheca volume pack    <set-dir> <spec.json> [--set-id id] [--strategy capacity|purpose|object-set]
                          [--capacity bytes] [--block-limit bytes] [--codec 0|1] [--space-budget bytes] [--kill-at stage]
holotheca volume append  <set-dir> <spec.json> [same overrides]
holotheca volume status  <set-dir>
holotheca volume verify  <set-dir> [--deep]
holotheca volume read    <set-dir> <object-id-or-name> [--out file] [--check-deps]
holotheca volume search  <set-dir> <needle>
holotheca volume repack  <set-dir> [--strategy ...] [--capacity ...] [--block-limit ...] [--codec 0|1]
                          [--space-budget bytes] [--kill-at lock|after-volume-1|after-volumes|before-swap|after-swap]
holotheca volume reclaim <set-dir>
holotheca volume help
```

`spec.json` for `pack`/`append`:

```json
{"set_id":"demo","strategy":"purpose","capacity":4096,"block_limit":256,"codec":0,
 "objects":[{"name":"texts/a.txt","purpose":"text","kind":"text","file":"a.txt"},
            {"name":"notes/n.txt","purpose":"notes","kind":"collation","text":"inline",
             "deps":["<64-hex content id>"]}]}
```

`file` is relative to the spec file's directory; `text` is inline UTF-8. `deps`
are content ids; a dependency in an offline volume refuses the append.
`--codec 0` (the default) keeps old readers able to verify/cat codec 0 volumes;
`--codec 1` writes zstd frames. `volume read --check-deps` also requires the
transitive dependency closure to be available. `repack` keeps the old
generation in `retired[]` and on disk until an explicit `reclaim`; `reclaim`
removes the retired volumes, every unreferenced staged file under `volumes/`
(enumerated from the directory, not from `next_volume`), unreferenced index
snapshots (only names matching `text-index.g<at least 4 digits>.json` that are
not the pinned `index.path`; the pinned snapshot and non-matching files such as
`keepme.txt` or `text-index.g001.json` are kept) and a stale
`volume-set.json.tmp`. `reclaim` does **not** change the
catalog `generation` or the pinned index, so the index generation keeps
matching the catalog. `kind` `text`/`collation` objects must be valid UTF-8;
a non-UTF-8 text object is refused at plan/pack/append/repack time with exit 11
(`EINVAL`), while binary kinds are unrestricted. Names merged by an alias
append live only in the catalog (`objects[].names`); immutable older volume
manifests are not rewritten and only list the names they were written with.

Volume exit codes: `0` success; `2` usage; otherwise `10 + HOLO_VOLUME_*`
(`12` not found, `14` offline, `15` corrupt, `16` untrusted, `17` incomplete
search coverage, `18` locked, `19` no space, `20` oversize, `22` read-only /
conflict). `status` returns 0 for `ok`/`empty`/`offline` (the JSON `status`
field carries the classification) and non-zero for `corrupt`/`untrusted`/
not-found. A missing catalog is exit 12 with no JSON stdout; a valid empty set
is exit 0 with `"status":"empty"` and is distinct from an error.

`--kill-at` is a test hook: the process terminates abruptly with exit code 86
at the named stage (used by `holotheca-conformance/tests/volume-repack.ps1`).
`--space-budget` refuses a repack/append before writing anything when the
estimated size exceeds the budget.

## License

Apache-2.0.


## WP03: history and shared pool commands

`holotheca history ...` and `holotheca pool ...` are thin forwards to the C
dispatchers in `holo/history.h` / `holo/pool.h` (same implementation the C
tests use). Exit codes: 0 ok, 2 usage, otherwise `10 + code` (22 not found,
23 invalid, 24 offline, 25 corrupt, 26 uncertain, 28 locked, 32 conflict,
33 trimmed, 34 unavailable). Run `holotheca history help` / `holotheca pool help`.

```
holotheca history init <repo> [--mode full|light|none] [--light-keep N] [--light-partial N] [--repo-id ID]
holotheca history commit <repo> <source-dir> --message MSG [--pool POOL] [--share a,b] [--kill-at after_pool_ref]
holotheca history log|status <repo>        history show|verify <repo> [<commit>] [--deep]
holotheca history read <repo> <path> [--commit <id>]
holotheca history restore|rollback <repo> <commit>   history retain|unretain <repo> <commit>
holotheca history policy <repo> [--mode ...] [--light-keep N] [--light-partial N] [--confirm]
holotheca history gc <repo> [--confirm]
holotheca history hold <repo> [<commit>] [--seconds N] [--read <path>]
holotheca pool init|status <pool>
holotheca pool reclaim <pool> [--confirm] [--pause-ms N]
```

Preview without `--confirm` is read-only and is not a deletion authorization;
`--confirm` always takes the writer lock(s) and re-evaluates/deep-verifies.
`--out FILE` is implemented for `history read` (raw bytes to the file). Path
arguments are compared after normalising slash spelling. In `none` mode
`history rollback` exits 32 and old commits exit 22. Enumeration caps
(>128 commits/>256 retain markers or leases/>512 source dir entries/closure
>4096/refs >128/members >32/blobs >512) fail or refuse with zero deletion when
unsafe; see the spec docs. Stale differing-tree refs after a kill require manual
repair (conservative `pool_ref_mismatch`, no auto-repair).
See `holotheca-spec/docs/history-v1.md`, `shared-pool-v1.md` and ADR-0019/0020.


## WP04: current-snapshot release (D19)

`holotheca release ...` exports the pinned current snapshot of a history
repository (full / light / none modes) as a fresh self-contained volume set
plus `release.json`. It never trims or re-policies the source repository, and
never overwrites an existing release directory (choose a new path).

```
holotheca release plan <repo> [--edition standalone|reference]
holotheca release export <repo> <new-dest> --edition standalone|reference --name NAME --version VER
       [--strategy capacity|purpose|object-set] [--capacity N] [--block-limit N]
       [--codec 0|1] [--space-budget N] [--pause-ms N --ready-file FILE]
holotheca release verify <release-dir> [--deep]
holotheca release read <release-dir> <path-or-blob> [--out FILE]
holotheca release search <release-dir> <needle>
```

`standalone` copies every pinned entry (including shared-pool blobs read via the
history reader); any missing entry refuses export with exit 17 and publishes
nothing. `reference` copies only repository-local entries and keeps pool entries
as explicit external references; it reports `complete:false`/`standalone:false`
whenever anything is not included, and read/search name the missing pins.
Exit codes: 0 ok; 2 usage; otherwise `10 + code` (11 invalid, 12 not found,
13 format, 14 offline, 15 corrupt, 16 untrusted, 17 incomplete, 18 locked,
19 no space, 20 oversize, 21 conflict, 22 readonly, 23 exists, 24 io).
Export is staged in `<dest>.staging-<pid>` and published by one directory
rename only after a deep self-verification; the release manifest always carries
the warning that history embedded inside user files cannot be removed by a
repository export. See `holotheca-spec/docs/release-v1.md` and
`schema/release-v1.json`.
