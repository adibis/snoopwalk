// SPDX-License-Identifier: MIT

//! The small language a reader writes. One statement per line, checked in
//! full before anything runs, so that a typing mistake is reported against
//! its line instead of surfacing halfway through a run.
//!
//! Settings may sit anywhere; they apply to the whole run. A master's
//! statements run in the order written, and different masters run at once.

const std = @import("std");
const geometry = @import("geometry.zig");
const replacement = @import("replacement.zig");
const system = @import("system.zig");
const translation = @import("translation.zig");

pub const max_repeat = 1024;

pub const Problem = struct { line: u32, message: []const u8 };

pub const Program = struct {
    config: system.Config,
    work: [system.max_work]system.Work,
    count: u32,
    /// Where the page tables will be, for a remap to name its entry.
    tables: translation.Tables,

    pub fn statements(p: *const Program) []const system.Work {
        return p.work[0..p.count];
    }

    /// Returns what is wrong, or null when the program is ready to run.
    pub fn parse(p: *Program, source: []const u8) ?Problem {
        p.config = .{};
        p.count = 0;
        p.tables = .{};
        // Settings first, wherever they are, so that a statement is checked
        // against the system it will run on.
        var pass: u32 = 0;
        while (pass < 2) : (pass += 1) {
            var lines = std.mem.splitScalar(u8, source, '\n');
            var number: u32 = 0;
            while (lines.next()) |raw| {
                number += 1;
                const text = std.mem.trim(u8, raw[0 .. std.mem.indexOfScalar(u8, raw, '#') orelse raw.len], " \t\r");
                if (text.len == 0) continue;
                var words: Words = .{ .it = std.mem.tokenizeAny(u8, text, " \t") };
                const first = words.next().?;
                const is_setting = isSetting(first);
                const err = if (pass == 0 and is_setting)
                    p.setting(first, &words)
                else if (pass == 1 and !is_setting)
                    p.statement(number, first, &words)
                else
                    null;
                if (err) |message| return .{ .line = number, .message = message };
                if (((pass == 0 and is_setting) or (pass == 1 and !is_setting)) and words.next() != null) return .{ .line = number, .message = "there is more on this line than the statement takes" };
            }
            if (pass == 0) {
                // bypass named DMA engines by their own number; a master's
                // index counts the CPUs first.
                if (p.config.bypass >> @intCast(@min(p.config.dmas, 7)) != 0) return .{ .line = 0, .message = "bypass names a DMA engine the program does not have: add it with dmas" };
                p.config.bypass = @truncate(@as(u32, p.config.bypass) << @intCast(p.config.cpus));
                if (p.checkConfig()) |message| return .{ .line = 0, .message = message };
            }
        }
        return null;
    }

    fn checkConfig(p: *Program) ?[]const u8 {
        const c = p.config;
        if (c.masters() > system.max_masters) return "there are at most 8 masters, CPUs and DMA engines together";
        if (geometryProblem(c.l1Geometry())) |m| return m;
        if (geometryProblem(c.llcGeometry())) |m| return m;
        if (c.shared_llc and c.llc.bytes < c.l1.bytes) return "the LLC is smaller than an L1";
        if (!c.shared_llc and c.dma_allocate) return "with llc none there is no LLC for DMA writes: use dma_writes memory";
        if (!c.translate and (c.map_count > 0 or c.bypass != 0)) return "map, iomap and bypass need translate on";
        p.tables = .{};
        if (c.translate) if (p.tables.plan(system.table_top, c.mapped())) |m| return m;
        return null;
    }

    fn setting(p: *Program, word: []const u8, words: *Words) ?[]const u8 {
        const c = &p.config;
        if (eql(word, "cpus")) {
            const n = words.number() orelse return "cpus takes a count, 1 to 4";
            if (n < 1 or n > system.max_cpus) return "there are 1 to 4 CPUs";
            c.cpus = n;
        } else if (eql(word, "dmas")) {
            const n = words.number() orelse return "dmas takes a count, 0 to 7";
            if (n > system.max_masters - 1) return "there are 0 to 7 DMA engines";
            c.dmas = n;
        } else if (eql(word, "line")) {
            c.line = words.size() orelse return "line takes a size in bytes: 16, 32, 64 or 128";
        } else if (eql(word, "llc") and eql(words.peek() orelse "", "none")) {
            _ = words.next();
            c.shared_llc = false;
        } else if (eql(word, "l1") or eql(word, "llc")) {
            if (eql(word, "llc")) c.shared_llc = true;
            const target = if (eql(word, "l1")) &c.l1 else &c.llc;
            target.bytes = words.size() orelse return "a cache takes a size, such as 4K";
            if (!eql(words.next() orelse "", "ways")) return "the size is followed by ways and a count, such as ways 4";
            target.ways = words.number() orelse return "ways takes a count: 1, 2, 4, 8 or 16";
            if (words.peek()) |policy| {
                target.policy = std.meta.stringToEnum(replacement.Policy, policy) orelse return "the replacement policy is lru, fifo or plru";
                _ = words.next();
            }
        } else if (eql(word, "protocol")) {
            c.protocol = std.meta.stringToEnum(system.Protocol, words.next() orelse "") orelse return "the protocol is msi, mesi, moesi or mesif";
        } else if (eql(word, "filter") or eql(word, "inclusive")) {
            const on = words.onOff() orelse return "this setting is on or off";
            if (eql(word, "filter")) c.filter = on else c.inclusive = on;
        } else if (eql(word, "dma_writes")) {
            const to = words.next() orelse "";
            if (eql(to, "llc")) c.dma_allocate = true else if (eql(to, "memory")) c.dma_allocate = false else return "dma_writes is llc or memory: where a DMA write leaves its line";
        } else if (eql(word, "latency")) {
            const part = words.next() orelse "";
            const ticks = words.number() orelse return "latency takes a part and a number of ticks, such as latency memory 40";
            if (ticks < 1 or ticks > 1000) return "a latency is 1 to 1000 ticks";
            const l = &c.latency;
            if (eql(part, "l1")) l.l1 = ticks else if (eql(part, "hop")) l.hop = ticks else if (eql(part, "llc")) l.llc = ticks else if (eql(part, "snoop")) l.snoop = ticks else if (eql(part, "memory")) l.memory = ticks else if (eql(part, "tlb")) l.tlb = ticks else if (eql(part, "fill")) l.fill = ticks else return "the parts are l1, hop, llc, snoop, memory, tlb and fill";
        } else if (eql(word, "translate")) {
            c.translate = words.onOff() orelse return "translate is on or off";
        } else if (eql(word, "map") or eql(word, "iomap")) {
            if (c.map_count == translation.max_maps) return "a program has at most 32 maps";
            var m: translation.Map = .{ .va = 0, .pa = 0, .io = eql(word, "iomap") };
            m.va = words.number64() orelse return "map takes a virtual page and a physical one, such as map 0x400000 0x8000";
            m.pa = words.number() orelse return "map takes a virtual page and a physical one, such as map 0x400000 0x8000";
            if (pageProblem(m.va, m.pa)) |problem| return problem;
            if (words.peek()) |flag| {
                if (!eql(flag, "ro")) return "a map may end with ro, for a page that cannot be written";
                _ = words.next();
                m.read_only = true;
            }
            c.maps[c.map_count] = m;
            c.map_count += 1;
        } else if (eql(word, "bypass")) {
            const who = master(words.next() orelse "") orelse return "bypass takes a DMA engine, such as bypass dma0";
            if (who.cpu) return "only a DMA engine's stream can bypass the SMMU";
            // The CPU count may come later: the index is fixed once every
            // setting is read.
            c.bypass |= @as(u8, 1) << @intCast(who.index);
        } else if (eql(word, "tlb") or eql(word, "walk_cache")) {
            const n = words.number() orelse return "this takes a number of entries, 0 to 16";
            if (n > translation.max_tlb) return "a TLB or walk cache has 0 to 16 entries";
            if (eql(word, "tlb")) c.tlb = n else c.walk_cache = n;
        } else if (eql(word, "walk_race")) {
            c.walk_race = std.meta.stringToEnum(translation.Race, words.next() orelse "") orelse return "walk_race is broken, drain or epoch";
        } else unreachable;
        return null;
    }

    fn statement(p: *Program, line: u32, word: []const u8, words: *Words) ?[]const u8 {
        const c = p.config;
        const who = master(word) orelse return "a statement starts with a master, such as cpu0 or dma0, or a setting";
        if (who.cpu and who.index >= c.cpus) return "there is no such CPU: raise the count with cpus";
        if (!who.cpu and who.index >= c.dmas) return "there is no such DMA engine: add one with dmas";
        const index: u8 = @intCast(if (who.cpu) who.index else c.cpus + who.index);
        const verb = words.next() orelse return "say what the master does: load, store or wait, or for a DMA engine read, write or wait";
        if (p.count == system.max_work) return "a program has at most 256 statements";
        var w: system.Work = .{ .master = index, .line = line, .op = .wait };
        const virtual = c.translate and (who.cpu or c.bypass & (@as(u8, 1) << @intCast(index)) == 0);
        const limit: u64 = if (virtual) translation.va_limit else system.memory_bytes;
        if (eql(verb, "wait")) {
            w.len = words.number() orelse return "wait takes a number of ticks";
        } else if (who.cpu and (eql(verb, "remap") or eql(verb, "unmap") or eql(verb, "tlbi") or eql(verb, "smmu_tlbi"))) {
            if (!c.translate) return "remap, unmap, tlbi and smmu_tlbi need translate on";
            w.addr = words.number64() orelse return "give a virtual page, such as 0x400000";
            if (eql(verb, "tlbi") or eql(verb, "smmu_tlbi")) {
                w.op = if (eql(verb, "tlbi")) .tlbi else .smmu_tlbi;
                if (w.addr >= translation.va_limit) return "virtual addresses are 48 bits: up to 0xFFFFFFFFFFFF";
                if (w.op == .smmu_tlbi and c.dmas == 0) return "there is no SMMU without DMA engines: add one with dmas";
            } else {
                w.op = .remap;
                var pa: u32 = 0;
                var read_only = false;
                const mapping = eql(verb, "remap");
                if (mapping) {
                    pa = words.number() orelse return "remap takes a virtual page and the physical page it now maps";
                    if (words.peek()) |flag| {
                        if (!eql(flag, "ro")) return "a remap may end with ro, for a page that cannot be written";
                        _ = words.next();
                        read_only = true;
                    }
                }
                if (pageProblem(w.addr, if (mapping) pa else 0)) |problem| return problem;
                if (mapping and p.tables.holds(pa)) return "the physical page is one of the page tables";
                w.target = p.tables.leaf(false, w.addr) orelse return "this page has no level 3 table: map a page within the same 2 MB first";
                w.value = if (mapping) translation.pageDescriptor(pa, read_only) else 0;
            }
        } else if (who.cpu) {
            w.op = std.meta.stringToEnum(system.Op, verb) orelse return "a CPU loads, stores or waits";
            if (w.op != .load and w.op != .store) return "a CPU loads, stores or waits";
            w.addr = words.number64() orelse return "give an address, such as 0x1000";
            if (w.addr % 4 != 0) return "a load or store is of four bytes, at an address that is a multiple of 4";
            if (w.op == .store) w.value = words.number() orelse return "store takes an address and a value";
            if (words.peek() != null and eql(words.peek().?, "repeat")) {
                _ = words.next();
                w.repeat = words.number() orelse return "repeat takes a count";
                if (w.repeat < 1 or w.repeat > max_repeat) return "repeat is 1 to 1024";
                if (!eql(words.next() orelse "", "stride")) return "repeat is followed by stride and a number of bytes";
                w.stride = words.number() orelse return "stride takes a number of bytes";
                if (w.stride % 4 != 0) return "the stride is a multiple of 4";
            }
            const last = w.addr + @as(u64, w.repeat - 1) * w.stride + 4;
            if (last > limit) return if (virtual) "virtual addresses are 48 bits: up to 0xFFFFFFFFFFFC" else "the memory is 256 KB: addresses go up to 0x3FFFC";
        } else {
            w.op = if (eql(verb, "read")) .dma_read else if (eql(verb, "write")) .dma_write else return "a DMA engine reads, writes or waits";
            w.addr = words.number64() orelse return "give an address, such as 0x2000";
            w.len = words.size() orelse return "give a length in bytes";
            if (w.len == 0) return "a transfer is at least one byte";
            if (w.op == .dma_write) {
                w.value = words.number() orelse return "write takes an address, a length and the value to write";
                if (w.addr % c.line != 0 or w.len % c.line != 0) return "a DMA write covers whole lines: its address and length are multiples of the line size";
            }
            if (w.addr + w.len > limit) return if (virtual) "virtual addresses are 48 bits: up to 0xFFFFFFFFFFFF" else "the memory is 256 KB: addresses go up to 0x3FFFF";
        }
        p.work[p.count] = w;
        p.count += 1;
        return null;
    }
};

fn isSetting(word: []const u8) bool {
    const all = [_][]const u8{ "protocol", "cpus", "dmas", "line", "l1", "llc", "filter", "inclusive", "dma_writes", "latency", "translate", "map", "iomap", "bypass", "tlb", "walk_cache", "walk_race" };
    for (all) |s| if (eql(word, s)) return true;
    return false;
}

fn master(word: []const u8) ?struct { cpu: bool, index: u32 } {
    const cpu = std.mem.startsWith(u8, word, "cpu");
    if (!cpu and !std.mem.startsWith(u8, word, "dma")) return null;
    if (word.len != 4 or word[3] < '0' or word[3] > '7') return null;
    return .{ .cpu = cpu, .index = word[3] - '0' };
}

fn pageProblem(va: u64, pa: u32) ?[]const u8 {
    if (va % translation.page_bytes != 0 or pa % translation.page_bytes != 0) return "pages are 4K: a map's addresses are multiples of 0x1000";
    if (va >= translation.va_limit) return "virtual addresses are 48 bits: up to 0xFFFFFFFFF000";
    if (pa >= system.memory_bytes) return "the memory is 256 KB: physical pages go up to 0x3F000";
    return null;
}

fn geometryProblem(g: geometry.Geometry) ?[]const u8 {
    const problem = g.check() orelse return null;
    return switch (problem) {
        .not_power_of_two => "sizes, lines and ways are powers of two",
        .line_out_of_range => "the line is 16 to 128 bytes",
        .too_big => "a cache holds at most 64K",
        .too_many_ways => "a cache has at most 16 ways",
        .too_small => "a cache needs at least one line in each way",
    };
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

const Words = struct {
    it: std.mem.TokenIterator(u8, .any),

    fn next(w: *Words) ?[]const u8 {
        return w.it.next();
    }

    fn peek(w: *Words) ?[]const u8 {
        return w.it.peek();
    }

    fn number(w: *Words) ?u32 {
        const word = w.it.peek() orelse return null;
        const n = std.fmt.parseInt(u32, word, 0) catch return null;
        _ = w.it.next();
        return n;
    }

    /// A number as wide as a virtual address.
    fn number64(w: *Words) ?u64 {
        const word = w.it.peek() orelse return null;
        const n = std.fmt.parseInt(u64, word, 0) catch return null;
        _ = w.it.next();
        return n;
    }

    /// A number of bytes, with an optional K.
    fn size(w: *Words) ?u32 {
        const word = w.it.peek() orelse return null;
        var digits = word;
        var scale: u32 = 1;
        for ([_][]const u8{ "KB", "kb", "K", "k" }) |suffix| {
            if (std.mem.endsWith(u8, word, suffix)) {
                digits = word[0 .. word.len - suffix.len];
                scale = 1024;
                break;
            }
        }
        const n = std.fmt.parseInt(u32, digits, 0) catch return null;
        _ = w.it.next();
        return std.math.mul(u32, n, scale) catch null;
    }

    fn onOff(w: *Words) ?bool {
        const word = w.it.next() orelse return null;
        if (eql(word, "on")) return true;
        if (eql(word, "off")) return false;
        return null;
    }
};
