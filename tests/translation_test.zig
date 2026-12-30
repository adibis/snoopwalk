// SPDX-License-Identifier: MIT

const std = @import("std");
const snoopwalk = @import("snoopwalk");
const Session = snoopwalk.session.Session;
const trace = snoopwalk.trace;
const translation = snoopwalk.translation;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const Run = struct {
    session: *Session,
    /// The value of the last load or DMA read.
    last: ?u32 = null,
    kinds: [@typeInfo(trace.Kind).@"enum".field_names.len]u32 = @splat(0),

    fn of(r: *const Run, kind: trace.Kind) u32 {
        return r.kinds[@backingInt(kind)];
    }

    fn deinit(r: *Run) void {
        std.testing.allocator.destroy(r.session);
    }
};

/// Runs a program to the end, counting the notes of each kind.
fn run(source: []const u8) !Run {
    const s = try std.testing.allocator.create(Session);
    errdefer std.testing.allocator.destroy(s);
    s.load(source);
    var r: Run = .{ .session = s };
    while (s.status == .running) {
        _ = s.step(1);
        for (s.sim.trace.slice()) |n| {
            r.kinds[@backingInt(n.kind)] += 1;
            if (n.kind == .load_done or n.kind == .dma_read_done) r.last = n.value;
        }
    }
    if (s.status != .done) {
        std.debug.print("{s}\nline {d}: {s}\n", .{ source, s.line, s.message });
        return error.NotDone;
    }
    return r;
}

fn problem(source: []const u8) ![]const u8 {
    const s = try std.testing.allocator.create(Session);
    defer std.testing.allocator.destroy(s);
    s.load(source);
    try expectEqual(.invalid, s.status);
    return s.message;
}

test "descriptors keep the Arm layout" {
    const d = translation.pageDescriptor(0x8000, true);
    try expectEqual(0x8000 | 0b11 | 1 << 7 | 1 << 10, d);
    try expect(translation.isValid(d));
    try expect(translation.readOnly(d));
    try expectEqual(0x8000, translation.output(d));
    try expectEqual(0x1FF, translation.index(0xFF80_0000_0000, 0));
    try expectEqual(2, translation.index(0x40_0000, 2));
}

test "a first access walks four levels, and the next hits the TLB" {
    var r = try run("translate on\nmap 0x400000 0x8000\ncpu0 load 0x400010\ncpu0 load 0x400014");
    defer r.deinit();
    try expectEqual(4, r.of(.walk_read));
    try expectEqual(1, r.of(.tlb_miss));
    try expectEqual(1, r.of(.tlb_hit));
    // Memory starts with each word holding its own address: the physical
    // one shows where the load went.
    try expectEqual(0x8014, r.last.?);
}

test "the walk cache starts a neighbouring page's walk at its last level" {
    var r = try run("translate on\nmap 0x400000 0x8000\nmap 0x401000 0x9000\ncpu0 load 0x400000\ncpu0 load 0x401000");
    defer r.deinit();
    try expectEqual(5, r.of(.walk_read));
    try expectEqual(1, r.of(.walk_cache_hit));
    var none = try run("translate on\nwalk_cache 0\nmap 0x400000 0x8000\nmap 0x401000 0x9000\ncpu0 load 0x400000\ncpu0 load 0x401000");
    defer none.deinit();
    try expectEqual(8, none.of(.walk_read));
}

test "a second CPU's walk finds the tables in the LLC" {
    var r = try run("translate on\nllc 8K ways 8\nmap 0x400000 0x8000\ncpu0 load 0x400000\ncpu1 wait 300\ncpu1 load 0x400000");
    defer r.deinit();
    // Four table lines and the data line, each read from memory once.
    try expectEqual(5, r.session.sim.totals.memory_reads);
    try expectEqual(8, r.of(.walk_read));
}

test "an unmapped address and a store to a read-only page fault" {
    var r = try run("translate on\ndmas 1\nmap 0x400000 0x8000 ro\ncpu0 load 0x500000\ncpu0 store 0x400000 1\ncpu0 load 0x400000\ndma0 write 0x400000 64 5");
    defer r.deinit();
    try expectEqual(3, r.of(.fault));
    try expectEqual(0x8000, r.last.?);
    try expectEqual(1, r.session.sim.event_count);
    try expectEqual(.permission, r.session.sim.events[0].fault);
}

test "the SMMU's walk snoops a table entry a CPU has just written" {
    var r = try run("translate on\ndmas 1\nmap 0x400000 0x8000\ncpu0 remap 0x400000 0x9000\ndma0 wait 200\ndma0 read 0x400000 4");
    defer r.deinit();
    try expectEqual(0x9000, r.last.?);
    try expect(r.session.sim.totals.snoops >= 1);
}

test "a remap the SMMU is never told of leaves the DMA engine on the old page" {
    var r = try run("translate on\ndmas 1\nmap 0x400000 0x8000\ndma0 read 0x400000 4\ncpu0 wait 300\ncpu0 remap 0x400000 0x9000\ncpu0 tlbi 0x400000\ncpu0 store 0x400000 7\ndma0 wait 600\ndma0 read 0x400000 4");
    defer r.deinit();
    try expectEqual(0x8000, r.last.?);
    try expect(r.session.sim.totals.outdated >= 1);
    try expectEqual(0, r.session.sim.totals.stale);
    // The CPU's store went to the new page.
    try expectEqual(7, std.mem.readInt(u32, r.session.sim.latest[0x9000..][0..4], .little));
}

const race =
    \\translate on
    \\dmas 1
    \\latency fill 300
    \\map 0x400000 0x8000
    \\dma0 read 0x400000 4
    \\cpu0 wait 140
    \\cpu0 remap 0x400000 0x9000
    \\cpu0 smmu_tlbi 0x400000
    \\dma0 wait 10
    \\dma0 read 0x400000 4
;

test "with nothing to stop it, a late fill outlives the invalidate" {
    var r = try run("walk_race broken\n" ++ race);
    defer r.deinit();
    try expect(r.session.sim.totals.stale >= 1);
    try expectEqual(0x8000, r.last.?);
}

test "a drain holds the invalidate until the walk has filled" {
    var r = try run("walk_race drain\n" ++ race);
    defer r.deinit();
    try expectEqual(0, r.session.sim.totals.stale);
    try expect(r.of(.drain_waits) >= 1);
    try expectEqual(0x9000, r.last.?);
}

test "an epoch drops the late fill and walks again" {
    var r = try run("walk_race epoch\n" ++ race);
    defer r.deinit();
    try expectEqual(0, r.session.sim.totals.stale);
    try expectEqual(1, r.session.sim.totals.walks_dropped);
    try expectEqual(0x9000, r.last.?);
}

test "translation statements are checked before the run" {
    try expect(std.mem.indexOf(u8, try problem("map 0x400000 0x8000"), "translate on") != null);
    try expect(std.mem.indexOf(u8, try problem("translate on\nmap 0x400001 0x8000"), "4K") != null);
    try expect(std.mem.indexOf(u8, try problem("translate on\nmap 0x400000 0x3F000"), "page tables") != null);
    try expect(std.mem.indexOf(u8, try problem("translate on\ncpu0 remap 0x400000 0x8000"), "level 3") != null);
    try expect(std.mem.indexOf(u8, try problem("translate on\ncpu0 smmu_tlbi 0x400000"), "SMMU") != null);
    try expect(std.mem.indexOf(u8, try problem("translate on\ndmas 1\nbypass dma1"), "bypass") != null);
}

test "every translation is the latest once its invalidates complete" {
    var prng = std.Random.DefaultPrng.init(2);
    const r = prng.random();
    var text: [8192]u8 = undefined;
    for (0..400) |_| {
        var w = std.Io.Writer.fixed(&text);
        const cpus = r.intRangeAtMost(u32, 1, 4);
        const dmas = r.intRangeAtMost(u32, 0, 2);
        const line: u32 = @as(u32, 16) << r.intRangeAtMost(u5, 0, 2);
        try w.print("translate on\nprotocol {s}\ncpus {d}\ndmas {d}\nline {d}\n", .{ ([_][]const u8{ "msi", "mesi", "moesi", "mesif" })[r.intRangeLessThan(usize, 0, 4)], cpus, dmas, line });
        try w.print("l1 {d} ways 2\nllc {d} ways 2\n", .{ line * 4, line * 16 });
        try w.print("walk_race {s}\ntlb {d}\nwalk_cache {d}\nlatency fill {d}\n", .{ if (r.boolean()) "drain" else "epoch", r.intRangeAtMost(u32, 0, 4), r.intRangeAtMost(u32, 0, 3), r.intRangeAtMost(u32, 1, 120) });
        if (dmas > 1 and r.boolean()) try w.writeAll("bypass dma1\n");
        // Four virtual pages, one of them far away, over eight physical ones.
        const vas = [_]u64{ 0x400000, 0x401000, 0x402000, 0x7F_0000_0000 };
        for (vas) |va| try w.print("map 0x{x} 0x{x}\n", .{ va, r.intRangeLessThan(u32, 0, 8) * 0x1000 });
        for (0..24) |_| {
            const m = r.intRangeLessThan(u32, 0, cpus + dmas);
            const va = vas[r.intRangeLessThan(usize, 0, vas.len)];
            const off = r.intRangeLessThan(u32, 0, 4) * line;
            if (m < cpus) {
                switch (r.intRangeLessThan(u32, 0, 8)) {
                    0 => try w.print("cpu{d} remap 0x{x} 0x{x}\n", .{ m, va, r.intRangeLessThan(u32, 0, 8) * 0x1000 }),
                    1 => try w.print("cpu{d} tlbi 0x{x}\n", .{ m, va }),
                    2 => if (dmas > 0) try w.print("cpu{d} smmu_tlbi 0x{x}\n", .{ m, va }) else try w.print("cpu{d} wait 9\n", .{m}),
                    3 => try w.print("cpu{d} store 0x{x} {d}\n", .{ m, va + off, r.int(u16) }),
                    4 => try w.print("cpu{d} wait {d}\n", .{ m, r.intRangeAtMost(u32, 1, 60) }),
                    else => try w.print("cpu{d} load 0x{x}\n", .{ m, va + off }),
                }
            } else {
                const d = m - cpus;
                // A bypassing engine's addresses are physical, kept clear of
                // the tables at the top of memory.
                const base = if (d == 1 and std.mem.indexOf(u8, w.buffered(), "bypass") != null) r.intRangeLessThan(u32, 0, 8) * 0x1000 + off else va + off;
                if (r.boolean()) try w.print("dma{d} write 0x{x} {d} {d}\n", .{ d, base, line, r.int(u16) }) else try w.print("dma{d} read 0x{x} {d}\n", .{ d, base, r.intRangeAtMost(u32, 1, 100) });
            }
        }
        const source = w.buffered();
        const s = try std.testing.allocator.create(Session);
        defer std.testing.allocator.destroy(s);
        s.load(source);
        _ = s.step(snoopwalk.session.max_steps);
        if (s.status != .done) {
            std.debug.print("{s}\nline {d}: {s} ({s})\n", .{ source, s.line, s.message, @tagName(s.status) });
            return error.Broken;
        }
    }
}
