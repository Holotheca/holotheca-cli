// SPDX-License-Identifier: Apache-2.0
// WP04 D03: thin CLI forwarding for `holotheca release ...`. Argument parsing,
// JSON output and exit codes (10 + release code) live in the C release module
// (components-base/src/release.c) so tests and the CLI exercise one surface.
const std = @import("std");

extern fn holo_release_main(argc: c_int, argv: [*]const [*:0]const u8) c_int;

pub fn run(items: []const [:0]const u8, io: std.Io) c_int {
    _ = io;
    var argv: [128][*:0]const u8 = undefined;
    const n = @min(items.len, argv.len);
    for (0..n) |i| argv[i] = items[i].ptr;
    return @intCast(holo_release_main(@intCast(n), &argv));
}
