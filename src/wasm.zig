// SPDX-License-Identifier: MIT

//! The browser's view of the simulator: load a program, step it, and read
//! the state as JSON. Everything lives in static memory.

const std = @import("std");
const snoopwalk = @import("snoopwalk");

/// Raised whenever a call or the JSON changes shape, so that a page and a
/// module from different releases can tell.
const interface_version = 3;

const program_capacity = 64 * 1024;

var session: snoopwalk.session.Session = undefined;
var source: [program_capacity]u8 = undefined;
// Every list in the state has a fixed limit: five full caches with their
// data, written out, fit in this with room to spare.
var output: [6 * 1024 * 1024]u8 = undefined;

export fn sim_version() u32 {
    return interface_version;
}

export fn sim_program() [*]u8 {
    return &source;
}

export fn sim_program_capacity() u32 {
    return program_capacity;
}

export fn sim_load(len: u32) void {
    session.load(source[0..@min(len, program_capacity)]);
}

export fn sim_step(n: u32) u32 {
    return session.step(n);
}

/// Writes the state as JSON and returns its length.
export fn sim_state() u32 {
    var out = std.Io.Writer.fixed(&output);
    snoopwalk.snapshot.write(&session, &out) catch return 0;
    return @intCast(out.end);
}

export fn sim_state_at() [*]const u8 {
    return &output;
}
