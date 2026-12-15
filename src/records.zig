// SPDX-License-Identifier: Apache-2.0
//
// Decoder for the two search record stream layouts, used by the CLI's
// `stream --records` output. Kept in its own file so the frame rules can be
// unit-tested without a plugin:
//
//   search v1  first block: [total:u32le] + N * 12-byte records
//              later blocks: records only (possibly none)
//              total is the number of records across the whole stream
//   search.v2  every block: [count:u32le] + N * 20-byte records
//
// A block that does not match its layout, an oversized/undersized v1 total and
// a truncated record all fail. The CLI must never print a broken record or
// quietly print fewer rows than the stream declared.

const std = @import("std");

pub const BlockError = error{BadBlock};

fn readU32(bytes: []const u8) u32 {
    return std.mem.readInt(u32, bytes[0..4], .little);
}

pub const Decoder = struct {
    v2: bool,
    header_seen: bool = false,
    total: u64 = 0,
    seen: u64 = 0,

    /// Validates one block and returns its record bytes (12- or 20-byte
    /// records, in order). Returns null when the block violates the layout or
    /// the declared v1 total.
    pub fn feed(self: *Decoder, block: []const u8, more: bool) ?[]const u8 {
        const rec: usize = if (self.v2) 20 else 12;
        var payload = block;
        if (self.v2) {
            if (block.len < 4) return null;
            const count = readU32(block[0..4]);
            if (block.len != 4 + rec * @as(usize, count)) return null;
            payload = block[4..];
        } else if (!self.header_seen) {
            if (block.len < 4) return null;
            self.total = readU32(block[0..4]);
            self.header_seen = true;
            payload = block[4..];
        }
        if (payload.len % rec != 0) return null;
        if (!self.v2) {
            self.seen += payload.len / rec;
            if (self.seen > self.total) return null;
            if (!more and self.seen != self.total) return null;
        }
        return payload;
    }

    /// True when the stream ended consistently (v1: header seen and the total
    /// matches the records actually produced).
    pub fn finish(self: *const Decoder) bool {
        if (self.v2) return true;
        return self.header_seen and self.seen == self.total;
    }
};

test "v1 accepts a multi-block stream whose total matches" {
    const allocator = std.testing.allocator;
    var d = Decoder{ .v2 = false };
    // total 3, first block carries 2 records, second block 1 record.
    const first = try allocator.alloc(u8, 4 + 2 * 12);
    defer allocator.free(first);
    @memcpy(first[0..4], &[_]u8{ 3, 0, 0, 0 });
    const second = try allocator.alloc(u8, 12);
    defer allocator.free(second);
    const p1 = d.feed(first, true) orelse return error.Unexpected;
    try std.testing.expectEqual(@as(usize, 24), p1.len);
    const p2 = d.feed(second, false) orelse return error.Unexpected;
    try std.testing.expectEqual(@as(usize, 12), p2.len);
    try std.testing.expect(d.finish());
}

test "v1 refuses a first header that is too short or not a whole number of records" {
    var d = Decoder{ .v2 = false };
    try std.testing.expect(d.feed(&[_]u8{ 1, 2 }, true) == null);
    var d2 = Decoder{ .v2 = false };
    const short = [_]u8{ 1, 0, 0, 0, 0, 0, 0, 0, 0 };
    try std.testing.expect(d2.feed(&short, true) == null);
}

test "v1 refuses a total smaller or larger than the records produced" {
    // The first block declares 2 but carries 1 record and is the last block.
    var d = Decoder{ .v2 = false };
    const block = [_]u8{ 2, 0, 0, 0 } ++ std.mem.zeroes([12]u8);
    try std.testing.expect(d.feed(&block, false) == null);

    // The first block declares 1 and does not end the stream; a second block
    // with one more record exceeds the total.
    var d2 = Decoder{ .v2 = false };
    const first = [_]u8{ 1, 0, 0, 0 } ++ std.mem.zeroes([12]u8);
    try std.testing.expect(d2.feed(&first, true) != null);
    const extra = std.mem.zeroes([12]u8);
    try std.testing.expect(d2.feed(&extra, false) == null);
}

test "v1 accepts a final empty block and rejects an empty first block" {
    var d = Decoder{ .v2 = false };
    const total_one = [_]u8{ 1, 0, 0, 0 } ++ std.mem.zeroes([12]u8);
    try std.testing.expect(d.feed(&total_one, true) != null);
    try std.testing.expect(d.feed(&[_]u8{}, false) != null);
    try std.testing.expect(d.finish());

    var d2 = Decoder{ .v2 = false };
    try std.testing.expect(d2.feed(&[_]u8{}, false) == null);
}

test "v2 validates every block as 4 + 20N independently" {
    var d = Decoder{ .v2 = true };
    const one = [_]u8{ 1, 0, 0, 0 } ++ std.mem.zeroes([20]u8);
    try std.testing.expectEqual(@as(usize, 20), d.feed(&one, true).?.len);
    const zero = [_]u8{ 0, 0, 0, 0 };
    try std.testing.expectEqual(@as(usize, 0), d.feed(&zero, false).?.len);
    try std.testing.expect(d.finish());

    var bad = Decoder{ .v2 = true };
    const short = [_]u8{ 2, 0, 0, 0 } ++ std.mem.zeroes([20]u8);
    try std.testing.expect(bad.feed(&short, false) == null);
    var bad2 = Decoder{ .v2 = true };
    try std.testing.expect(bad2.feed(&[_]u8{}, false) == null);
}

test "zero-hit streams are valid in both layouts" {
    var d1 = Decoder{ .v2 = false };
    try std.testing.expectEqual(@as(usize, 0), d1.feed(&[_]u8{ 0, 0, 0, 0 }, false).?.len);
    try std.testing.expect(d1.finish());
    var d2 = Decoder{ .v2 = true };
    try std.testing.expectEqual(@as(usize, 0), d2.feed(&[_]u8{ 0, 0, 0, 0 }, false).?.len);
    try std.testing.expect(d2.finish());
}

test "an oversized v2 count is rejected before any record is read" {
    var d = Decoder{ .v2 = true };
    // count = 0xFFFFFFFF, but only one record's worth of bytes follows.
    const block = [_]u8{ 0xFF, 0xFF, 0xFF, 0xFF } ++ std.mem.zeroes([20]u8);
    try std.testing.expect(d.feed(&block, false) == null);
}

test "a v1 total near u32 max is not wrapped and must be matched exactly" {
    // Header says 0xFFFFFFFF records, one record follows, final block.
    var d = Decoder{ .v2 = false };
    const block = [_]u8{ 0xFF, 0xFF, 0xFF, 0xFF } ++ std.mem.zeroes([12]u8);
    try std.testing.expect(d.feed(&block, false) == null);
    // Same header with more=false and no records at all: also a mismatch.
    var d2 = Decoder{ .v2 = false };
    try std.testing.expect(d2.feed(&[_]u8{ 0xFF, 0xFF, 0xFF, 0xFF }, false) == null);
}
