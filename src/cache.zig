// SPDX-License-Identifier: MIT

//! A set-associative array of lines with their data, shared by the L1s and
//! the LLC. What a line's state means is the owner's business: an L1 keeps a
//! MESI state, the LLC a dirty bit and the snoop filter's record, so the
//! array is generic over that state and only asks it whether a line is valid.

const std = @import("std");
const geometry = @import("geometry.zig");
const replacement = @import("replacement.zig");

pub const max_lines = geometry.max_bytes / geometry.min_line;
pub const max_sets = max_lines;

/// Where a line sits: its set and its way, and the flat index of both.
pub const Slot = struct {
    set: u32,
    way: u32,

    pub fn index(s: Slot, ways: u32) u32 {
        return s.set * ways + s.way;
    }
};

/// `State` needs a `pub const invalid: State` and a `fn valid(State) bool`.
pub fn Cache(comptime State: type) type {
    return struct {
        const Self = @This();

        geo: geometry.Geometry,
        policy: replacement.Policy,
        tags: [max_lines]u32,
        states: [max_lines]State,
        data: [geometry.max_bytes]u8,
        order: [max_sets]replacement.Set,

        pub fn reset(c: *Self, geo: geometry.Geometry, policy: replacement.Policy) void {
            c.geo = geo;
            c.policy = policy;
            @memset(c.tags[0..geo.lines()], 0);
            @memset(c.states[0..geo.lines()], State.invalid);
            @memset(c.data[0..geo.bytes], 0);
            for (c.order[0..geo.sets()]) |*s| s.reset(geo.ways);
        }

        /// The slot holding `addr`'s line, if any.
        pub fn find(c: *const Self, addr: u32) ?Slot {
            const set = c.geo.set(addr);
            const tag = c.geo.tag(addr);
            for (0..c.geo.ways) |w| {
                const i = set * c.geo.ways + @as(u32, @intCast(w));
                if (c.states[i].valid() and c.tags[i] == tag) return .{ .set = set, .way = @intCast(w) };
            }
            return null;
        }

        /// The slot a new line for `addr` would take: an empty way if the set
        /// has one, otherwise the policy's victim, whose line the caller must
        /// deal with first.
        pub fn place(c: *const Self, addr: u32) Slot {
            const set = c.geo.set(addr);
            for (0..c.geo.ways) |w| {
                const i = set * c.geo.ways + @as(u32, @intCast(w));
                if (!c.states[i].valid()) return .{ .set = set, .way = @intCast(w) };
            }
            return .{ .set = set, .way = c.order[set].victim(c.policy, c.geo.ways) };
        }

        pub fn state(c: *const Self, s: Slot) State {
            return c.states[s.index(c.geo.ways)];
        }

        pub fn setState(c: *Self, s: Slot, st: State) void {
            c.states[s.index(c.geo.ways)] = st;
        }

        /// The line address the slot holds.
        pub fn lineAddress(c: *const Self, s: Slot) u32 {
            return c.geo.address(c.tags[s.index(c.geo.ways)], s.set);
        }

        pub fn bytes(c: *Self, s: Slot) []u8 {
            const start = s.index(c.geo.ways) * c.geo.line;
            return c.data[start..][0..c.geo.line];
        }

        pub fn read(c: *const Self, s: Slot) []const u8 {
            const start = s.index(c.geo.ways) * c.geo.line;
            return c.data[start..][0..c.geo.line];
        }

        /// Puts `addr`'s line in `s`, with `line_data`, as just used.
        pub fn fill(c: *Self, s: Slot, addr: u32, st: State, line_data: []const u8) void {
            std.debug.assert(line_data.len == c.geo.line);
            const i = s.index(c.geo.ways);
            c.tags[i] = c.geo.tag(addr);
            c.states[i] = st;
            @memcpy(c.bytes(s), line_data);
            c.order[s.set].touch(c.policy, c.geo.ways, s.way, true);
        }

        /// Records a hit.
        pub fn use(c: *Self, s: Slot) void {
            c.order[s.set].touch(c.policy, c.geo.ways, s.way, false);
        }

        pub fn drop(c: *Self, s: Slot) void {
            c.states[s.index(c.geo.ways)] = State.invalid;
        }
    };
}
