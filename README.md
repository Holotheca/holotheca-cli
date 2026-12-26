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


## Native read-only SQL on single files, CSV and ZIM

`holotheca sql` detects a regular file path and runs the read-only `holo-query`
engine directly against it (directories keep the existing Store SQL path and
its `--units` / `--backend` options):

The directory Store SQL path also supports grouped node/edge counts such as
`SELECT type, COUNT(*) FROM nodes GROUP BY type`, and `ORDER BY` on the grouped
column or `COUNT(*)` in ASC/DESC order (`SELECT type, COUNT(*) FROM nodes GROUP
BY type ORDER BY COUNT(*) DESC`), with `LIMIT`/`OFFSET`.  The projected
non-aggregate column must match the `GROUP BY` column.  Grouped queries also
support `HAVING COUNT(*) <op> N` (or `COUNT(column)`) for `>`, `>=`, `<`, `<=`, `=`, and `!=`
(or `<>`), plus `HAVING COUNT(*) BETWEEN N AND M` (inclusive) and
`NOT BETWEEN N AND M`;
`HAVING COUNT(*)` also works on a plain `SELECT COUNT(*) FROM nodes`
aggregate.  Other aggregates and arbitrary expressions remain unsupported on
this legacy path.

```powershell
holotheca sql data/bundles/shenbao.holobundle "SELECT COUNT(*) FROM articles"
holotheca sql data/bundles/shenbao.holobundle --lines "SELECT article_id, year FROM articles LIMIT 10 OFFSET 20"
holotheca sql data/bundles/shenbao.holobundle "SELECT year, COUNT(*) AS total FROM articles GROUP BY year ORDER BY year"
holotheca sql data/bundles/shenbao.holobundle "SELECT a.year, COUNT(*) AS total FROM articles a JOIN issues b ON a.issue_id = b.issue_id GROUP BY a.year ORDER BY a.year"
holotheca sql data/bundles/shenbao.holobundle "EXPLAIN SELECT article_id FROM articles WHERE article_id = 'sb-4902497-p001-a001'"
holotheca sql data/tables/recipes/recipes.csv "SELECT 菜名, 时代 FROM recipes LIMIT 5"
```

Unified SQL JSON output is streamed.  If a row fails to evaluate before
anything was emitted, stdout stays empty; if earlier rows were already
streamed, the CLI closes them as a valid JSON array before exiting non-zero
(the array is incomplete and stderr reports the error).  `--lines` output may
similarly retain lines emitted before an error.  If writing stdout itself fails
(for example the consumer closes the pipe early), SQL execution stops and
releases its cursor, prints `sql: output write failed` on stderr, and exits
non-zero; a partial pipe or file never reports success.  `--abort-after N` stops after
N rows with a non-zero status and applies to unified-query sources (single
files or a Store selected with `--store-unified`) as well as legacy Store SQL.
Normal JSON output closes the array around the rows emitted before the stop,
including legacy Store SQL; `--lines` flushes completed lines.  EXPLAIN counts
as one row, and legacy `--lines EXPLAIN` prints the plan object.  `N = 0`
emits no rows (an empty JSON array in normal mode and no JSONL lines with
`--lines`).

The prototype supports `WHERE` (comparisons, three-valued AND/OR/NOT, BETWEEN,
IN, LIKE, IS NULL), scalar expressions/functions, COUNT/SUM/AVG/MIN/MAX with
GROUP BY/HAVING, DISTINCT, ORDER BY (ASC/DESC, NULLS FIRST/LAST), LIMIT/OFFSET,
one INNER equi hash JOIN, optional attached files (`--attach alias=path`), and
EXPLAIN showing the real path (`catalog_row_count`, `hidx1`, `htxt1`,
`full_scan`, `hash_join`).  A hash JOIN build or probe side (first pair and
later-table build) with a single-table primary-key equality/`IN` list or full-text
`MATCH`/`PHRASE`/`NEAR` filter uses native HIDX1/HTXT1 candidate rows when
available (EXPLAIN appends the index kind and candidate count); otherwise it
scans with residual filters.  `MATCH(col,'q')`, `PHRASE(col,'q')` and
`NEAR(col,'q',k)` use the native `htxt1` token index when usable with an exact
scan fallback; `CONTAINS(col,'text')` and `LIKE` are literal scans.
Searched `CASE WHEN ... THEN ... [ELSE ...] END`, simple
`CASE operand WHEN ... THEN ... [ELSE ...] END`, `IIF`/`IF`,
`NULLIF`, and `CAST(expr AS INTEGER|TEXT|REAL|NUMERIC|BLOB)` are supported in
expressions (lazy branch evaluation for CASE/IIF).
SQL blob literals use `X'hex'` (even number of hexadecimal digits), e.g.
`HEX(X'41E4B8AD')`.
String/math helpers include `LOWER`/`UPPER` (ASCII case conversion),
`REPLACE`, `INSTR`, `CEIL`/`CEILING`, `FLOOR`, `SQRT` and `POWER`/`POW`.
`LEN(x)` is an alias of `LENGTH(x)`.
`REPLICATE(str, n)` is an alias of `REPEAT(str, n)`.
`ASCII(str)` is an alias of `UNICODE(str)` (first UTF-8 code point).
`CHARINDEX(needle, haystack)` is the swapped-argument alias of `INSTR`.
`MOD`, `CBRT`, `SIGN`, `EXP`, `LN`, `LOG2` and `LOG`/`LOG10` are also available.
`PI()` and `E()` return mathematical constants as REAL values.
`RANDOM()` returns a pseudo-random signed 64-bit INTEGER (not cryptographic).
`ISNULL(x)` and `NOTNULL(x)` return 1/0 for null / non-null input.
`NVL(x, y)` returns y when x is NULL, otherwise x.
`NVL2(x, a, b)` returns a when x is non-NULL, otherwise b.
`SQUARE(x)` returns x*x as REAL.
`LIKELY(x)`, `UNLIKELY(x)` and `LIKELIHOOD(x,p)` are planner-hint
compatibility functions returning x unchanged.
Aggregates include `COUNT`, `SUM`, `TOTAL` (0.0 for no rows), `AVG`, `MIN`, `MAX` and
`GROUP_CONCAT(expr[, sep])` (comma-separated by default, NULL inputs skipped;
`DISTINCT` supported) and `JSON_GROUP_ARRAY(expr)` (compact JSON array text of
input values in input order; NULL inputs become JSON null, `[]` when there are
no rows; `DISTINCT` supported) and `JSON_GROUP_OBJECT(key, value)` (compact JSON object
text in input order; NULL keys skipped, NULL values become JSON null, `{}` when
empty; `DISTINCT` rejected).
`SIN`, `COS`, `TAN`, `COT`, `SEC`, `CSC`, `SINH`, `COSH`, `TANH`, `ASINH`,
`ACOSH`, `ATANH`, `ASIN`, `ACOS`, `ATAN`, `ATAN2(y,x)`, `HYPOT(x,y)`, `DEGREES` and `RADIANS` provide
trigonometric, hyperbolic and angle conversion helpers.
`TYPEOF(x)` reports the runtime value type (`null`, `integer`, `real`, `text`,
`blob`).
`TRUNC(x, digits)` / `TRUNCATE(x, digits)` truncate toward zero, with negative
digits truncating left of the decimal point.
`UNICODE(str)` returns the first UTF-8 code point and `CHAR(codepoint, ...)`
encodes one or more Unicode code points back to text (invalid/surrogate code
points or any NULL argument return NULL).
`QUOTE(x)` returns an SQL-literal representation (`NULL`, numeric text,
single-quoted text with doubled quotes, or `X'hex'` for blobs).
`PRINTF(format, ...)` / `FORMAT(format, ...)` format text using
`%s`/`%z`/`%w`/`%q`/`%Q`/`%d`/`%i`/`%u`/`%r`/`%f`/`%e`/`%E`/`%g`/`%G`/`%x`/`%X`/`%p`/`%o`/`%c`/`%n`/`%%`
with `-`/`+`/space/`0`/`#` flags, numeric and `*` dynamic width/precision,
comma thousands grouping (`%,d`, `%,u`, `%,f`) and SQLite's `!` flag for
UTF-8 character-based string width/precision.  `%q` doubles single quotes;
`%Q` doubles and wraps text as an SQL string literal; `%w` doubles double
quotes.  `%#q` additionally emits `\u00xx` for C0 control bytes (1..31) and
doubles backslashes; `%#Q` uses that escaping with a `unistr('...')` wrapper
when a control byte is present.  NULL yields `(NULL)` for `%q`/`%w`, `NULL` for `%Q`, and empty for
`%s`/`%z`.  String conversions honor width, `-` left alignment and precision
(bytes by default; characters with `!`; zero-padding flags are ignored for
strings); `%c` writes the first UTF-8 character of the value's text form
(NULL or empty text yields one NUL byte), ignores string numeric flags, measures
width in characters, and precision greater than one repeats that character.
`%z` is SQLite's string conversion, not a `size_t` length modifier:
`printf('%zu', 42)` renders the argument followed by literal `u` (`42u`).
`%p` is uppercase hexadecimal (`%#p` adds the `0x` prefix, with zero-padding
width applied to the digits as in SQLite); `%r` renders the integer with its
English ordinal suffix (`1st`, `2nd`, `3rd`, `4th`, `11th`, `21st`) and honors
sign/width/precision/zero flags; `%n` consumes an argument without output.
Unrecognized conversions stop formatting and keep only the already-emitted
prefix (a lone trailing `%` stays literal), matching SQLite.  A NULL format
returns NULL.  Uppercase `%F`/`%!F` is not a SQLite conversion: like an
unknown conversion it stops formatting and keeps only the already-emitted
prefix (`%b` behaves the same in SQLite 3.54).  Numeric alternate-form-2
(`%!f`/`%!e`/`%!E`/`%!g`/`%!G`)
for finite floats forces an explicit decimal point with at least one
fractional digit, trims trailing fractional zeros, normalizes negative zero,
and composes with sign/width/zero-padding/comma grouping.  Its usual-precision
results match SQLite; host C `printf` may differ at halfway-rounding ties,
above 16 significant digits, or for huge fixed-form values where SQLite caps
at 26 significant digits.  Binary `%b` and uppercase `%F` are not implemented (SQLite 3.54 also
stops formatting at that conversion, which the engine now does).
`SQLITE_VERSION()` returns the SQLite compatibility target string `3.54.0`
and takes no arguments.
`HEX(x)` returns uppercase hexadecimal of the value's text/byte representation
(numeric arguments are converted to text first; NULL returns NULL).
`UNHEX(hex)` decodes an even-length hexadecimal string into a BLOB (invalid or
odd-length input is an error; NULL returns NULL).
`ZEROBLOB(n)` returns a BLOB of n zero bytes.
`RANDOMBLOB(n)` returns n pseudo-random bytes as a BLOB (not cryptographic;
n<=0 returns an empty BLOB).
`GREATEST(...)` / `LEAST(...)` return the maximum/minimum value using engine
comparison; any NULL argument makes the result NULL.
`MIN(a, b, ...)` / `MAX(a, b, ...)` with multiple arguments are scalar
comparisons; with one argument they remain aggregates.
`REPEAT(str, n)` repeats text n times (non-positive n yields an empty string).
`CONCAT(a, ...)` concatenates one or more values as text (any NULL argument
returns NULL).
`CONCAT_WS(sep, a, ...)` joins non-NULL arguments with a separator (NULL
arguments are skipped; a NULL separator returns NULL).
`LPAD(str, len, pad)` / `RPAD(str, len, pad)` pad text to a UTF-8 character
length on the left/right (longer strings truncate to the first len characters).
`LEFT(str, n)` / `RIGHT(str, n)` return the first/last n UTF-8 characters.
`SUBSTR(str, start, length)` follows SQLite semantics, including negative
lengths returning characters preceding the start position.
`SPACE(n)` returns n spaces and `REVERSE(str)` reverses UTF-8 characters by
code point.
`LENGTH`/`CHAR_LENGTH`/`CHARACTER_LENGTH` count UTF-8 characters (bytes for
blob); `OCTET_LENGTH` always counts bytes.
`ROUND(x, digits)` accepts negative digits (rounding left of the decimal point)
and rounds half-way values away from zero.
`TRIM`/`LTRIM`/`RTRIM` accept an optional UTF-8 character-set string.
`JSON_EXTRACT(json_text, path)` / `JSON_VALUE(json_text, path)` navigate JSON
stored as TEXT: the path accepts an optional leading `$` followed by `.key`
and `[index]` steps (negative indices count from the end; SQLite `$[#-1]` is
also accepted and `$[#]` yields NULL), plus quoted bracket
keys such as `["a.b"]` or dotted quoted keys such as `$."a.b"`.  Missing
keys/indices return NULL, scalar values keep
their SQL type (booleans become 0/1), nested arrays/objects return compact JSON
TEXT, and invalid JSON/path or non-text inputs are explicit errors.  A final
`.*` or `[*]` expands an object/array to a compact JSON array of its values.
`JSON_TYPE(json_text[, path])` returns `null`/`true`/`false`/`integer`/`real`/`text`/
`array`/`object` (PATH defaults to `$`; NULL for a missing path);
`JSON_ARRAY_LENGTH(json_text[, path])`
returns the array length, 0 for an existing non-array value, or NULL for a
missing path.
`JSON_VALID(json_text)` returns 1/0 for valid/invalid JSON and NULL for NULL.
`JSON_ERROR_POSITION(json_text)` returns 0 for valid JSON, the 1-based
character position of the first parse error for invalid JSON, and NULL for NULL.
`JSON_KEYS(json_text[, path])` returns an object's keys as a compact JSON array
in source order, or NULL for non-objects/missing paths.
`JSON_ARRAY(a, ...)` and `JSON_OBJECT(key, value, ...)` build compact JSON
TEXT; object keys must be TEXT and value pairs must be complete.
`JSON_QUOTE(value)` emits a JSON string literal for text (with escaping), a
number for numeric values, and the JSON text `null` for NULL; `JSON_UNQUOTE(text)` decodes one
JSON string layer and returns other text unchanged.
`JSON_PRETTY(json_text[, indent])` pretty-prints nested arrays/objects using the
indent text (default four spaces); scalar values and empty containers stay compact.
`JSON_PATCH(json_text, patch_json)` applies an RFC 7396-style merge patch
(nested objects merge, a null member removes that member, non-object values
replace the target) and returns compact JSON text.
`JSON_REMOVE(json_text, path, ...)` removes object members/array elements
from left to right; removing `$` yields NULL and missing paths are unchanged.
`JSON_SET(json_text, path, value, ...)` inserts or replaces values,
`JSON_INSERT` only adds missing paths and `JSON_REPLACE` only replaces existing
paths (missing intermediate objects/arrays can be created for SET/INSERT;
array index equal to length appends and a larger index is a no-op; `[#]` is
the length position, so SET/INSERT append there and REPLACE leaves it
unchanged).
`JSON(json_text)` validates/minifies JSON and marks it as JSON, so nested
objects/arrays passed to JSON_ARRAY/JSON_OBJECT/JSON_SET/etc. stay structured
instead of becoming quoted strings; JSON_ARRAY/JSON_OBJECT,
JSON_PATCH/JSON_INSERT/JSON_REPLACE/JSON_SET/JSON_REMOVE, JSON_GROUP_ARRAY/
JSON_GROUP_OBJECT and object/array results of JSON_EXTRACT carry the same JSON
marker (JSON_PRETTY returns plain TEXT).
`LIKE`/`NOT LIKE` support optional `ESCAPE 'c'` (single UTF-8 character escape)
for literal `%`/`_` matching; `ESCAPE ''` disables escaping (SQLite-compatible).
`GLOB`/`NOT GLOB` provide case-sensitive wildcard matching with `*`, `?` and
ASCII character classes (`[abc]`, `[a-z]`, `[^...]`).
`||` concatenates text values (NULL propagates; non-text values convert to text).
`IS [NOT] TRUE`, `IS [NOT] FALSE` and `IS [NOT] UNKNOWN` test three-valued
truth (`NULL IS TRUE` is false, `NULL IS UNKNOWN` is true).
`IS [NOT] DISTINCT FROM` provides null-safe equality/inequality.
`--abort-after N` stops early with a non-zero exit after releasing the cursor.
Only read-only single statements are accepted; output is a JSON array or JSONL
with `--lines`.  See `holotheca-spec/docs/query-v1.md` for value/JSON rules and
prototype limits.

Add `--evidence` to wrap each row as `{"row": ..., "evidence": ...}` for a
single-table, non-aggregated Holobundle query.  Evidence carries package/
catalog identity, table, physical row index, primary key, raw-record SHA-256,
actual access path/index and re-tokenized full-text byte ranges:

```powershell
holotheca sql data/bundles/shenbao.holobundle --evidence `
  "SELECT article_id, year, headline, content FROM articles WHERE PHRASE(content, '康熙字典') LIMIT 1"
holotheca sql data/bundles/shenbao.holobundle --lines --evidence `
  "SELECT article_id, year, headline FROM articles WHERE article_id = 'sb-4902497-p001-a001'"
```

`CONTAINS`/`LIKE` remain literal scans and report no token ranges; JOIN,
aggregation, EXPLAIN and virtual tables without an evidence hook reject
`--evidence` for now.  Single-table ZIM queries expose virtual evidence
through the optional driver (archive UUID/path/file size, object/relation ID,
primary key, canonical row hash):

```powershell
holotheca sql sample.zim --zim-driver .\holotheca-zim-driver.dll --evidence `
  "SELECT path, title, mime_type, object_id FROM zim_entries WHERE path = 'images/shared.png'"
```

CSV/TSV single-table queries also accept `--evidence`: source format
`holo.csv.v1`/`holo.tsv.v1`, package id = base name, snapshot = SHA-256 of
the whole file bytes, `row_index` = data-row index, `row_sha256` over the raw
delimited row bytes (`row_hash_basis=raw_row_bytes`), and a stable
`holo:delimited:<file_sha256>#row/<row_index>` object ID:

```powershell
holotheca sql data/tables/recipes/recipes.csv --evidence `
  "SELECT 菜名, 时代 FROM recipes LIMIT 1"
```

### JSON / JSON Lines sources (prototype)

`.json` files containing an array of objects (or one object) and
`.jsonl`/`.ndjson` files containing one object per non-empty line can be
queried directly or attached next to Holobundle/CSV/ZIM sources.  Columns are
the union of object keys in first-seen order; null stays NULL, booleans and
integers become INTEGER, strings become TEXT, and missing keys are NULL.
Numbers with a fraction or exponent become REAL (IEEE-754 double; non-finite
overflow is rejected); mixed INTEGER/REAL columns are declared REAL.  Nested
arrays/objects are exposed as TEXT containing compact JSON (object key order
preserved); such values round-trip through `json.loads`.  The file is loaded
into memory with 512 MiB/4096-column/1 MiB-string prototype limits.  JSON/JSONL
supports `--evidence` with whole-file SHA-256 snapshot, file path/size,
`holo:json:<file_sha256>#row/<row_index>` object IDs, row index, and a
canonical row-value hash:

```powershell
holotheca sql items.json "SELECT id, name FROM items WHERE active = 1 ORDER BY id"
holotheca sql rows.jsonl --attach a=items.json `
  "SELECT r.label, a.name FROM main.rows r JOIN a.items a ON r.id = a.id ORDER BY r.id"
holotheca sql items.json --evidence "SELECT id, name FROM items WHERE id = 2"
```

### Unified Store directory source (prototype)

A Store directory can join the unified read-only engine when it is attached to
a file primary, or when it is the primary and at least one `--attach` is given
(without attachments the existing Store SQL path is unchanged).  It exposes
`nodes(id, type, <discovered props...>)` and `edges(src, label, dst, <discovered edge props...>)`:

```powershell
holotheca sql data/stores/shenbao-100 --attach z=data/stores/anchors `
  "SELECT n.type, COUNT(*) AS n FROM main.nodes n JOIN main.edges e ON n.id = e.src GROUP BY n.type ORDER BY n.type"
holotheca sql items.holobundle --attach s=data/stores/shenbao-100 `
  "SELECT n.id, n.type FROM s.nodes n WHERE n.type = 'issue' ORDER BY n.id LIMIT 5"
```

`holotheca store-index <store-dir>` builds the derived indexes
`index/props.jsonl` (node properties), `index/node_types.jsonl` (node types) and
`index/edge_props.jsonl` (edge properties); the edge index
`index/edges.idx` (v3) is built automatically when an unindexed writable Store
is opened.  `holotheca store-stat <store-dir>` reports JSON with `nodes`,
`edges`, `indexed` (node property index), `node_types_indexed`,
`edge_indexed`, `edge_props_indexed`, `text_indexed` and `text_index_state`;
the `*_indexed` fields only say whether the corresponding derived index is
loaded, not how many entries it contains.

Node property columns are the union of string/integer/real prop keys discovered
at add time (sorted; collisions with `id`/`type` become `prop_<key>`; edge
props use `src`/`label`/`dst` as additional reserved names).  A key with any
string value is TEXT; otherwise any real value (alone or mixed with
integers) makes it REAL; integer-only keys are INTEGER.  TEXT columns render
integers as decimal text and reals as `%.17g`; REAL columns cast integer
values to double.  Other JSON values or only-other keys are NULL/omitted.
Edge props are exposed after the base `src,label,dst` columns using the same
type/name rules and use the edge property index when present.  When the Store has a loaded
property index (`index/props.jsonl`), equality on `nodes` prop columns uses
`store_index`; `nodes.id` uses the Store id lookup,
`nodes.type` uses `index/node_types.jsonl` when present (built by
`store-index`; a writable non-lazy Store rebuilds a missing/stale/corrupt file
on open, while read-only or lazy Stores scan), and
`edges.src`/`edges.dst`/`edges.label` use the edge index when present
(current edge index v3 includes the by-label order; older v1/v2 files are
rebuilt).  Derived property/type/edge-property index loaders verify the source
digest and sort out-of-order entry lines before binary-search use.  Edge
property columns use `index/edge_props.jsonl` when present
(built by `store-index`; a writable Store rebuilds a missing, stale or corrupt
file on open, while read-only snapshots fall back to `full_scan`).  The probe is only used if the match set fits
the executor's single-candidate buffer; otherwise it falls back to `full_scan`
(EXPLAIN shows `access: "store_index"` with plan `Store index lookup on
<table>.<column>`).  REAL columns use the property index's `r` entries, matching
JSON REAL values and numerically equal JSON INTEGER values; a loaded index with
no real entries (for example an older index) falls back to `full_scan` for such
columns.  TEXT columns that contain real values still fall back to `full_scan`.
When a
Store text index covers the queried `nodes`
property, `MATCH`/`PHRASE`/`NEAR` use it and report `access: "store_text"`
(plan `Store text index <fn> predicate on <table>.<column>`); an unusable or
other-property index falls back to scanning.  Rows otherwise scan through
HoloStore's snapshot/lazy accessors.  Store `nodes`/`edges` support `--evidence` (formats
`holo.store.nodes.v1`/`holo.store.edges.v1`; `nodes` snapshots use the
`nodes.jsonl` SHA-256, `edges` snapshots use the `edges.jsonl` SHA-256 or the
empty-byte hash when that file is absent; package_id remains keyed by the
`nodes.jsonl` digest and edge object IDs use the edges digest).  This is
separate from (and additive to) the existing Store directory SQL path.

A Store directory remains on the existing SQL path by default.  Pass
`--store-unified` to use the unified catalog with the Store directory as the
primary and no attachment: tables are `nodes` and `edges` (or `main.*` when
attachments are also supplied), enabling the same JOIN/GROUP BY/REAL/edge
property/evidence behavior described here.  `--store-unified` requires a
Store directory and cannot be combined with `--units` or `--backend`; the
default legacy behavior is unchanged.

### Bounded sorting and disk spill

Unbounded `ORDER BY` (no `LIMIT`, no `DISTINCT`, including aggregated results)
buffers at
most `--memory-limit BYTES` of sort keys plus formatted rows (default 64 MiB).
On overflow it writes sorted runs only inside the explicitly supplied
`--temp-dir DIR` and k-way merges them; without `--temp-dir` the query fails
clearly instead of growing without bound.  Temporary run files are deleted on
completion, error or `--abort-after` (a hard process kill may leave
`holosort-*.tmp` files in that directory).  When more than 128 runs are
produced, bounded multi-pass merges combine them into larger runs first, so
the final merge never opens more than 128 files:

```powershell
holotheca sql data/bundles/shenbao.holobundle --memory-limit 1048576 --temp-dir .\sort-tmp `
  "SELECT article_id, year, headline FROM articles WHERE year = 1948 ORDER BY article_id DESC"

# top-N (ORDER BY ... LIMIT) stays in memory without needing a temp dir
holotheca sql data/bundles/shenbao.holobundle --memory-limit 1048576 `
  "SELECT article_id FROM articles WHERE year = 1948 ORDER BY article_id DESC LIMIT 3"
```

`--memory-limit` and `--temp-dir` also work for CSV/TSV unbounded `ORDER BY`.

For measurement, set `HOLO_SQL_IO_STATS=1` (any non-empty value) when running
`holotheca sql`.  On query completion a single JSON line is written to stderr:
`{"io_stats":{"blocks_loaded":N,"cache_hits":N,"block_header_bytes":N,"stored_payload_bytes":N,"raw_block_bytes":N,"raw_blocks":N,"compressed_blocks":N}}`.
Counts are process-wide bundle-block cache misses/successful decompressions
(plus cache hits separately); `raw_block_bytes` is the uncompressed block
volume and `stored_payload_bytes` the compressed payload read, excluding the
24-byte block header counted in `block_header_bytes`.  The variable has no
effect on stdout or when unset; unsupported/non-bundle queries report zero.
Aggregated non-`DISTINCT` `ORDER BY` uses the same bounded sorter; small
top-N windows stay in memory, while windows larger than
`max(4096, memory_limit/128)` estimated rows fall back to the external sorter.
`DISTINCT` ordering without a temp directory remains in-memory, and typed
batches are unavailable for externally sorted or spilled results.
`SELECT DISTINCT` without evidence (aggregated or non-aggregated) uses the
bounded external sorter and adjacent deduplication when `--temp-dir` is
supplied.  For an aggregated `SELECT DISTINCT`, only result ordering and
deduplication are external; the GROUP BY hash state remains in memory.  Without
`ORDER BY`, output is sorted by projected values; with `ORDER BY` resolving to
projected output columns, requested order keys are primary and projected values
are tie-breakers.  `LIMIT`/`OFFSET` apply after deduplication.

`--hash-memory-limit BYTES` (default 256 MiB) bounds in-memory GROUP BY hash
records, DISTINCT deduplication keys, JOIN hash-build entries (two-table and
third-table build sides), and each aggregate function's internal DISTINCT set
(e.g. `COUNT(DISTINCT col)`; bounded per set by the same value).  Without a
spill directory, overflow is reported as a clear resource-budget error:

```powershell
holotheca sql items.json --hash-memory-limit 1 `
  "SELECT id, COUNT(*) AS n FROM items GROUP BY id"
# sql: GROUP BY hash state exceeded --hash-memory-limit (...)
```

Supplying **both** `--hash-memory-limit BYTES` and `--temp-dir DIR` enables
partitioned GROUP BY spill.  Input rows are evaluated once and recorded with
their runtime types; the first pass still accumulates groups in memory.  On
overflow the partial groups are discarded and the recorded rows are replayed
one hash partition at a time, splitting a partition again when it still does
not fit.  This covers `GROUP BY` on bundle, CSV/TSV, JSON/JSONL and joined
inputs, including `HAVING`, `COUNT/SUM/AVG/MIN/MAX`, `GROUP_CONCAT`, and
`DISTINCT` inside an aggregate.  Aggregate-internal DISTINCT sets remain in
memory; `SELECT DISTINCT` over grouped output disables the GROUP BY spill path.
The first JOIN build spill also applies to grouped queries and cooperates with
the GROUP BY spill under the shared hash budget (group state drops to its spool
when a JOIN partition needs room; finished join state is released before group
partition replay).  It covers the first JOIN stage of two- to four-table INNER
queries; explicit `--hash-memory-limit` also enables third-table chunk replay
(and, with the same limit, fourth-table chunk replay; see below), while
`--evidence` joins still keep their build in memory.
Completed groups go through the bounded external sorter even without
`ORDER BY`, so spilled results are JSON-only (`--lines`/normal output; typed
batches are unavailable) and order without `ORDER BY` is unspecified.  A
budget too small for even one group is an explicit error.  Temporary
`hologrp-*.tmp` (and `holosort-*.tmp` when the result sorter spills) files are
deleted on completion, error or cancellation; a hard kill can leave them:

```powershell
holotheca sql data/bundles/shenbao.holobundle --hash-memory-limit 65536 --temp-dir .\spill `
  "SELECT year, COUNT(*) AS total FROM articles GROUP BY year ORDER BY year"
```

Supplying **both** options also enables partitioned build/probe spill for the
first two-table JOIN stage of a two- to four-table INNER JOIN without
`--evidence` (aggregated or not).  The smaller build
side is first tried in memory while its `(hash,row_index)` pairs are recorded;
on overflow the partial table is discarded, build row indices are partitioned
by join-key hash, probe candidate row indices are routed to the matching
partitions, and a pair that still does not fit is split again by deeper hash
bits (up to 12 splits).  If a partition cannot be separated further (one child
gets all remaining build rows, or the split-depth limit is reached), it is
processed in bounded build chunks: one hash table is filled as far as the
budget allows, the probe partition is scanned for that chunk, then the table
is cleared and the next chunk continues from the recorded build rows (re-reading
the probe partition each time).  Skewed keys with many equal-key build rows
therefore still complete when at least one build row fits.  A grouped JOIN can
use both spills together under the shared budget.  Original table rows
remain the only row data; only row indices and hashes are written to
`holsonj-*.tmp`.  A budget too small for one build row fails explicitly.  Files
are removed on completion, error or cancellation.  A
spilled join without `ORDER BY` has unspecified row order; `ORDER BY` and
`SELECT DISTINCT` result spilling compose on top.  For three-/four-table joins
the first JOIN stage can spill as above; additionally, when an explicit
`--hash-memory-limit` is set (with or without `--temp-dir`), the third table's
build is processed in bounded chunks: after
one chunk's probe stream ends, the chunk hash is cleared, the first JOIN is
rebuilt, and the third-table chunk continues from the next build row.  The
fourth table's build uses the same bounded-chunk mechanism; each fourth-table
chunk replays the entire third-table pipeline from its first chunk, so its cost
is the product of the chunk counts.  `--evidence` joins must still fit in
memory.  Both third- and fourth-table chunk replay can follow a spilled first
JOIN: when a tail chunk exhausts the first-pair stream, the executor discards
the first-pair spill partitions and rebuilds that JOIN from its source tables,
so spill work repeats per tail chunk.  `--evidence` joins require all hash
builds to fit.  `GROUP BY` queries can combine tail-table chunk replay with
partitioned GROUP BY spill when `--temp-dir` is supplied; group state and tail
chunks share the same budget.

```powershell
holotheca sql data/bundles/shenbao.holobundle --temp-dir .\spill --hash-memory-limit 1048576 `
  "SELECT a.article_id, a.year, b.issue_id FROM articles a JOIN issues b ON a.issue_id = b.issue_id WHERE a.article_id = 'sb-4902497-p001-a001'"
```

Optional prototypes outside the base CLI: the pure-C ZIM v5/v6 reader
(standalone `holotheca-zim` and optional dynamic driver
`holotheca-zim-driver.dll`; see `holotheca-driver-zim/README.md`) and
`holotheca-duckdb` (DuckDB C API streaming table function; see
`holotheca-query-duckdb/README.md`).  Neither is linked into `holotheca.exe`.

When the ZIM dynamic driver is installed beside `holotheca` (or passed via
`--zim-driver PATH`), a `.zim` or split `.zimaa` primary source works through
the unified SQL entry point and exposes `zim_entries`, `zim_links` and
`zim_image_refs`:

```powershell
holotheca sql sample.zim "SELECT path, title, mime_type, size_bytes FROM zim_entries WHERE mime_type = 'image/png' LIMIT 100"
holotheca sql sample.zim --zim-driver .\holotheca-zim-driver.dll `
  "SELECT image_path, source_path FROM zim_image_refs ORDER BY source_path"
```

Split ZIM archives with official `sample.zimaa`, `sample.zimab`, ... part
names can be opened by passing either the logical `sample.zim` path (when no
regular single-file `sample.zim` exists) or the first part `sample.zimaa`.
The CLI routes both forms to the optional driver; split archives work as
primary or attached sources.  Manifest hashing and evidence `file_size` cover
the concatenated archive, while evidence `file_path` names the first actual
part; missing middle or empty parts are explicit errors.

With a ZIM driver built with the optional adapter setter, `--zim-search QUERY`
registers a materialized `zim_search(rank, score, path, title, snippet,
entry_index)` table for each ZIM source; `--zim-xapian-adapter PATH` selects the
user-supplied GPL-isolated adapter (or set `HOLOTHECA_ZIM_XAPIAN_ADAPTER`) and
`--zim-search-limit N` bounds hits (default 20, maximum 10000).
`--zim-search-offset N` skips the first N adapter hits (default 0); the sum
`offset + limit` must be at most 10000, and `rank` remains the absolute 1-based
adapter rank (`offset+1` onward for the materialized page).  No adapter is
loaded and no search table is registered without `--zim-search`.  `entry_index`
is NULL for paths not found in the archive.  With `--evidence`, rows whose path
resolves to a ZIM entry carry `source.format="holo.zim.search.v1"`, the archive
UUID/path/size, the entry's `holo:zim:...` object ID and a `path` primary key;
an unresolved ghost hit is rejected.  `score` is adapter relevance, not
provenance:

```powershell
holotheca sql sample.zim --zim-driver .\holotheca-zim-driver.dll `
  --zim-xapian-adapter .\mock_adapter.dll --zim-search alpha --zim-search-limit 20 `
  "SELECT s.rank, s.score, s.path, e.mime_type
   FROM zim_search s JOIN zim_entries e ON s.path = e.path ORDER BY s.rank"
```

ZIM files can be a primary source or an attached secondary source (several
ZIM files with distinct aliases are allowed), and the ZIM primary can have
other attachments:

```powershell
holotheca sql links.csv --attach z=sample.zim --zim-driver .\holotheca-zim-driver.dll `
  "SELECT m.label, z.title FROM main.links m JOIN z.zim_entries z ON m.path = z.path"
holotheca sql sample.zim --attach b=links.csv --zim-driver .\holotheca-zim-driver.dll `
  "SELECT z.path AS zim_path, b.label FROM main.zim_entries z JOIN b.links b ON z.path = b.path"
```

The library is loaded only when at least one source is `.zim`/`.zimaa`; if it is
absent the CLI fails with an explicit installation hint.  The engine allows
up to three JOINs (four tables) per statement; five-or-more-table joins are
rejected.  `--evidence` accepts single-table Holobundle, CSV/TSV, JSON/JSONL,
Store `nodes`/`edges` and evidence-capable ZIM virtual tables, plus
non-aggregated two-, three- or
four-table INNER JOINs between them.  A JOIN envelope carries
`query_shape: "inner_join"` and a `sides` array (FROM table order, two to four
entries), where each side includes its full source row
and the existing source-specific evidence object; JOIN evidence rejects
DISTINCT and aggregation, and side full-text ranges are not reported.


## `search text` and BM25 SQL

`holotheca search text <bundle> --table T --column C --query Q --rank bm25
[--top K] [--evidence] [--all-terms] [--lines]` ranks one TEXT column of one
Holobundle with corpus-level BM25 (`k1=1.2`, `b=0.75`, natural log).  The
command builds the same `SELECT ..., BM25(column, 'query') AS score ...
ORDER BY score DESC` statement as `holotheca sql`; it does not have a second
ranking engine.  The default candidate set matches any query token
(`MATCH_ANY`), `--all-terms` requires all tokens (`MATCH`), and `--top K`
defaults to 10.  The default output is one JSON object
`{"kind":"holo.search.text.v1","returned":N,"truncated":bool,"results":[...]}`;
`--lines` emits one result per line.

`--profile original|nfc|compat` selects the Unicode 16.0.0 analysis
profile (`original` keeps legacy htxt1; `nfc` applies NFC; `compat` applies
NFKC, full default case folding, then NFC).  New profiles compare complete
token values (no 15-byte prefix), use the refined CJK/kana/Hangul single-token
`unicode-words-v1` rules, return ranges in original UTF-8 bytes, and skip the
legacy htxt1 index with an EXPLAIN diagnostic.  An unknown profile is usage
exit 2.  `--evidence` adds `holo.query.evidence.v2`
fields (analysis identity/digest, BM25 score and rank, hit total/truncated,
hit kinds, integrity) while legacy SQL `--evidence` stays `v1`.  Errors use
`holotheca: E_<CODE>: message` on stderr: usage 2, capability unavailable 3,
source offline 4, no-token query 1, unsupported shape 2.  The default implementation
computes statistics by a full scan at query time (`cache_hit:false`) and
does not write the bundle.  See the repository tests
`holotheca-components-base/tests/query_bm25_smoke.py` and
`query_text_analysis_smoke.py`.  `holotheca sql` accepts the same additive
`--text-profile original|nfc|compat` option for unified file queries.

## Text search options

`search text` accepts `--transform tradsimpl|t2s|s2t|s2tw|s2twp|s2hk --dict <compiled.tsv>` (plus `--profile` and the existing BM25 flags). Supply the appropriate local TSV file. The distribution includes only small examples. Missing resources exit 3 with `E_CAPABILITY_UNAVAILABLE`. Compilation keeps identity phrase rules as longest-match barriers, so context-sensitive phrases such as `皇后`, `乾隆`, `干燥`, `头发`, `后来`, `软件`, `鼠标` and `方便面` are disambiguated before single-character rules. Evidence keeps the original row/body and UTF-8 byte ranges and binds the selected table digest in `analysis.rules_digest`. `holotheca-dev/tools/search/regional_query.py` adds bounded query-time alternative-target branches from the raw OpenCC dictionaries; each merged result records the preferred/alternative source, dictionary line and equivalent query alongside primary results.

`search text` also accepts `--max-rows N`, `--timeout-ms N`, and `--allow-partial`. Budget exhaustion, timeout, explicit cancellation (Ctrl+C/Break) and scan interruption fail closed by default (`E_INCOMPLETE`, nonzero, no stdout). Supplying `--allow-partial` is the only way to receive JSON with `partial:true` and `incomplete_reason:"max-rows"|"timeout"|"cancelled"`; `--allow-partial` is rejected with `--lines`. A true zero-hit query remains exit 0 with an empty `results` array and no partial marker.

`search sources` accepts opt-in `--cache-dir <dir>`. One content-addressed cache file per participating source version stores the source's normalized document rows/tokens and is keyed by package, catalog SHA-256, whole-file content SHA-256 (`content_sha256`), file size, table, column, key, text profile and dictionary digest (never by mutable path alone). Version 3 of the source cache stores original zero-based row positions, including the gaps left by skipped NULL values. Older cache files are ignored and rebuilt on demand. Snapshot IDs (`holo.sources.snapshot.v5`) bind the content version and ordering revision. A same-size rewrite invalidates cache reuse and old page tokens even if the catalog is unchanged. After upgrading, discard earlier tokens and offsets and restart at the first page. Interrupted partial results publish `snapshot_id:null` and never authorize a follow-up offset/token; diagnostics distinguish timeout, budget exhaustion, cancellation and incomplete source sets. Only completed sources participate in global statistics; interrupted/not-started sources are nonparticipating with explicit status/reason, and Ctrl+C/Ctrl+Break cooperatively cancels with fail-closed default or marked partial output under `--allow-partial`. Each source entry reports `"cache":"hit"|"miss"`; the top level reports `"cache_enabled":true`. Hits avoid reading/decompressing document rows while preserving global BM25 statistics, result order, fuzzy distances, pagination snapshot tokens and provenance; misses scan and atomically save with a SHA-256 trailer. Replaced sources miss only for the new version and the old page token remains stale; a different profile is a distinct entry; corrupt/truncated cache files are rejected as misses and recomputed. With `--timeout-ms` and `--allow-partial`, completed sources may be cached while an interrupted source is never published as complete; the next full query reuses completed sources and rescans only the interrupted source. Cache writes are opt-in and read-only queries/bundles are unchanged without the option.

## Optional formal plugin paths and offline semantic capability

The formal commands `search synonyms`, `search pinyin` and `search semantic` accept `--plugin-lock <lock>`. With the option they explicitly load and probe the ABI 4 lock, select the required capability, make a checked call, release the response/registry, and report a `plugin` object in the result. Missing/invalid/stale locks, wrong capability, probe/select/call failures fail closed with `E_PLUGIN_*`; they never silently fall back to native. Omitting the option leaves each native path unchanged. `search synonyms` also rejects non-default expansion limit flags in plugin mode rather than ignoring them. `search pinyin` plugin mode currently supports `--input pinyin --tone strict`.

See [the optional search tools](https://github.com/Holotheca/holotheca-dev/tree/v0.4.1/tools/search) for the offline semantic workflow. `build_semantic_index.py` (explicit, resumable, source/model/config/cache bound, atomic cache writes), `query_semantic_offline.py` (read-only query encoding + channel/evidence verification against the source bundle SHA-256/table/column/key) and `product_hybrid_query.py` (real BM25 lexical ranks from `search text` fused with actual semantic RRF; no hand-filled ranks). Python 3.12, ONNX Runtime 1.20.1 CPU, tokenizers 0.21.4, NumPy 2.2.6 and the fixed local model/tokenizer are required only for those scripts; default native queries and installation continue without them.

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
