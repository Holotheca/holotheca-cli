# holotheca-cli

Thin Zig shell over `holotheca-core`. It links the core/platform static
libraries but **never** links plugins; plugins are loaded at runtime.

## Commands

```powershell
holotheca demo <unit-root> <paged.dll> <text.dll>
holotheca plugins <plugin.dll>...
holotheca query <plugin.dll> <unit-root> <json-request>
```

Output is JSON per line (on stderr through `std.debug.print` in this slice).

## Build

Built by `holotheca-dev/scripts/build.ps1` with Zig 0.17.1.

## License

Apache-2.0.
