// SPDX-License-Identifier: MIT

//! Address translation: page tables in the Arm style, with a 4K granule,
//! four levels and 48-bit virtual addresses, and the small caches in front
//! of them.
//!
//! The tables live in the model's own memory, built before the run from the
//! program's map statements, so a walk is ordinary reads that the caches and
//! the coherence protocol see like any other. Descriptors keep the Arm
//! layout for the fields the model uses: valid, table or page, read-only,
//! the access flag and the output address.

const std = @import("std");

pub const page_bytes = 4096;
pub const levels = 4;
pub const va_limit: u64 = 1 << 48;
pub const descriptor_bytes = 8;
pub const entries_per_table = 512;
pub const max_maps = 32;
pub const max_tables = 24;
pub const max_tlb = 16;
pub const max_walk_cache = 16;

pub const Level = u2;

/// The lowest bit of the virtual address that level's index uses.
pub fn shift(level: Level) u6 {
    return 39 - 9 * @as(u6, level);
}

/// Which entry of a level's table a virtual address selects.
pub fn index(va: u64, level: Level) u32 {
    return @intCast((va >> shift(level)) & (entries_per_table - 1));
}

pub fn pageOf(va: u64) u64 {
    return va & ~@as(u64, page_bytes - 1);
}

const valid_bit: u64 = 1 << 0;
/// At levels 0 to 2 the entry points to another table; at level 3 it is a
/// page. Clear at levels 0 to 2 would be a block, which the model leaves
/// out.
const table_bit: u64 = 1 << 1;
/// AP[2]: writes are not allowed.
const read_only_bit: u64 = 1 << 7;
/// AF: set on every page the model maps, so no walk faults on it.
const access_bit: u64 = 1 << 10;
const address_mask: u64 = 0x0000_FFFF_FFFF_F000;

pub fn tableDescriptor(next: u32) u64 {
    return @as(u64, next) | valid_bit | table_bit;
}

pub fn pageDescriptor(pa: u32, read_only: bool) u64 {
    return @as(u64, pa) | valid_bit | table_bit | access_bit | (if (read_only) read_only_bit else 0);
}

pub fn isValid(d: u64) bool {
    return d & (valid_bit | table_bit) == valid_bit | table_bit;
}

pub fn output(d: u64) u32 {
    return @truncate(d & address_mask);
}

pub fn readOnly(d: u64) bool {
    return d & read_only_bit != 0;
}

/// A page the program maps before the run starts.
pub const Map = struct {
    va: u64,
    pa: u32,
    read_only: bool = false,
    /// In the SMMU's own tables, not the CPUs'.
    io: bool = false,
};

/// A table page, and the part of the address space it covers.
pub const Table = struct {
    addr: u32,
    level: Level,
    io: bool,
    /// The lowest virtual address its entries translate.
    va: u64,

    fn covers(t: Table, io: bool, level: Level, va: u64) bool {
        if (t.io != io or t.level != level) return false;
        if (level == 0) return true;
        const span = @as(u6, shift(level)) + 9;
        return t.va >> span == va >> span;
    }
};

/// Where the tables go, worked out from the maps alone, so the program can
/// check them before anything is built.
pub const Tables = struct {
    list: [max_tables]Table = undefined,
    len: u32 = 0,
    /// The first table goes here and the rest below it, a page at a time.
    top: u32 = 0,

    pub fn slice(t: *const Tables) []const Table {
        return t.list[0..t.len];
    }

    pub fn find(t: *const Tables, io: bool, level: Level, va: u64) ?u32 {
        for (t.slice()) |table| if (table.covers(io, level, va)) return table.addr;
        return null;
    }

    /// The level 0 table of the CPUs' tables, or of the SMMU's.
    pub fn root(t: *const Tables, io: bool) ?u32 {
        return t.find(io, 0, 0);
    }

    /// Whether the SMMU has tables of its own.
    pub fn ownIo(t: *const Tables) bool {
        return t.root(true) != null;
    }

    /// The physical address of the level 3 entry for `va`, if its table
    /// exists.
    pub fn leaf(t: *const Tables, io: bool, va: u64) ?u32 {
        const table = t.find(io, 3, va) orelse return null;
        return table + index(va, 3) * descriptor_bytes;
    }

    /// Whether a physical address lies in a table page.
    pub fn holds(t: *const Tables, pa: u32) bool {
        for (t.slice()) |table| if (pa >= table.addr and pa < table.addr + page_bytes) return true;
        return false;
    }

    /// Works out every table the maps need. Returns what is wrong, if
    /// anything.
    pub fn plan(t: *Tables, top: u32, maps: []const Map) ?[]const u8 {
        t.len = 0;
        t.top = top;
        // The CPUs' tables exist even with nothing mapped, so that every
        // access has a walk to fault in.
        t.list[0] = .{ .addr = top, .level = 0, .io = false, .va = 0 };
        t.len = 1;
        for (maps, 0..) |m, i| {
            for (maps[0..i]) |earlier| {
                if (earlier.io == m.io and earlier.va == m.va) return "this virtual page is mapped twice";
            }
            var level: Level = 0;
            while (true) : (level += 1) {
                if (t.find(m.io, level, m.va) == null) {
                    if (t.len == max_tables) return "the maps need more than 24 table pages";
                    t.list[t.len] = .{ .addr = top - t.len * page_bytes, .level = level, .io = m.io, .va = m.va & ~((@as(u64, 1) << (@as(u6, shift(level)) + 9)) - 1) };
                    if (level == 0) t.list[t.len].va = 0;
                    t.len += 1;
                }
                if (level == 3) break;
            }
        }
        for (maps) |m| if (t.holds(m.pa)) return "a map's physical page is one of the page tables";
        return null;
    }

    /// Writes the planned tables into memory: every table page cleared, then
    /// each table's entry in its parent, then each map's page entry.
    pub fn write(t: *const Tables, maps: []const Map, memory: []u8) void {
        for (t.slice()) |table| @memset(memory[table.addr..][0..page_bytes], 0);
        for (t.slice()) |table| {
            if (table.level == 0) continue;
            const parent = t.find(table.io, table.level - 1, table.va).?;
            const at = parent + index(table.va, table.level - 1) * descriptor_bytes;
            std.mem.writeInt(u64, memory[at..][0..8], tableDescriptor(table.addr), .little);
        }
        for (maps) |m| {
            const at = t.leaf(m.io, m.va).?;
            std.mem.writeInt(u64, memory[at..][0..8], pageDescriptor(m.pa, m.read_only), .little);
        }
    }
};

/// What a walk of the tables, as memory holds them, finds for an address.
pub const Outcome = struct {
    valid: bool,
    pa: u32 = 0,
    read_only: bool = false,
    /// The level whose entry was not valid.
    level: Level = 0,
};

/// Walks the tables in `memory` without any cache: what the latest data
/// says a translation is, for the checks.
pub fn lookup(memory: []const u8, root: u32, va: u64) Outcome {
    var table = root;
    var level: Level = 0;
    while (true) : (level += 1) {
        const at = table + index(va, level) * descriptor_bytes;
        const d = std.mem.readInt(u64, memory[at..][0..8], .little);
        if (!isValid(d)) return .{ .valid = false, .level = level };
        if (level == 3) return .{ .valid = true, .pa = output(d), .read_only = readOnly(d) };
        table = output(d);
    }
}

/// A translation the TLB holds: one 4K page.
pub const TlbEntry = struct {
    valid: bool = false,
    /// The virtual page's address.
    va: u64 = 0,
    pa: u32 = 0,
    read_only: bool = false,
    /// When it was last used: the smallest goes first.
    used: u64 = 0,
};

/// A table entry the walk cache holds: at `level`, for every address that
/// shares `va`'s indices down to that level, the next table is `table`.
pub const WalkEntry = struct {
    valid: bool = false,
    level: Level = 0,
    va: u64 = 0,
    table: u32 = 0,
    used: u64 = 0,
};

/// A small fully associative store with least-recently-used replacement,
/// the shape of both a TLB and a walk cache.
fn Lru(comptime Entry: type, comptime capacity: u32) type {
    return struct {
        const Self = @This();

        entries: [capacity]Entry = @splat(.{}),
        size: u32 = 0,
        clock: u64 = 0,

        pub fn reset(c: *Self, size: u32) void {
            c.* = .{ .size = size };
        }

        pub fn slice(c: *const Self) []const Entry {
            return c.entries[0..c.size];
        }

        pub fn use(c: *Self, i: usize) void {
            c.clock += 1;
            c.entries[i].used = c.clock;
        }

        /// Puts `e` in an empty entry, or in place of the least recently
        /// used. Returns the entry it pushed out, if any.
        pub fn put(c: *Self, e: Entry) ?Entry {
            if (c.size == 0) return null;
            var at: usize = 0;
            for (c.entries[0..c.size], 0..) |old, i| {
                if (!old.valid) {
                    at = i;
                    break;
                }
                if (old.used < c.entries[at].used) at = i;
            }
            const gone = c.entries[at];
            c.entries[at] = e;
            c.entries[at].valid = true;
            c.use(at);
            return if (gone.valid) gone else null;
        }
    };
}

pub const Tlb = struct {
    store: Lru(TlbEntry, max_tlb) = .{},

    pub fn reset(t: *Tlb, size: u32) void {
        t.store.reset(size);
    }

    pub fn find(t: *const Tlb, va: u64) ?usize {
        for (t.store.slice(), 0..) |e, i| if (e.valid and e.va == pageOf(va)) return i;
        return null;
    }

    pub fn entry(t: *const Tlb, i: usize) TlbEntry {
        return t.store.entries[i];
    }

    pub fn fill(t: *Tlb, va: u64, pa: u32, read_only: bool) ?TlbEntry {
        if (t.find(va)) |i| {
            t.store.entries[i].pa = pa;
            t.store.entries[i].read_only = read_only;
            t.store.use(i);
            return null;
        }
        return t.store.put(.{ .va = pageOf(va), .pa = pa, .read_only = read_only });
    }

    /// Removes the entry for `va`'s page. Returns how many went.
    pub fn invalidate(t: *Tlb, va: u64) u32 {
        const i = t.find(va) orelse return 0;
        t.store.entries[i].valid = false;
        return 1;
    }
};

pub const WalkCache = struct {
    store: Lru(WalkEntry, max_walk_cache) = .{},

    pub fn reset(w: *WalkCache, size: u32) void {
        w.store.reset(size);
    }

    fn matches(e: WalkEntry, level: Level, va: u64) bool {
        return e.valid and e.level == level and e.va >> shift(level) == va >> shift(level);
    }

    /// The deepest table the cache can start a walk of `va` at: the level of
    /// the cached entry, and the table it points to.
    pub fn deepest(w: *WalkCache, va: u64) ?struct { level: Level, table: u32 } {
        var level: Level = 2;
        while (true) : (level -= 1) {
            for (w.store.entries[0..w.store.size], 0..) |e, i| {
                if (matches(e, level, va)) {
                    w.store.use(i);
                    return .{ .level = level, .table = e.table };
                }
            }
            if (level == 0) return null;
        }
    }

    pub fn fill(w: *WalkCache, level: Level, va: u64, table: u32) void {
        for (w.store.entries[0..w.store.size], 0..) |e, i| {
            if (matches(e, level, va)) return w.store.use(i);
        }
        const mask = ~((@as(u64, 1) << shift(level)) - 1);
        _ = w.store.put(.{ .level = level, .va = va & mask, .table = table });
    }

    /// Removes every entry a walk of `va` would use. Returns how many went.
    pub fn invalidate(w: *WalkCache, va: u64) u32 {
        var n: u32 = 0;
        for (w.store.entries[0..w.store.size]) |*e| {
            if (e.valid and e.va >> shift(e.level) == va >> shift(e.level)) {
                e.valid = false;
                n += 1;
            }
        }
        return n;
    }
};

/// A TLB and a walk cache: a CPU's MMU, or the SMMU's.
pub const Mmu = struct {
    tlb: Tlb = .{},
    walks: WalkCache = .{},

    pub fn reset(m: *Mmu, tlb: u32, walk_cache: u32) void {
        m.tlb.reset(tlb);
        m.walks.reset(walk_cache);
    }

    pub fn invalidate(m: *Mmu, va: u64) u32 {
        return m.tlb.invalidate(va) + m.walks.invalidate(va);
    }
};

/// How the SMMU and the CPUs' MMUs keep a walk that an invalidate overtook
/// from filling the TLB after it.
pub const Race = enum {
    /// Nothing: a late fill lands, and the old translation outlives the
    /// invalidate.
    broken,
    /// The invalidate waits for walks in flight, and no new walk starts
    /// until it has run.
    drain,
    /// Each walk carries the count of invalidates when it began; a fill
    /// whose count is out of date is dropped and the walk done again.
    epoch,
};

/// The two places an invalidate can go: every CPU's MMU at once, as an
/// inner-shareable TLBI reaches them, or the SMMU, through its command
/// queue.
pub const Domain = enum { cpus, smmu };

pub const Fault = enum {
    /// An entry on the way was not valid.
    translation,
    /// A write to a read-only page.
    permission,
};
