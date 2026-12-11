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
mangled by the shell; the conformance suite escapes them explicitly. Prefer a
unit assertion (below) or a POSIX shell for filter examples.

`--require` gates the call on the plugin's **effective** capability set
(`declared ∩ observed`). A declared but unobserved capability is refused:

```
$ holotheca query paged.dll unit-demo '{"op":"get_page","page":1}' --require text_search.v1
query failed (3): capability "text_search.v1" is not effective
```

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

## Output and exit codes

- JSON results go to **stdout**; diagnostics (`unit ... bound`, `loaded N plugins`)
  go to **stderr**.
- Exit code `0` means success, non-zero means failure. There is no finer code
  contract yet.

## License

Apache-2.0.
