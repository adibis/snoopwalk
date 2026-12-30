// SPDX-License-Identifier: MIT

//! Which way of a full set gives up its line.
//!
//! An empty way is always taken first, whatever the policy; the policy only
//! decides among lines that are all valid. There is no random policy, because
//! stepping back replays the run and needs it to come out the same.

const std = @import("std");
const geometry = @import("geometry.zig");

pub const Policy = enum {
    /// Evict the line used longest ago.
    lru,
    /// Evict the line filled longest ago, however recently it was used.
    fifo,
    /// A binary tree of bits that points away from recent use: one bit per
    /// internal node, so it approximates LRU with ways - 1 bits.
    plru,
};

const max_ways = geometry.max_ways;

/// The replacement state of one set.
pub const Set = struct {
    /// For LRU and FIFO, the position of each way in eviction order: 0 is the
    /// next to go. Kept for PLRU as well, as LRU order, for the page to show
    /// what PLRU approximates.
    rank: [max_ways]u8,
    /// PLRU tree, node 1 at the root, children of node n at 2n and 2n + 1.
    /// A bit of 0 points left, toward the lower-numbered ways.
    tree: u16,

    pub fn reset(s: *Set, ways: u32) void {
        for (0..max_ways) |i| s.rank[i] = @intCast(@min(i, ways - 1));
        s.tree = 0;
    }

    /// Records a hit on `way`, or a fill of it.
    pub fn touch(s: *Set, policy: Policy, ways: u32, way: u32, fill: bool) void {
        if (policy != .fifo or fill) moveToBack(s, ways, way);
        if (policy == .plru) pointAway(s, ways, way);
    }

    /// The way to evict when every way of the set is valid.
    pub fn victim(s: *const Set, policy: Policy, ways: u32) u32 {
        return switch (policy) {
            .lru, .fifo => front(s, ways),
            .plru => follow(s, ways),
        };
    }

    fn front(s: *const Set, ways: u32) u32 {
        for (0..ways) |w| if (s.rank[w] == 0) return @intCast(w);
        unreachable;
    }

    fn moveToBack(s: *Set, ways: u32, way: u32) void {
        const old = s.rank[way];
        for (0..ways) |w| {
            if (s.rank[w] > old) s.rank[w] -= 1;
        }
        s.rank[way] = @intCast(ways - 1);
    }

    fn pointAway(s: *Set, ways: u32, way: u32) void {
        if (ways == 1) return;
        const levels = std.math.log2_int(u32, ways);
        var node: u32 = 1;
        var level: u32 = levels;
        while (level > 0) : (level -= 1) {
            const right = (way >> @intCast(level - 1)) & 1;
            // Point to the half that was not just used.
            const bit: u16 = @as(u16, 1) << @intCast(node);
            if (right == 1) s.tree &= ~bit else s.tree |= bit;
            node = node * 2 + right;
        }
    }

    fn follow(s: *const Set, ways: u32) u32 {
        if (ways == 1) return 0;
        const levels = std.math.log2_int(u32, ways);
        var node: u32 = 1;
        var way: u32 = 0;
        for (0..levels) |_| {
            const right: u32 = (s.tree >> @intCast(node)) & 1;
            way = way * 2 + right;
            node = node * 2 + right;
        }
        return way;
    }
};
