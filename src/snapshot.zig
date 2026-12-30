// SPDX-License-Identifier: MIT

//! The state of a session as JSON, for a page to draw.
//!
//! Everything derived is worked out here: where an address falls in each
//! cache, which way a full set gives up next. A page that worked these out
//! again could disagree with the model.

const std = @import("std");
const cache = @import("cache.zig");
const geometry = @import("geometry.zig");
const system = @import("system.zig");
const translation = @import("translation.zig");
const Session = @import("session.zig").Session;

const Json = std.json.Stringify;

pub fn write(session: *Session, out: *std.Io.Writer) Json.Error!void {
    var j: Json = .{ .writer = out };
    const s = &session.sim;
    const c = s.config;
    try j.beginObject();
    try field(&j, "status", session.status);
    try field(&j, "message", session.message);
    try field(&j, "line", session.line);
    try field(&j, "steps", session.steps);
    try field(&j, "now", s.now);
    try field(&j, "acting", s.acting);

    try j.objectField("config");
    try j.beginObject();
    try field(&j, "protocol", c.protocol);
    try field(&j, "cpus", c.cpus);
    try field(&j, "dmas", c.dmas);
    try field(&j, "line", c.line);
    try field(&j, "filter", c.filter);
    try field(&j, "inclusive", c.inclusive and c.shared_llc);
    try field(&j, "shared_llc", c.shared_llc);
    try field(&j, "dma_allocate", c.dma_allocate);
    try field(&j, "latency", c.latency);
    try field(&j, "memory", system.memory_bytes);
    try field(&j, "translate", c.translate);
    try field(&j, "tlb", c.tlb);
    try field(&j, "walk_cache", c.walk_cache);
    try field(&j, "walk_race", c.walk_race);
    try j.objectField("l1");
    try shape(&j, c.l1Geometry(), c.l1.policy);
    try j.objectField("llc");
    try shape(&j, c.llcGeometry(), c.llc.policy);
    try j.endObject();

    try j.objectField("masters");
    try j.beginArray();
    for (s.masters[0..c.masters()], 0..) |m, i| {
        try j.beginObject();
        const cpu = i < c.cpus;
        try j.objectField("name");
        try j.print("\"{s}{d}\"", .{ if (cpu) "cpu" else "dma", if (cpu) i else i - c.cpus });
        try field(&j, "cpu", cpu);
        try field(&j, "phase", m.phase);
        try field(&j, "request", if (m.phase == .finished or m.phase == .l1_lookup) null else m.request);
        try field(&j, "addr", m.addr);
        try field(&j, "due", m.due);
        try field(&j, "blocked", m.blocked);
        try field(&j, "waits_for", if (m.blocked == .line) m.waits_for else null);
        try field(&j, "owns", m.owns);
        try field(&j, "line", if (m.work) |w| s.work[w].line else 0);
        const translated = s.translated(@intCast(i));
        try field(&j, "translated", translated);
        try field(&j, "va", if (translated and m.phase != .finished) m.va else null);
        try j.objectField("walk");
        if (m.walk) |w| try j.write(.{ .level = w.level, .table = w.table }) else try j.write(null);
        try j.objectField("victim");
        if (m.victim) |v| try j.write(.{ .addr = v.addr, .state = v.state, .taken = v.taken }) else try j.write(null);
        try field(&j, "counters", m.counters);
        try j.endObject();
    }
    try j.endArray();

    try j.objectField("l1s");
    try j.beginArray();
    for (s.l1s[0..c.cpus]) |*l1| {
        try j.beginArray();
        try lines(&j, s, system.LineState, l1);
        try j.endArray();
    }
    try j.endArray();

    try j.objectField("llc");
    try j.beginArray();
    try lines(&j, s, system.LlcLine, &s.llc);
    try j.endArray();

    try field(&j, "totals", s.totals);

    try j.objectField("translation");
    if (c.translate) try translationState(&j, s) else try j.write(null);

    // The line the step was about, as memory holds it and as it should be.
    try j.objectField("focus");
    if (focusOf(s)) |_| {
        // A back-invalidation is the news of its step, not the line that
        // caused it.
        var about: ?u32 = null;
        for (s.trace.slice()) |n| {
            if (about == null and n.kind.physical()) about = n.addr;
            if (n.kind == .back_invalidate) about = n.addr;
        }
        const line = s.lineOf(about.?);
        try j.beginObject();
        try field(&j, "addr", line);
        try j.objectField("memory");
        try hex(&j, s.memory[line..][0..c.line]);
        try j.objectField("latest");
        try hex(&j, s.latest[line..][0..c.line]);
        try field(&j, "sharers", s.sharers[line / c.line]);
        try j.endObject();
    } else try j.write(null);

    try j.objectField("notes");
    try j.write(s.trace.slice());
    try j.endObject();
}

/// Whether a step touched a physical line for the page to follow.
fn focusOf(s: *const system.System) ?u32 {
    for (s.trace.slice()) |n| if (n.kind.physical()) return n.addr;
    return null;
}

/// The tables as the latest data has them, what each TLB and walk cache
/// holds, and what the SMMU has recorded.
fn translationState(j: *Json, s: *const system.System) Json.Error!void {
    try j.beginObject();
    try j.objectField("tables");
    try j.beginArray();
    for (s.tables.slice()) |t| {
        try j.beginObject();
        try field(j, "addr", t.addr);
        try field(j, "level", t.level);
        try field(j, "io", t.io);
        try field(j, "va", t.va);
        try j.objectField("entries");
        try j.beginArray();
        for (0..translation.entries_per_table) |e| {
            const at = t.addr + @as(u32, @intCast(e)) * translation.descriptor_bytes;
            const d = std.mem.readInt(u64, s.latest[at..][0..8], .little);
            const was = std.mem.readInt(u64, s.memory[at..][0..8], .little);
            if (d == 0 and was == 0) continue;
            try j.write(.{ .index = e, .desc = d, .addr = at, .memory = was });
        }
        try j.endArray();
        try j.endObject();
    }
    try j.endArray();
    try j.objectField("mmus");
    try j.beginArray();
    for (s.mmus[0..s.config.cpus]) |*mmu| try unit(j, s, mmu, .cpus);
    try j.endArray();
    try j.objectField("smmu");
    try unit(j, s, &s.smmu, .smmu);
    try field(j, "events", s.events[0..s.event_count]);
    try j.objectField("pending");
    try j.write(.{ .cpus = s.pending[0][0..s.pending_len[0]], .smmu = s.pending[1][0..s.pending_len[1]] });
    try field(j, "own_io", s.tables.ownIo());
    try j.endObject();
}

fn unit(j: *Json, s: *const system.System, mmu: *const translation.Mmu, d: system.Domain) Json.Error!void {
    try j.beginObject();
    try j.objectField("tlb");
    try j.beginArray();
    const entries = mmu.tlb.store.slice();
    var oldest: ?usize = null;
    var full = true;
    for (entries, 0..) |e, i| {
        if (!e.valid) full = false else if (oldest == null or e.used < entries[oldest.?].used) oldest = i;
    }
    for (entries, 0..) |e, i| {
        if (!e.valid) continue;
        try j.write(.{ .slot = i, .va = e.va, .pa = e.pa, .read_only = e.read_only, .current = s.agrees(d, e.va, e.pa, e.read_only), .next = full and oldest == i });
    }
    try j.endArray();
    try j.objectField("walks");
    try j.beginArray();
    for (mmu.walks.store.slice()) |e| {
        if (!e.valid) continue;
        try j.write(.{ .level = e.level, .va = e.va, .table = e.table });
    }
    try j.endArray();
    try j.endObject();
}

fn shape(j: *Json, g: geometry.Geometry, policy: anytype) Json.Error!void {
    try j.write(.{
        .bytes = g.bytes,
        .ways = g.ways,
        .sets = g.sets(),
        .policy = policy,
        .offset_bits = g.offsetBits(),
        .set_bits = g.setBits(),
        .tag_bits = g.tagBits(),
    });
}

fn lines(j: *Json, s: *const system.System, comptime State: type, ca: *const cache.Cache(State)) Json.Error!void {
    const g = ca.geo;
    for (0..g.lines()) |i| {
        const st = ca.states[i];
        if (!st.valid()) continue;
        const slot: cache.Slot = .{ .set = @intCast(i / g.ways), .way = @intCast(i % g.ways) };
        const order = ca.order[slot.set];
        const line = ca.lineAddress(slot);
        try j.beginObject();
        try field(j, "set", slot.set);
        try field(j, "way", slot.way);
        try field(j, "addr", line);
        try field(j, "tag", ca.tags[i]);
        if (State == system.LineState) {
            try field(j, "state", st);
        } else {
            try field(j, "dirty", st.dirty);
            try field(j, "sharers", s.sharers[line / s.config.line]);
        }
        // Its place in use order, 0 the least recent; and whether a miss in a
        // full set would take this way.
        try field(j, "age", order.rank[slot.way]);
        try field(j, "next", order.victim(ca.policy, g.ways) == slot.way);
        // Whether the copy is older than the latest data. The bytes
        // themselves are sent only for the step's line, in focus: a copy of
        // every line at every step would make a long run tens of megabytes.
        try field(j, "behind", !std.mem.eql(u8, ca.data[i * g.line ..][0..g.line], s.latest[line..][0..g.line]));
        try j.endObject();
    }
}

fn hex(j: *Json, bytes: []const u8) Json.Error!void {
    try j.beginWriteRaw();
    try j.writer.writeByte('"');
    for (bytes) |b| try j.writer.print("{x:0>2}", .{b});
    try j.writer.writeByte('"');
    j.endWriteRaw();
}

fn field(j: *Json, name: []const u8, value: anytype) Json.Error!void {
    try j.objectField(name);
    try j.write(value);
}
