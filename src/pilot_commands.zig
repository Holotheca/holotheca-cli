// SPDX-License-Identifier: Apache-2.0
// WP08 H02 private pilot entry. One persistent orchestrator in pilot.c.
const std = @import("std");

extern fn holo_pilot_main(argc: c_int, argv: [*]const [*:0]const u8) c_int;

pub fn run(items: []const [:0]const u8) c_int {
    var argv: [128][*:0]const u8 = undefined;
    const n = @min(items.len, argv.len);
    for (0..n) |i| argv[i] = items[i].ptr;
    return @intCast(holo_pilot_main(@intCast(n), &argv));
}
