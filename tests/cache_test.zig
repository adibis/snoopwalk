// SPDX-License-Identifier: MIT

const std = @import("std");
const snoopwalk = @import("snoopwalk");

const expectEqual = std.testing.expectEqual;

const Bit = enum {
    invalid,
    valid_line,

    pub fn valid(b: Bit) bool {
        return b != .invalid;
    }
};

const Cache = snoopwalk.cache.Cache(Bit);

fn fresh(ways: u32) !*Cache {
    const c = try std.testing.allocator.create(Cache);
    c.reset(.{ .bytes = 1024, .line = 64, .ways = ways }, .lru);
    return c;
}

test "a filled line is found again with its data" {
    const c = try fresh(2);
    defer std.testing.allocator.destroy(c);
    var line: [64]u8 = @splat(7);
    try expectEqual(null, c.find(0x1040));
    const s = c.place(0x1040);
    c.fill(s, 0x1040, .valid_line, &line);
    try expectEqual(s, c.find(0x1047).?);
    try expectEqual(7, c.bytes(s)[63]);
    try expectEqual(0x1040, c.lineAddress(s));
}

test "a full set gives up its least recently used line" {
    const c = try fresh(2);
    defer std.testing.allocator.destroy(c);
    const line: [64]u8 = @splat(0);
    // 1KB, 2 ways, 64-byte lines: 8 sets, so every 512 bytes is the same set.
    for ([_]u32{ 0x0, 0x200 }) |a| c.fill(c.place(a), a, .valid_line, &line);
    c.use(c.find(0x0).?);
    const victim = c.place(0x400);
    try expectEqual(0x200, c.lineAddress(victim));
}

test "an empty way is used before any line is evicted" {
    const c = try fresh(4);
    defer std.testing.allocator.destroy(c);
    const line: [64]u8 = @splat(0);
    c.fill(c.place(0x0), 0x0, .valid_line, &line);
    c.fill(c.place(0x400), 0x400, .valid_line, &line);
    c.drop(c.find(0x0).?);
    const s = c.place(0x800);
    try expectEqual(.invalid, c.state(s));
}
