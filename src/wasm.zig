// SPDX-License-Identifier: MIT

//! The browser's view of the simulator.

const snoopwalk = @import("snoopwalk");

/// Raised whenever a call or the JSON changes shape, so that a page and a
/// module from different releases can tell.
const interface_version = 1;

comptime {
    _ = snoopwalk;
}

export fn sim_version() u32 {
    return interface_version;
}
