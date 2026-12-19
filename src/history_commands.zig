// SPDX-License-Identifier: Apache-2.0
// WP03 C03/C05: thin CLI forwarding for `holotheca history ...` and
// `holotheca pool ...`. The command surface (argument parsing, JSON output,
// exit codes 10 + code, usage 2) lives in the C history/pool modules so the C
// tests and the CLI exercise one implementation.
const std = @import("std");

extern fn holo_history_main(argc: c_int, argv: [*]const [*:0]const u8) c_int;
extern fn holo_pool_main(argc: c_int, argv: [*]const [*:0]const u8) c_int;

pub fn run(items: []const [:0]const u8, io: std.Io) c_int {
    _ = io;
    var argv: [64][*:0]const u8 = undefined;
    const n = @min(items.len, argv.len);
    for (0..n) |i| argv[i] = items[i].ptr;
    if (n >= 2 and std.mem.eql(u8, std.mem.span(items[1].ptr), "pool")) {
        return @intCast(holo_pool_main(@intCast(n), &argv));
    }
    return @intCast(holo_history_main(@intCast(n), &argv));
}
