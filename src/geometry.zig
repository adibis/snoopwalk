// SPDX-License-Identifier: MIT

//! How a cache of a given size, line size and associativity cuts an address
//! into tag, set and offset.
//!
//! Every quantity is a power of two, so the cut is three bit fields. The
//! page shows those fields, which is why the widths are worked out here and
//! not left to it.

const std = @import("std");

pub const max_bytes = 64 * 1024;
pub const min_line = 16;
pub const max_line = 128;
pub const max_ways = 16;
/// Addresses are 32 bits; the model's memory is far smaller, but the tag
/// widths a reader sees should be the ones a real 32-bit address gives.
pub const address_bits = 32;

pub const Problem = enum {
    not_power_of_two,
    line_out_of_range,
    too_big,
    too_many_ways,
    /// Fewer bytes than one line per way.
    too_small,
};

pub const Geometry = struct {
    bytes: u32,
    line: u32,
    ways: u32,

    pub fn check(g: Geometry) ?Problem {
        if (!isPow2(g.bytes) or !isPow2(g.line) or !isPow2(g.ways)) return .not_power_of_two;
        if (g.line < min_line or g.line > max_line) return .line_out_of_range;
        if (g.bytes > max_bytes) return .too_big;
        if (g.ways > max_ways) return .too_many_ways;
        if (g.bytes < g.line * g.ways) return .too_small;
        return null;
    }

    pub fn sets(g: Geometry) u32 {
        return g.bytes / (g.line * g.ways);
    }

    pub fn lines(g: Geometry) u32 {
        return g.bytes / g.line;
    }

    pub fn offsetBits(g: Geometry) u5 {
        return @intCast(std.math.log2_int(u32, g.line));
    }

    pub fn setBits(g: Geometry) u5 {
        return @intCast(std.math.log2_int(u32, g.sets()));
    }

    pub fn tagBits(g: Geometry) u32 {
        return address_bits - @as(u32, g.offsetBits()) - g.setBits();
    }

    pub fn offset(g: Geometry, addr: u32) u32 {
        return addr & (g.line - 1);
    }

    pub fn set(g: Geometry, addr: u32) u32 {
        return (addr >> g.offsetBits()) & (g.sets() - 1);
    }

    pub fn tag(g: Geometry, addr: u32) u32 {
        const shift = @as(u32, g.offsetBits()) + g.setBits();
        return if (shift >= 32) 0 else addr >> @intCast(shift);
    }

    /// The first byte of the line `addr` falls in.
    pub fn lineAddress(g: Geometry, addr: u32) u32 {
        return addr & ~(g.line - 1);
    }

    /// The address a tag and set stand for, as a line address.
    pub fn address(g: Geometry, tag_value: u32, set_index: u32) u32 {
        const shift = @as(u32, g.offsetBits()) + g.setBits();
        const high = if (shift >= 32) 0 else tag_value << @intCast(shift);
        return high | (set_index << g.offsetBits());
    }
};

fn isPow2(x: u32) bool {
    return x != 0 and x & (x - 1) == 0;
}
