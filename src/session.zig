// SPDX-License-Identifier: MIT

//! A program and the system running it, stepped one event at a time.

const program = @import("program.zig");
const system = @import("system.zig");

pub const Status = enum {
    running,
    done,
    /// The program has a mistake; nothing ran.
    invalid,
    /// Longer than a reader would follow.
    stopped,
    /// The model broke one of its own rules: a bug in Snoopwalk.
    broken,
};

/// Far beyond any run worth stepping through.
pub const max_steps = 20_000;

pub const Session = struct {
    program: program.Program,
    sim: system.System,
    status: Status,
    message: []const u8,
    /// The program line the last step came from, or of the mistake.
    line: u32,
    steps: u32,

    pub fn load(s: *Session, source: []const u8) void {
        s.steps = 0;
        s.line = 0;
        s.message = "";
        if (s.program.parse(source)) |problem| {
            s.status = .invalid;
            s.message = problem.message;
            s.line = problem.line;
            s.sim.reset(.{}, &.{});
            return;
        }
        s.sim.reset(s.program.config, s.program.statements());
        s.status = if (s.sim.finished()) .done else .running;
    }

    /// Takes up to `n` steps and returns how many it took.
    pub fn step(s: *Session, n: u32) u32 {
        var taken: u32 = 0;
        while (taken < n and s.status == .running) {
            if (s.steps == max_steps) {
                s.status = .stopped;
                s.message = "the run is longer than this page follows";
                break;
            }
            if (!s.sim.step()) {
                s.status = if (s.sim.finished()) .done else .broken;
                if (s.status == .broken) s.message = "every master left is waiting for another";
                break;
            }
            taken += 1;
            s.steps += 1;
            s.line = s.sim.acting_line;
            if (s.sim.check()) |problem| {
                s.status = .broken;
                s.message = problem;
            } else if (s.sim.finished()) s.status = .done;
        }
        return taken;
    }
};
