// SPDX-License-Identifier: MIT

//! Snoopwalk: a step-by-step model of a memory system shared by CPUs and
//! DMA engines.

pub const cache = @import("cache.zig");
pub const geometry = @import("geometry.zig");
pub const program = @import("program.zig");
pub const replacement = @import("replacement.zig");
pub const session = @import("session.zig");
pub const snapshot = @import("snapshot.zig");
pub const system = @import("system.zig");
pub const trace = @import("trace.zig");
pub const translation = @import("translation.zig");
