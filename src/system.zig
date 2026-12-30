// SPDX-License-Identifier: MIT

//! The memory system: up to eight masters, a private L1 for each CPU, the
//! shared LLC where every request for a line is ordered, and memory.
//!
//! A step is one event at one place: an L1 lookup, a request reaching the
//! LLC, one snoop answered, memory replying, the requester receiving its
//! line. There is no event queue. Each master records when its next event
//! is due, and a step takes the earliest, the lower-numbered master first on
//! a tie, so a run comes out the same every time.

const std = @import("std");
const cache = @import("cache.zig");
const geometry = @import("geometry.zig");
const replacement = @import("replacement.zig");
const trace = @import("trace.zig");

pub const LineState = trace.LineState;
pub const Request = trace.Request;
pub const Snoop = trace.Snoop;
pub const Protocol = trace.Protocol;

pub const max_masters = 8;
pub const max_cpus = 4;
pub const memory_bytes = 256 * 1024;
pub const max_work = 256;
const max_memory_lines = memory_bytes / geometry.min_line;
const max_line = geometry.max_line;

/// What the LLC keeps of a line. Which L1s hold it is the snoop filter's.
pub const LlcLine = struct {
    present: bool = false,
    dirty: bool = false,

    pub const invalid: LlcLine = .{};

    pub fn valid(s: LlcLine) bool {
        return s.present;
    }
};

pub const L1 = cache.Cache(LineState);
pub const Llc = cache.Cache(LlcLine);

/// Ticks each part takes.
pub const Latency = struct {
    l1: u32 = 1,
    /// Between a master and the LLC, either way.
    hop: u32 = 2,
    llc: u32 = 4,
    /// A snoop sent and answered.
    snoop: u32 = 6,
    memory: u32 = 20,
};

pub const CacheConfig = struct {
    bytes: u32,
    ways: u32,
    policy: replacement.Policy = .lru,
};

pub const Config = struct {
    protocol: Protocol = .mesi,
    cpus: u32 = 2,
    dmas: u32 = 0,
    /// One line size for the whole system.
    line: u32 = 64,
    l1: CacheConfig = .{ .bytes = 1024, .ways = 2 },
    llc: CacheConfig = .{ .bytes = 8192, .ways = 4 },
    filter: bool = true,
    inclusive: bool = true,
    /// Whether a DMA write leaves its line in the LLC or sends it to memory.
    dma_allocate: bool = false,
    /// With no shared cache, the home only orders requests and tracks
    /// copies; data comes from an L1 or from memory, and dirty data given up
    /// goes to memory.
    shared_llc: bool = true,
    latency: Latency = .{},

    pub fn masters(c: Config) u32 {
        return c.cpus + c.dmas;
    }

    pub fn l1Geometry(c: Config) geometry.Geometry {
        return .{ .bytes = c.l1.bytes, .line = c.line, .ways = c.l1.ways };
    }

    pub fn llcGeometry(c: Config) geometry.Geometry {
        return .{ .bytes = c.llc.bytes, .line = c.line, .ways = c.llc.ways };
    }
};

pub const Op = enum { load, store, wait, dma_read, dma_write };

/// One statement for one master.
pub const Work = struct {
    master: u8,
    /// The program line, for the page to point at.
    line: u32,
    op: Op,
    addr: u32 = 0,
    /// Stored, or written by a DMA engine into every word.
    value: u32 = 0,
    /// Bytes of a DMA transfer, or ticks of a wait.
    len: u32 = 0,
    repeat: u32 = 1,
    stride: u32 = 0,
};

pub const Phase = enum {
    /// Looking up its own L1.
    l1_lookup,
    /// A write back or evict on its way to the LLC.
    victim,
    /// A request on its way to the LLC.
    request,
    /// At the LLC: the lookup, and what it decides.
    home,
    snoop,
    memory,
    /// The answer on its way back.
    reply,
    finished,
};

pub const Blocked = enum { no, line, way };

/// A line pushed out of an L1, between leaving it and reaching the LLC.
pub const Victim = struct {
    addr: u32,
    state: LineState,
    data: [max_line]u8,
    /// A snoop reached it first and took what the LLC needed.
    taken: bool = false,
};

pub const Counters = struct {
    hits: u32 = 0,
    misses: u32 = 0,
    upgrades: u32 = 0,
    write_backs: u32 = 0,
    /// Snoops this CPU's L1 received, and of those, how many found nothing.
    snooped: u32 = 0,
    snooped_empty: u32 = 0,
    back_invalidated: u32 = 0,
    waits: u32 = 0,
    done: u32 = 0,
};

pub const Totals = struct {
    llc_hits: u32 = 0,
    llc_misses: u32 = 0,
    snoops: u32 = 0,
    snoops_empty: u32 = 0,
    snoops_skipped: u32 = 0,
    back_invalidations: u32 = 0,
    memory_reads: u32 = 0,
    memory_writes: u32 = 0,
    upgrades_lost: u32 = 0,
    stale_write_backs: u32 = 0,
    /// Snoops whose data went straight to the requester.
    forwards: u32 = 0,
    wrong: u32 = 0,
};

pub const Master = struct {
    phase: Phase = .finished,
    due: u64 = 0,
    /// The next statement of the program to look at for this master.
    cursor: u32 = 0,
    work: ?u32 = null,
    /// Repetitions, or lines of a DMA transfer, already done.
    done: u32 = 0,
    /// The word a CPU loads or stores, or the line a DMA engine moves.
    addr: u32 = 0,
    request: Request = .read_shared,
    victim: ?Victim = null,
    blocked: Blocked = .no,
    /// When it started waiting, so waiters are served in arrival order.
    since: u64 = 0,
    /// The line this master's request holds at the LLC.
    owns: ?u32 = null,
    /// The line a blocked request waits for.
    waits_for: u32 = 0,
    snoops: u8 = 0,
    snoop: Snoop = .share,
    data: [max_line]u8 = undefined,
    have_data: bool = false,
    llc_slot: ?cache.Slot = null,
    /// The LLC way was taken by this request and holds no data yet.
    llc_fresh: bool = false,
    /// What a DMA read must return: the line as it stood when the L1 with a
    /// copy was snooped, or when the snoops were done if none had one. That
    /// L1 keeps its copy and may store to it after, and the read is right to
    /// miss the store.
    want: [max_line]u8 = undefined,
    wanted: bool = false,
    /// A snoop's dirty data went to memory, to be told after the snoop.
    spilled: bool = false,
    counters: Counters = .{},
};

pub const System = struct {
    config: Config,
    now: u64,
    l1s: [max_cpus]L1,
    llc: Llc,
    memory: [memory_bytes]u8,
    /// What every byte would hold if each store and DMA write took effect
    /// the moment it completed. A load that disagrees is a model bug.
    latest: [memory_bytes]u8,
    /// Which L1s may hold each line: the snoop filter. It is exact, and as
    /// large as memory, so it never has to evict.
    sharers: [max_memory_lines]u8,
    masters: [max_masters]Master,
    work: [max_work]Work,
    work_count: u32,
    totals: Totals,
    trace: trace.Trace,
    /// The master whose event the last step was, and its program line.
    acting: ?u8,
    acting_line: u32,

    pub fn reset(s: *System, config: Config, work: []const Work) void {
        s.config = config;
        s.now = 0;
        for (s.l1s[0..config.cpus]) |*l| l.reset(config.l1Geometry(), config.l1.policy);
        s.llc.reset(config.llcGeometry(), config.llc.policy);
        // Every word starts as its own address, so that a load shows where
        // its data came from.
        var at: u32 = 0;
        while (at < memory_bytes) : (at += 4) std.mem.writeInt(u32, s.memory[at..][0..4], at, .little);
        @memcpy(&s.latest, &s.memory);
        @memset(&s.sharers, 0);
        @memcpy(s.work[0..work.len], work);
        s.work_count = @intCast(work.len);
        s.totals = .{};
        s.trace.clear();
        s.acting = null;
        s.acting_line = 0;
        for (&s.masters, 0..) |*m, i| {
            m.* = .{};
            if (i < config.masters()) s.begin(@intCast(i), 0);
        }
    }

    pub fn isCpu(s: *const System, m: u32) bool {
        return m < s.config.cpus;
    }

    pub fn lineOf(s: *const System, addr: u32) u32 {
        return addr & ~(s.config.line - 1);
    }

    /// Runs one event. False when every master has finished, or when the
    /// ones left all wait, which would be a model bug.
    pub fn step(s: *System) bool {
        s.trace.clear();
        const m = s.next() orelse return false;
        s.acting = m;
        s.acting_line = s.work[s.masters[m].work.?].line;
        s.now = s.masters[m].due;
        switch (s.masters[m].phase) {
            .l1_lookup => s.lookUp(m),
            .victim => s.victimArrives(m),
            .request => s.requestArrives(m),
            .home => s.home(m),
            .snoop => s.snoopOne(m),
            .memory => s.memoryReplies(m),
            .reply => s.replyArrives(m),
            .finished => unreachable,
        }
        return true;
    }

    pub fn finished(s: *const System) bool {
        for (s.masters[0..s.config.masters()]) |m| if (m.phase != .finished) return false;
        return true;
    }

    fn next(s: *const System) ?u8 {
        var best: ?u8 = null;
        for (s.masters[0..s.config.masters()], 0..) |m, i| {
            if (m.phase == .finished or m.blocked != .no) continue;
            if (best == null or m.due < s.masters[best.?].due) best = @intCast(i);
        }
        return best;
    }

    fn note(s: *System, n: trace.Note) void {
        s.trace.add(n);
    }

    // The program, statement by statement.

    /// Moves a master on to its next statement, waits included.
    fn begin(s: *System, m: u8, from: u64) void {
        const mm = &s.masters[m];
        var t = from;
        while (mm.cursor < s.work_count) : (mm.cursor += 1) {
            const w = s.work[mm.cursor];
            if (w.master != m) continue;
            if (w.op == .wait) {
                t += w.len;
                continue;
            }
            mm.work = mm.cursor;
            mm.done = 0;
            s.start(m, t);
            return;
        }
        mm.work = null;
        mm.phase = .finished;
        if (from > 0) s.note(.{ .kind = .finished, .master = m });
    }

    fn start(s: *System, m: u8, t: u64) void {
        const mm = &s.masters[m];
        const w = s.work[mm.work.?];
        mm.have_data = false;
        mm.llc_slot = null;
        mm.llc_fresh = false;
        mm.wanted = false;
        mm.snoops = 0;
        if (s.isCpu(m)) {
            mm.addr = w.addr + mm.done * w.stride;
            mm.phase = .l1_lookup;
            mm.due = t + s.config.latency.l1;
        } else {
            mm.addr = s.lineOf(w.addr) + mm.done * s.config.line;
            mm.request = if (w.op == .dma_read) .dma_read else .dma_write;
            mm.phase = .request;
            mm.due = t + s.config.latency.hop;
        }
    }

    fn lines(s: *const System, w: Work) u32 {
        const first = s.lineOf(w.addr);
        const last = s.lineOf(w.addr + w.len - 1);
        return (last - first) / s.config.line + 1;
    }

    fn finish(s: *System, m: u8) void {
        const mm = &s.masters[m];
        const w = s.work[mm.work.?];
        mm.done += 1;
        const total = if (s.isCpu(m)) w.repeat else s.lines(w);
        if (mm.done < total) return s.start(m, s.now);
        mm.counters.done += 1;
        mm.cursor += 1;
        s.begin(m, s.now);
    }

    // The CPU side.

    fn lookUp(s: *System, m: u8) void {
        const mm = &s.masters[m];
        const w = s.work[mm.work.?];
        const l1 = &s.l1s[m];
        const g = l1.geo;
        const set = g.set(mm.addr);
        if (l1.find(mm.addr)) |slot| {
            const st = l1.state(slot);
            if (w.op == .load or st.writable()) {
                l1.use(slot);
                mm.counters.hits += 1;
                const to: LineState = if (w.op == .store) .modified else st;
                s.note(.{ .kind = .l1_hit, .master = m, .addr = mm.addr, .set = set, .way = slot.way, .from = st, .to = to });
                l1.setState(slot, to);
                s.complete(m, slot);
                return s.finish(m);
            }
            mm.request = .upgrade;
            mm.counters.upgrades += 1;
            s.note(.{ .kind = .l1_miss, .master = m, .addr = mm.addr, .set = set, .way = slot.way, .from = st, .request = .upgrade });
        } else {
            mm.request = if (w.op == .load) .read_shared else .read_unique;
            mm.counters.misses += 1;
            s.note(.{ .kind = .l1_miss, .master = m, .addr = mm.addr, .set = set, .from = .invalid, .request = mm.request });
            const slot = l1.place(mm.addr);
            const st = l1.state(slot);
            if (st.valid()) {
                var v: Victim = .{ .addr = l1.lineAddress(slot), .state = st, .data = undefined };
                @memcpy(v.data[0..s.config.line], l1.bytes(slot));
                mm.victim = v;
                l1.drop(slot);
                s.note(.{ .kind = .l1_victim, .master = m, .addr = v.addr, .set = slot.set, .way = slot.way, .from = st, .to = .invalid, .dirty = st.dirty(), .request = if (st.dirty()) .write_back else .evict });
            }
        }
        mm.phase = if (mm.victim != null) .victim else .request;
        mm.due = s.now + s.config.latency.hop;
    }

    /// The load or store itself, on a line the L1 now holds with the
    /// permission it needs.
    fn complete(s: *System, m: u8, slot: cache.Slot) void {
        const mm = &s.masters[m];
        const w = s.work[mm.work.?];
        const l1 = &s.l1s[m];
        const at = l1.geo.offset(mm.addr);
        const bytes = l1.bytes(slot)[at..][0..4];
        if (w.op == .store) {
            std.mem.writeInt(u32, bytes, w.value, .little);
            std.mem.writeInt(u32, s.latest[mm.addr..][0..4], w.value, .little);
            s.note(.{ .kind = .store_done, .master = m, .addr = mm.addr, .value = w.value, .to = l1.state(slot) });
        } else {
            const value = std.mem.readInt(u32, bytes, .little);
            const wrong = value != std.mem.readInt(u32, s.latest[mm.addr..][0..4], .little);
            if (wrong) s.totals.wrong += 1;
            s.note(.{ .kind = .load_done, .master = m, .addr = mm.addr, .value = value, .wrong = wrong, .to = l1.state(slot) });
        }
    }

    // At the LLC.

    fn busy(s: *const System, line: u32, except: u8) ?u8 {
        for (s.masters[0..s.config.masters()], 0..) |m, i| {
            if (i != except and m.owns != null and m.owns.? == line) return @intCast(i);
        }
        return null;
    }

    /// Takes the line at the LLC, or joins the wait for it.
    fn hold(s: *System, m: u8, line: u32, request: Request) bool {
        const mm = &s.masters[m];
        if (mm.owns != null and mm.owns.? == line) return true;
        if (s.busy(line, m)) |other| {
            mm.blocked = .line;
            mm.since = s.now;
            mm.counters.waits += 1;
            mm.waits_for = line;
            s.note(.{ .kind = .waits, .master = m, .target = other, .addr = line, .request = request });
            return false;
        }
        mm.owns = line;
        return true;
    }

    /// Lets go of a line, and gives it to whoever has waited longest.
    fn release(s: *System, m: u8) void {
        const line = s.masters[m].owns orelse return;
        s.masters[m].owns = null;
        var best: ?u8 = null;
        for (s.masters[0..s.config.masters()], 0..) |w, i| {
            if (w.blocked != .line or w.waits_for != line) continue;
            if (best == null or w.since < s.masters[best.?].since) best = @intCast(i);
        }
        if (best) |b| {
            const bm = &s.masters[b];
            bm.blocked = .no;
            bm.owns = line;
            bm.due = s.now;
        }
        // A request waiting for a way of its set tries again.
        for (s.masters[0..s.config.masters()]) |*w| {
            if (w.blocked == .way) {
                w.blocked = .no;
                w.due = s.now;
            }
        }
    }

    fn sharerBits(s: *System, line: u32) *u8 {
        return &s.sharers[line / s.config.line];
    }

    fn victimArrives(s: *System, m: u8) void {
        const mm = &s.masters[m];
        const v = &mm.victim.?;
        if (!s.hold(m, v.addr, if (v.state.dirty()) .write_back else .evict)) return;
        const bit = @as(u8, 1) << @intCast(m);
        if (v.taken) {
            s.totals.stale_write_backs += 1;
            s.note(.{ .kind = .write_back_stale, .master = m, .addr = v.addr, .request = if (v.state.dirty()) .write_back else .evict });
        } else if (v.state.dirty()) {
            mm.counters.write_backs += 1;
            s.sharerBits(v.addr).* &= ~bit;
            if (s.llc.find(v.addr)) |slot| {
                @memcpy(s.llc.bytes(slot), v.data[0..s.config.line]);
                s.llc.setState(slot, .{ .present = true, .dirty = true });
                s.note(.{ .kind = .write_back_arrived, .master = m, .addr = v.addr, .set = slot.set, .way = slot.way, .dirty = true });
            } else {
                @memcpy(s.memory[v.addr..][0..s.config.line], v.data[0..s.config.line]);
                s.totals.memory_writes += 1;
                s.note(.{ .kind = .write_back_arrived, .master = m, .addr = v.addr, .dirty = true });
                s.note(.{ .kind = .memory_write, .master = m, .addr = v.addr });
            }
        } else {
            s.sharerBits(v.addr).* &= ~bit;
            s.note(.{ .kind = .evict_arrived, .master = m, .addr = v.addr });
        }
        mm.victim = null;
        s.release(m);
        mm.phase = .request;
        mm.due = s.now;
    }

    fn requestArrives(s: *System, m: u8) void {
        const mm = &s.masters[m];
        const line = s.lineOf(mm.addr);
        if (!s.hold(m, line, mm.request)) return;
        s.note(.{ .kind = .accepted, .master = m, .addr = line, .request = mm.request });
        mm.phase = .home;
        mm.due = s.now + s.config.latency.llc;
    }

    /// The way an LLC miss takes: an empty one, else the policy's victim,
    /// else the oldest way no request in progress holds.
    fn llcPlace(s: *System, line: u32) ?cache.Slot {
        const g = s.llc.geo;
        const set = g.set(line);
        for (0..g.ways) |w| {
            const slot: cache.Slot = .{ .set = set, .way = @intCast(w) };
            if (!s.llc.state(slot).valid()) return slot;
        }
        const v: cache.Slot = .{ .set = set, .way = s.llc.order[set].victim(s.llc.policy, g.ways) };
        if (s.busy(s.llc.lineAddress(v), max_masters) == null) return v;
        for (0..g.ways) |r| {
            for (0..g.ways) |w| {
                if (s.llc.order[set].rank[w] != r) continue;
                const slot: cache.Slot = .{ .set = set, .way = @intCast(w) };
                if (s.busy(s.llc.lineAddress(slot), max_masters) == null) return slot;
            }
        }
        return null;
    }

    fn evictLlc(s: *System, m: u8, slot: cache.Slot) void {
        const st = s.llc.state(slot);
        if (!st.valid()) return;
        const line = s.llc.lineAddress(slot);
        const n = s.config.line;
        s.note(.{ .kind = .llc_victim, .master = m, .addr = line, .set = slot.set, .way = slot.way, .dirty = st.dirty });
        if (st.dirty) {
            @memcpy(s.memory[line..][0..n], s.llc.bytes(slot));
            s.totals.memory_writes += 1;
            s.note(.{ .kind = .memory_write, .master = m, .addr = line });
        }
        if (s.config.inclusive and s.config.shared_llc) {
            const bits = s.sharerBits(line);
            for (0..s.config.cpus) |c| {
                const cpu: u8 = @intCast(c);
                if (bits.* & (@as(u8, 1) << @intCast(cpu)) == 0) continue;
                const l1 = &s.l1s[cpu];
                var from: LineState = .invalid;
                var data: ?[]const u8 = null;
                var found: trace.Found = .nowhere;
                if (l1.find(line)) |ls| {
                    from = l1.state(ls);
                    if (from.dirty()) data = l1.bytes(ls);
                    l1.drop(ls);
                    found = .l1;
                } else if (s.masters[cpu].victim) |*v| {
                    if (v.addr == line and !v.taken) {
                        from = v.state;
                        if (from.dirty()) data = v.data[0..n];
                        v.taken = true;
                        found = .write_back;
                    }
                }
                if (data) |d| {
                    @memcpy(s.memory[line..][0..n], d);
                    s.totals.memory_writes += 1;
                }
                s.masters[cpu].counters.back_invalidated += 1;
                s.totals.back_invalidations += 1;
                s.note(.{ .kind = .back_invalidate, .master = m, .target = cpu, .addr = line, .from = from, .to = .invalid, .dirty = data != null, .found = found });
            }
            bits.* = 0;
        }
        s.llc.drop(slot);
    }

    fn home(s: *System, m: u8) void {
        const mm = &s.masters[m];
        const line = s.lineOf(mm.addr);
        const bits = s.sharerBits(line).*;
        const own: u8 = if (s.isCpu(m)) @as(u8, 1) << @intCast(m) else 0;
        if (mm.request == .upgrade and bits & own == 0) {
            s.totals.upgrades_lost += 1;
            s.note(.{ .kind = .upgrade_lost, .master = m, .addr = line, .request = .read_unique });
            mm.request = .read_unique;
        }
        const g = s.llc.geo;
        if (s.llc.find(line)) |slot| {
            s.llc.use(slot);
            s.totals.llc_hits += 1;
            mm.llc_slot = slot;
            if (mm.request != .upgrade and mm.request != .dma_write) {
                @memcpy(mm.data[0..s.config.line], s.llc.bytes(slot));
                mm.have_data = true;
            }
            s.note(.{ .kind = .llc_hit, .master = m, .addr = line, .set = slot.set, .way = slot.way, .dirty = s.llc.state(slot).dirty });
        } else {
            const allocates = s.config.shared_llc and switch (mm.request) {
                .read_shared, .read_unique => true,
                .dma_write => s.config.dma_allocate,
                else => false,
            };
            if (allocates) {
                const slot = s.llcPlace(line) orelse {
                    mm.blocked = .way;
                    s.note(.{ .kind = .way_waits, .master = m, .addr = line, .set = g.set(line) });
                    return;
                };
                s.totals.llc_misses += 1;
                s.note(.{ .kind = .llc_miss, .master = m, .addr = line, .set = slot.set, .way = slot.way });
                s.evictLlc(m, slot);
                const zero: [max_line]u8 = @splat(0);
                s.llc.fill(slot, line, .{ .present = true }, zero[0..s.config.line]);
                mm.llc_slot = slot;
                mm.llc_fresh = true;
            } else {
                s.totals.llc_misses += 1;
                s.note(.{ .kind = .llc_miss, .master = m, .addr = line, .set = g.set(line) });
            }
        }
        // Who is snooped.
        const cpus: u8 = @intCast((@as(u32, 1) << @intCast(s.config.cpus)) - 1);
        const others = cpus & ~own;
        var targets: u8 = if (s.config.filter) bits & others else others;
        mm.snoop = switch (mm.request) {
            .read_shared => .share,
            .dma_read => .read,
            else => .invalidate,
        };
        // A read needs only the copy that answers for the line, if one does:
        // the filter, like a directory, records which that is. Shared copies
        // are clean and are left alone.
        if (s.config.filter and mm.snoop != .invalidate) {
            const answer = s.answering(line, m);
            const asked: u8 = if (answer) |a| @as(u8, 1) << @intCast(a) else 0;
            const spared = @popCount(targets & ~asked);
            if (spared > 0) {
                s.totals.snoops_skipped += spared;
                s.note(.{ .kind = .snoop_skipped, .master = m, .addr = line, .snoop = mm.snoop, .value = spared, .target = answer });
            }
            targets = asked;
        }
        mm.snoops = targets;
        if (targets != 0) {
            mm.phase = .snoop;
            mm.due = s.now + s.config.latency.snoop;
        } else s.afterSnoops(m);
    }

    fn snoopOne(s: *System, m: u8) void {
        const mm = &s.masters[m];
        const line = s.lineOf(mm.addr);
        const n = s.config.line;
        const cpu: u8 = @ctz(mm.snoops);
        mm.snoops &= mm.snoops - 1;
        const bit = @as(u8, 1) << @intCast(cpu);
        const bits = s.sharerBits(line);
        const l1 = &s.l1s[cpu];
        var from: LineState = .invalid;
        var to: LineState = .invalid;
        var data: ?[]const u8 = null;
        var found: trace.Found = .nowhere;
        var forwarded = false;
        if (l1.find(line)) |slot| {
            found = .l1;
            from = l1.state(slot);
            to = s.afterSnoop(from);
            // The data is copied before the copy is dropped.
            if (s.gives(from)) {
                data = l1.bytes(slot);
                forwarded = s.gave(m, l1.bytes(slot), from, to);
            }
            if (to == .invalid) {
                l1.drop(slot);
                bits.* &= ~bit;
            } else l1.setState(slot, to);
        } else if (s.masters[cpu].victim) |*v| {
            if (v.addr == line and !v.taken) {
                found = .write_back;
                from = v.state;
                // A line on its way out keeps no copy, whatever the snoop.
                to = if (mm.snoop == .read) from else .invalid;
                if (s.gives(from)) {
                    data = v.data[0..n];
                    forwarded = s.gave(m, v.data[0..n], from, .invalid);
                }
                if (mm.snoop != .read) {
                    v.taken = true;
                    bits.* &= ~bit;
                }
            }
        }
        if (forwarded) s.totals.forwards += 1;
        if (mm.request == .dma_read and found == .l1) s.snapshot(m);
        s.masters[cpu].counters.snooped += 1;
        s.totals.snoops += 1;
        if (found == .nowhere) {
            s.masters[cpu].counters.snooped_empty += 1;
            s.totals.snoops_empty += 1;
        }
        s.note(.{ .kind = .snoop, .master = m, .target = cpu, .addr = line, .snoop = mm.snoop, .from = from, .to = to, .dirty = data != null and from.dirty(), .forwarded = forwarded, .found = found });
        if (mm.spilled) {
            mm.spilled = false;
            s.note(.{ .kind = .memory_write, .master = m, .addr = line });
        }
        if (mm.snoops != 0) {
            mm.due = s.now + s.config.latency.snoop;
            return;
        }
        s.afterSnoops(m);
    }

    fn snapshot(s: *System, m: u8) void {
        const mm = &s.masters[m];
        const line = s.lineOf(mm.addr);
        @memcpy(mm.want[0..s.config.line], s.latest[line..][0..s.config.line]);
        mm.wanted = true;
    }

    /// Dirty data with no LLC way to go to, written to memory.
    fn spill(s: *System, m: u8, d: []const u8) void {
        const line = s.lineOf(s.masters[m].addr);
        @memcpy(s.memory[line..][0..s.config.line], d);
        s.totals.memory_writes += 1;
        s.masters[m].spilled = true;
    }

    /// What a snoop leaves of a copy, under the protocol in use.
    fn afterSnoop(s: *const System, from: LineState) LineState {
        const mm = s.masters[s.acting.?];
        return switch (mm.snoop) {
            .invalidate => .invalid,
            .read => from,
            // MOESI keeps a dirty line dirty and shared: the Owned copy
            // answers the next reader too, and nothing is written back.
            .share => if (s.config.protocol == .moesi and from.dirty()) .owned else .shared,
        };
    }

    /// Whether a snooped copy hands over its data: a dirty one always, and
    /// under MESIF a clean one that answers, so that a read need not go to
    /// memory for a line the LLC has dropped.
    fn gives(s: *const System, from: LineState) bool {
        return from.dirty() or (s.config.protocol == .mesif and from.answers());
    }

    /// Takes a snoop's data. Returns whether it went straight to the
    /// requester, leaving the LLC's copy as it was.
    fn gave(s: *System, m: u8, d: []const u8, from: LineState, to: LineState) bool {
        const mm = &s.masters[m];
        const n = s.config.line;
        // A DMA write replaces the line, and an upgrade already has it: of
        // the data, only a dirty copy's matters, and only to the LLC.
        if (mm.request == .dma_write) return false;
        if (mm.request == .upgrade) {
            if (from.dirty()) if (mm.llc_slot) |slot| {
                @memcpy(s.llc.bytes(slot), d);
                s.llc.setState(slot, .{ .present = true, .dirty = true });
            } else s.spill(m, d);
            return false;
        }
        @memcpy(mm.data[0..n], d);
        mm.have_data = true;
        // A DMA read leaves every copy as it was, the LLC's too.
        if (mm.request == .dma_read) return true;
        const slot = mm.llc_slot orelse {
            // No LLC way to keep dirty data in: if the copy that gave it
            // stops answering for the line, memory must take it.
            if (from.dirty() and to != .owned) s.spill(m, d);
            return true;
        };
        if (from.dirty() and to != .owned) {
            // The dirty data is now the LLC's to keep.
            @memcpy(s.llc.bytes(slot), d);
            s.llc.setState(slot, .{ .present = true, .dirty = true });
            return false;
        }
        // An LLC way this request has only just taken gets the data, clean:
        // the copy that answered stays responsible for it.
        if (mm.llc_fresh) @memcpy(s.llc.bytes(slot), d);
        return true;
    }

    fn afterSnoops(s: *System, m: u8) void {
        const mm = &s.masters[m];
        const line = s.lineOf(mm.addr);
        if (mm.request == .dma_read and !mm.wanted) s.snapshot(m);
        if (mm.request == .dma_write) {
            s.sharerBits(line).* = 0;
            if (s.config.dma_allocate) {
                const slot = mm.llc_slot.?;
                s.dmaFill(m, s.llc.bytes(slot));
                s.llc.setState(slot, .{ .present = true, .dirty = true });
                s.note(.{ .kind = .llc_write, .master = m, .addr = line, .set = slot.set, .way = slot.way, .dirty = true });
                mm.phase = .reply;
                mm.due = s.now + s.config.latency.hop;
            } else {
                mm.phase = .memory;
                mm.due = s.now + s.config.latency.memory;
            }
            return;
        }
        const needs = mm.request != .upgrade and !mm.have_data;
        mm.phase = if (needs) .memory else .reply;
        mm.due = s.now + if (needs) s.config.latency.memory else s.config.latency.hop;
    }

    fn dmaFill(s: *System, m: u8, into: []u8) void {
        const w = s.work[s.masters[m].work.?];
        var i: usize = 0;
        while (i < into.len) : (i += 4) std.mem.writeInt(u32, into[i..][0..4], w.value, .little);
        const line = s.lineOf(s.masters[m].addr);
        @memcpy(s.latest[line..][0..into.len], into);
    }

    fn memoryReplies(s: *System, m: u8) void {
        const mm = &s.masters[m];
        const line = s.lineOf(mm.addr);
        const n = s.config.line;
        if (mm.request == .dma_write) {
            s.dmaFill(m, s.memory[line..][0..n]);
            s.totals.memory_writes += 1;
            s.note(.{ .kind = .memory_write, .master = m, .addr = line });
            // The LLC's copy, if it had one, is now out of date.
            if (s.llc.find(line)) |slot| {
                s.note(.{ .kind = .llc_dropped, .master = m, .addr = line, .set = slot.set, .way = slot.way });
                s.llc.drop(slot);
            }
        } else {
            @memcpy(mm.data[0..n], s.memory[line..][0..n]);
            mm.have_data = true;
            s.totals.memory_reads += 1;
            if (mm.llc_slot) |slot| @memcpy(s.llc.bytes(slot), mm.data[0..n]);
            s.note(.{ .kind = .memory_read, .master = m, .addr = line, .set = if (mm.llc_slot) |sl| sl.set else null, .way = if (mm.llc_slot) |sl| sl.way else null });
        }
        mm.phase = .reply;
        mm.due = s.now + s.config.latency.hop;
    }

    fn replyArrives(s: *System, m: u8) void {
        const mm = &s.masters[m];
        const line = s.lineOf(mm.addr);
        const n = s.config.line;
        const bits = s.sharerBits(line);
        if (s.isCpu(m)) {
            const own = @as(u8, 1) << @intCast(m);
            const l1 = &s.l1s[m];
            var slot: cache.Slot = undefined;
            var from: LineState = .invalid;
            var to: LineState = undefined;
            if (mm.request == .upgrade) {
                slot = l1.find(line).?;
                from = l1.state(slot);
                to = .modified;
                l1.setState(slot, to);
                l1.use(slot);
                bits.* = own;
            } else {
                slot = l1.place(line);
                std.debug.assert(!l1.state(slot).valid());
                to = if (mm.request == .read_unique) .modified else s.granted(bits.* & ~own != 0);
                l1.fill(slot, line, to, mm.data[0..n]);
                bits.* = if (mm.request == .read_unique) own else bits.* | own;
            }
            s.note(.{ .kind = .fill, .master = m, .addr = line, .set = slot.set, .way = slot.way, .from = from, .to = to, .request = mm.request });
            s.complete(m, slot);
        } else if (mm.request == .dma_read) {
            const w = s.work[mm.work.?];
            const at = if (mm.done == 0) w.addr - line else 0;
            const wrong = !std.mem.eql(u8, mm.data[0..n], mm.want[0..n]);
            if (wrong) s.totals.wrong += 1;
            s.note(.{ .kind = .dma_read_done, .master = m, .addr = line, .value = std.mem.readInt(u32, mm.data[at & ~@as(u32, 3) ..][0..4], .little), .wrong = wrong });
        } else {
            s.note(.{ .kind = .dma_write_done, .master = m, .addr = line });
        }
        s.release(m);
        s.finish(m);
    }

    /// Whether an L1 or a master in flight may hold a newer copy of a line
    /// than the LLC and memory.
    fn dirtyAbove(s: *const System, line: u32) bool {
        for (0..s.config.cpus) |c| {
            if (s.l1s[c].find(line)) |slot| if (s.l1s[c].state(slot).dirty()) return true;
        }
        for (s.masters[0..s.config.masters()]) |mm| {
            if (mm.phase == .finished) continue;
            if (mm.owns == line) return true;
            if (mm.victim) |v| if (v.addr == line) return true;
        }
        return false;
    }

    /// The state a read shared is granted, by whether other L1s hold the
    /// line.
    fn granted(s: *const System, others: bool) LineState {
        return switch (s.config.protocol) {
            // MSI has no Exclusive: a sole copy is Shared too, and its first
            // store needs an upgrade.
            .msi => .shared,
            .mesi, .moesi => if (others) .shared else .exclusive,
            // The newest reader answers the next one.
            .mesif => if (others) .forward else .exclusive,
        };
    }

    /// The CPU whose copy answers for a line: one in any state but Shared,
    /// in its L1 or in a write back on its way.
    fn answering(s: *const System, line: u32, except: u8) ?u8 {
        for (0..s.config.cpus) |c| {
            if (c == except) continue;
            if (s.l1s[c].find(line)) |slot| {
                if (s.l1s[c].state(slot).answers()) return @intCast(c);
            } else if (s.masters[c].victim) |v| {
                if (v.addr == line and !v.taken and v.state.answers()) return @intCast(c);
            }
        }
        return null;
    }

    // Checks, for the tests and for the session to stop on.

    /// What is wrong with the state, if anything: a model bug, never a
    /// program's fault.
    pub fn check(s: *const System) ?[]const u8 {
        if (s.totals.wrong > 0) return "a load returned a value that is not the latest store's";
        const n = s.config.line;
        for (0..s.config.cpus) |c| {
            const l1 = &s.l1s[c];
            const g = l1.geo;
            for (0..g.lines()) |i| {
                const st = l1.states[i];
                if (!st.valid()) continue;
                const slot: cache.Slot = .{ .set = @intCast(i / g.ways), .way = @intCast(i % g.ways) };
                const line = l1.lineAddress(slot);
                const bit = @as(u8, 1) << @intCast(c);
                if (s.sharers[line / n] & bit == 0) return "an L1 holds a line the snoop filter does not know of";
                if (!std.mem.eql(u8, l1.data[i * n ..][0..n], s.latest[line..][0..n])) return "an L1 holds a stale copy";
                if (s.config.inclusive and s.config.shared_llc and s.llc.find(line) == null) return "an inclusive LLC lacks a line an L1 holds";
                const allowed = switch (s.config.protocol) {
                    .msi => st == .shared or st == .modified,
                    .mesi => st != .owned and st != .forward,
                    .moesi => st != .forward,
                    .mesif => st != .owned,
                };
                if (!allowed) return "an L1 holds a line in a state its protocol does not have";
                for (0..s.config.cpus) |o| {
                    if (o == c) continue;
                    if (s.l1s[o].find(line)) |os| {
                        const other = s.l1s[o].state(os);
                        if (st != .shared and other != .shared) return "two L1s hold one line and neither is Shared";
                        if (st.writable() or other.writable()) return "an L1 may write a line another L1 holds";
                    }
                }
            }
        }
        // A line no L1 holds dirty, and that nothing is moving, has its
        // latest data in the LLC, or in memory if the LLC lacks it.
        // Only the lines a step's notes name can have changed.
        for (s.trace.notes[0..s.trace.len]) |told| {
            const line = told.addr & ~(n - 1);
            if (s.dirtyAbove(line)) continue;
            const ok = if (s.llc.find(line)) |slot| std.mem.eql(u8, s.llc.read(slot), s.latest[line..][0..n]) else std.mem.eql(u8, s.memory[line..][0..n], s.latest[line..][0..n]);
            if (!ok) return "a line's latest data is in no cache and not in memory";
        }
        return null;
    }
};
