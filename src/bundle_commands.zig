// SPDX-License-Identifier: Apache-2.0
// Native single-file package commands (`holotheca bundle ...`). Argument
// parsing and output live in components-base/src/bundle.c over holo/bundle.h.
const std = @import("std");

extern fn holo_bundle_main(argc: c_int, argv: [*]const [*:0]const u8) c_int;

pub fn run(items: []const [:0]const u8, io: std.Io) c_int {
    _ = io;
    var argv: [128][*:0]const u8 = undefined;
    const n = @min(items.len, argv.len);
    for (0..n) |i| argv[i] = items[i].ptr;
    return @intCast(holo_bundle_main(@intCast(n), &argv));
}
