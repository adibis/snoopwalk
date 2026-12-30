// SPDX-License-Identifier: MIT

const std = @import("std");
const snoopwalk = @import("snoopwalk");
const Session = snoopwalk.session.Session;
const trace = snoopwalk.trace;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// The session is large; the tests keep it off the stack.
fn run(source: []const u8) !*Session {
    const s = try std.testing.allocator.create(Session);
    s.load(source);
    _ = s.step(snoopwalk.session.max_steps);
    return s;
}

fn done(source: []const u8) !*Session {
    const s = try run(source);
    if (s.status != .done) {
        std.debug.print("line {d}: {s}\n", .{ s.line, s.message });
        return error.NotDone;
    }
    return s;
}

/// Runs to the end and counts the notes of one kind on the way.
fn count(source: []const u8, kind: trace.Kind) !u32 {
    const s = try std.testing.allocator.create(Session);
    defer std.testing.allocator.destroy(s);
    s.load(source);
    var n: u32 = 0;
    while (s.status == .running) {
        _ = s.step(1);
        for (s.sim.trace.slice()) |note| {
            if (note.kind == kind) n += 1;
        }
    }
    try expectEqual(.done, s.status);
    return n;
}

test "a mistake is reported against its line" {
    const s = try run("cpus 2\ncpu0 load 0x1000\ncpu2 load 0x40");
    defer std.testing.allocator.destroy(s);
    try expectEqual(.invalid, s.status);
    try expectEqual(3, s.line);
}

test "a load misses, then hits, and the line is Exclusive" {
    const s = try done("cpu0 load 0x1000\ncpu0 load 0x1004");
    defer std.testing.allocator.destroy(s);
    try expectEqual(1, s.sim.masters[0].counters.misses);
    try expectEqual(1, s.sim.masters[0].counters.hits);
    const slot = s.sim.l1s[0].find(0x1000).?;
    try expectEqual(.exclusive, s.sim.l1s[0].state(slot));
}

test "a store to a line another CPU reads takes it from Shared to Modified" {
    const s = try done("cpu0 load 0x1000\ncpu1 wait 40\ncpu1 load 0x1000\ncpu1 wait 40\ncpu1 store 0x1000 7\ncpu0 wait 200\ncpu0 load 0x1000");
    defer std.testing.allocator.destroy(s);
    try expectEqual(0, s.sim.totals.wrong);
    try expectEqual(.shared, s.sim.l1s[0].state(s.sim.l1s[0].find(0x1000).?));
    try expectEqual(.shared, s.sim.l1s[1].state(s.sim.l1s[1].find(0x1000).?));
}

test "an upgrade that loses the race is answered as a read unique" {
    try expectEqual(1, try count("cpu0 load 0x1000\ncpu1 load 0x1000\ncpu0 wait 112\ncpu1 wait 100\ncpu0 store 0x1000 1\ncpu1 store 0x1000 2", .upgrade_lost));
}

test "the filter spares the CPUs that do not hold the line" {
    const program = "cpus 4\ncpu0 store 0x1000 5\ncpu1 wait 60\ncpu1 load 0x1000";
    const with = try done(program);
    defer std.testing.allocator.destroy(with);
    const without = try done("filter off\n" ++ program);
    defer std.testing.allocator.destroy(without);
    try expectEqual(1, with.sim.totals.snoops);
    try expect(without.sim.totals.snoops > with.sim.totals.snoops);
}

test "a DMA read takes dirty data from a CPU and leaves it Modified" {
    const s = try done("dmas 1\ncpu0 store 0x2000 9\ndma0 wait 40\ndma0 read 0x2000 4");
    defer std.testing.allocator.destroy(s);
    try expectEqual(.modified, s.sim.l1s[0].state(s.sim.l1s[0].find(0x2000).?));
}

test "a DMA write removes every cached copy" {
    const s = try done("dmas 1\ncpu0 load 0x2000\ncpu1 load 0x2000\ndma0 wait 80\ndma0 write 0x2000 64 0x55\ncpu0 wait 200\ncpu0 load 0x2000");
    defer std.testing.allocator.destroy(s);
    try expectEqual(0x55, std.mem.readInt(u32, s.sim.l1s[0].bytes(s.sim.l1s[0].find(0x2000).?)[0..4], .little));
    try expect(s.sim.l1s[1].find(0x2000) == null);
}

test "an inclusive LLC pulls a line out of the L1 when it evicts it" {
    const program = "llc 1K ways 1\ncpu0 load 0x0\ncpu1 wait 60\ncpu1 load 0x400";
    try expectEqual(1, try count(program, .back_invalidate));
    try expectEqual(0, try count("inclusive off\n" ++ program, .back_invalidate));
}

test "a snoop that reaches a write back first takes its data" {
    // cpu0's L1 has one line: loading 0x40 pushes the Modified 0x0 out just
    // after cpu1's read of 0x0 has reached the LLC.
    const s = try done("l1 64 ways 1\ncpu0 store 0x0 3\ncpu0 wait 15\ncpu0 load 0x40\ncpu1 wait 37\ncpu1 load 0x0");
    defer std.testing.allocator.destroy(s);
    try expectEqual(1, s.sim.totals.stale_write_backs);
    try expectEqual(.exclusive, s.sim.l1s[1].state(s.sim.l1s[1].find(0x0).?));
}

test "MSI has no Exclusive: a load then a store needs an upgrade" {
    try expectEqual(1, try count("protocol msi\ncpus 1\ncpu0 load 0x100\ncpu0 store 0x100 1", .accepted) - 1);
    try expectEqual(0, try count("protocol mesi\ncpus 1\ncpu0 load 0x100\ncpu0 store 0x100 1", .accepted) - 1);
}

test "MOESI shares a dirty line without writing it back" {
    const s = try done("protocol moesi\ncpu0 store 0x100 9\ncpu1 wait 40\ncpu1 load 0x100");
    defer std.testing.allocator.destroy(s);
    try expectEqual(.owned, s.sim.l1s[0].state(s.sim.l1s[0].find(0x100).?));
    try expectEqual(.shared, s.sim.l1s[1].state(s.sim.l1s[1].find(0x100).?));
    try expectEqual(1, s.sim.totals.forwards);
    try expect(!s.sim.llc.state(s.sim.llc.find(0x100).?).dirty);
}

test "MESIF answers a read from a neighbour when the LLC has dropped the line" {
    const program = "cpus 3\nl1 256 ways 2\nllc 1K ways 1\ninclusive off\ncpu0 load 0x0\ncpu1 wait 40\ncpu1 load 0x0\ncpu2 wait 80\ncpu2 load 0x400\ncpu2 load 0x0";
    const mesi = try done(program);
    defer std.testing.allocator.destroy(mesi);
    const mesif = try done("protocol mesif\n" ++ program);
    defer std.testing.allocator.destroy(mesif);
    try expectEqual(mesi.sim.totals.memory_reads - 1, mesif.sim.totals.memory_reads);
    try expectEqual(.forward, mesif.sim.l1s[2].state(mesif.sim.l1s[2].find(0x0).?));
}

test "with no shared cache, MOESI spares the memory writes MESI makes" {
    const program = "llc none\ncpus 3\ncpu0 store 0x100 9\ncpu1 wait 40\ncpu1 load 0x100\ncpu2 wait 80\ncpu2 load 0x100";
    const mesi = try done(program);
    defer std.testing.allocator.destroy(mesi);
    const moesi = try done("protocol moesi\n" ++ program);
    defer std.testing.allocator.destroy(moesi);
    try expectEqual(1, mesi.sim.totals.memory_writes);
    try expectEqual(0, moesi.sim.totals.memory_writes);
    try expectEqual(2, mesi.sim.totals.memory_reads);
    try expectEqual(1, moesi.sim.totals.memory_reads);
}

test "every load returns the latest store, whatever the masters do" {
    var prng = std.Random.DefaultPrng.init(1);
    const r = prng.random();
    var text: [8192]u8 = undefined;
    for (0..600) |_| {
        var w = std.Io.Writer.fixed(&text);
        const cpus = r.intRangeAtMost(u32, 1, 4);
        const dmas = r.intRangeAtMost(u32, 0, 2);
        const line: u32 = @as(u32, 16) << r.intRangeAtMost(u5, 0, 2);
        try w.print("protocol {s}\ncpus {d}\ndmas {d}\nline {d}\n", .{ ([_][]const u8{ "msi", "mesi", "moesi", "mesif" })[r.intRangeLessThan(usize, 0, 4)], cpus, dmas, line });
        try w.print("l1 {d} ways {d} {s}\n", .{ line * 4, @as(u32, 1) << r.intRangeAtMost(u5, 0, 2), ([_][]const u8{ "lru", "fifo", "plru" })[r.intRangeLessThan(usize, 0, 3)] });
        const no_llc = r.intRangeLessThan(u32, 0, 4) == 0;
        if (no_llc) try w.writeAll("llc none\n") else try w.print("llc {d} ways {d}\n", .{ line * 8, @as(u32, 1) << r.intRangeAtMost(u5, 0, 2) });
        try w.print("filter {s}\ninclusive {s}\ndma_writes {s}\n", .{ if (r.boolean()) "on" else "off", if (r.boolean()) "on" else "off", if (!no_llc and r.boolean()) "llc" else "memory" });
        for (0..24) |_| {
            const m = r.intRangeLessThan(u32, 0, cpus + dmas);
            const addr = r.intRangeLessThan(u32, 0, 16) * line + r.intRangeLessThan(u32, 0, line / 4) * 4;
            if (m < cpus) {
                switch (r.intRangeLessThan(u32, 0, 4)) {
                    0 => try w.print("cpu{d} store 0x{x} {d}\n", .{ m, addr, r.int(u16) }),
                    1 => try w.print("cpu{d} wait {d}\n", .{ m, r.intRangeAtMost(u32, 1, 30) }),
                    else => try w.print("cpu{d} load 0x{x}\n", .{ m, addr }),
                }
            } else {
                const d = m - cpus;
                const base = addr & ~(line - 1);
                if (r.boolean()) try w.print("dma{d} write 0x{x} {d} {d}\n", .{ d, base, line * r.intRangeAtMost(u32, 1, 2), r.int(u16) }) else try w.print("dma{d} read 0x{x} {d}\n", .{ d, addr, r.intRangeAtMost(u32, 1, 100) });
            }
        }
        const source = w.buffered();
        const s = try run(source);
        defer std.testing.allocator.destroy(s);
        if (s.status != .done) {
            std.debug.print("{s}\nline {d}: {s} ({s})\n", .{ source, s.line, s.message, @tagName(s.status) });
            return error.Broken;
        }
    }
}
