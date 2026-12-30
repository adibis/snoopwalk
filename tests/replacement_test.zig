// SPDX-License-Identifier: MIT

const std = @import("std");
const replacement = @import("snoopwalk").replacement;

const expectEqual = std.testing.expectEqual;

fn filled(policy: replacement.Policy, ways: u32) replacement.Set {
    var s: replacement.Set = undefined;
    s.reset(ways);
    for (0..ways) |w| s.touch(policy, ways, @intCast(w), true);
    return s;
}

test "LRU evicts the way used longest ago" {
    var s = filled(.lru, 4);
    try expectEqual(0, s.victim(.lru, 4));
    s.touch(.lru, 4, 0, false);
    try expectEqual(1, s.victim(.lru, 4));
    s.touch(.lru, 4, 1, false);
    s.touch(.lru, 4, 2, false);
    try expectEqual(3, s.victim(.lru, 4));
}

test "FIFO ignores hits and evicts the oldest fill" {
    var s = filled(.fifo, 4);
    s.touch(.fifo, 4, 0, false);
    s.touch(.fifo, 4, 0, false);
    try expectEqual(0, s.victim(.fifo, 4));
    s.touch(.fifo, 4, 0, true);
    try expectEqual(1, s.victim(.fifo, 4));
}

test "tree PLRU never picks the way just used" {
    var s = filled(.plru, 8);
    for (0..8) |w| {
        s.touch(.plru, 8, @intCast(w), false);
        try std.testing.expect(s.victim(.plru, 8) != w);
    }
}

test "tree PLRU agrees with LRU for two ways" {
    var p = filled(.plru, 2);
    var l = filled(.lru, 2);
    for ([_]u32{ 1, 0, 0, 1, 1, 0 }) |w| {
        p.touch(.plru, 2, w, false);
        l.touch(.lru, 2, w, false);
        try expectEqual(l.victim(.lru, 2), p.victim(.plru, 2));
    }
}

test "tree PLRU differs from LRU once a set has four ways" {
    // Fill 0 to 3, then use 0. True LRU evicts 1, the oldest. The tree only
    // remembers that the left half was used last, and that 3 was used after
    // 2 in the right half, so it points at 2.
    var p = filled(.plru, 4);
    var l = filled(.lru, 4);
    p.touch(.plru, 4, 0, false);
    l.touch(.lru, 4, 0, false);
    try expectEqual(1, l.victim(.lru, 4));
    try expectEqual(2, p.victim(.plru, 4));
}
