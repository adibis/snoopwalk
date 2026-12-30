// SPDX-License-Identifier: MIT

const std = @import("std");
const geometry = @import("snoopwalk").geometry;

const expectEqual = std.testing.expectEqual;

test "an 8KB, 4-way cache of 64-byte lines has 32 sets" {
    const g: geometry.Geometry = .{ .bytes = 8 * 1024, .line = 64, .ways = 4 };
    try expectEqual(null, g.check());
    try expectEqual(32, g.sets());
    try expectEqual(6, g.offsetBits());
    try expectEqual(5, g.setBits());
    try expectEqual(21, g.tagBits());
}

test "the three fields put the address back together" {
    const g: geometry.Geometry = .{ .bytes = 8 * 1024, .line = 64, .ways = 4 };
    const addr: u32 = 0x1234_5678;
    try expectEqual(0x38, g.offset(addr));
    try expectEqual(0x19, g.set(addr));
    try expectEqual(addr >> 11, g.tag(addr));
    try expectEqual(g.lineAddress(addr), g.address(g.tag(addr), g.set(addr)));
}

test "addresses one cache-size apart share a set" {
    const g: geometry.Geometry = .{ .bytes = 4 * 1024, .line = 64, .ways = 2 };
    const way_span = g.bytes / g.ways;
    try expectEqual(g.set(0x100), g.set(0x100 + way_span));
    try std.testing.expect(g.tag(0x100) != g.tag(0x100 + way_span));
}

test "a fully associative cache has one set and no set bits" {
    const g: geometry.Geometry = .{ .bytes = 1024, .line = 64, .ways = 16 };
    try expectEqual(null, g.check());
    try expectEqual(1, g.sets());
    try expectEqual(0, g.setBits());
    try expectEqual(0, g.set(0xFFFF_FFFF));
}

test "sizes that cannot be built are refused" {
    try expectEqual(.not_power_of_two, (geometry.Geometry{ .bytes = 3000, .line = 64, .ways = 2 }).check().?);
    try expectEqual(.line_out_of_range, (geometry.Geometry{ .bytes = 4096, .line = 8, .ways = 2 }).check().?);
    try expectEqual(.too_big, (geometry.Geometry{ .bytes = 128 * 1024, .line = 64, .ways = 2 }).check().?);
    try expectEqual(.too_many_ways, (geometry.Geometry{ .bytes = 4096, .line = 16, .ways = 32 }).check().?);
    try expectEqual(.too_small, (geometry.Geometry{ .bytes = 128, .line = 64, .ways = 4 }).check().?);
}
