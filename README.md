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
  contract yet.

## License

Apache-2.0.
