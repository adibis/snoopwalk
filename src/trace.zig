// SPDX-License-Identifier: MIT

//! What happened during one step, for a reader to be shown.
//!
//! Only the current step is kept. Stepping back runs the program again, so
//! older notes can always be produced again.

pub const max_notes = 48;

pub const Mesi = enum(u8) {
    invalid,
    shared,
    exclusive,
    modified,

    pub fn valid(s: Mesi) bool {
        return s != .invalid;
    }
};

/// What an L1 or a DMA engine asks the LLC for.
pub const Request = enum {
    read_shared,
    read_unique,
    upgrade,
    write_back,
    evict,
    dma_read,
    dma_write,
};

/// What the LLC asks an L1 to do with its copy.
pub const Snoop = enum {
    /// Keep a Shared copy, and hand over the data if it is dirty.
    share,
    /// Drop the copy, and hand over the data if it is dirty.
    invalidate,
    /// Hand over the data if it is dirty, and keep the copy as it was.
    read,
};

pub const Kind = enum {
    /// A CPU looks up its L1 and has what it needs.
    l1_hit,
    /// A CPU looks up its L1 and has to ask the LLC.
    l1_miss,
    /// The line a miss pushes out of a full set.
    l1_victim,
    write_back_arrived,
    /// A write back whose data a snoop took first: nothing is left to write.
    write_back_stale,
    evict_arrived,
    /// A request for a line another master's request holds at the LLC.
    waits,
    accepted,
    llc_hit,
    llc_miss,
    /// An LLC set with every way held by requests in progress.
    way_waits,
    llc_victim,
    /// An inclusive LLC removing its victim's copies from the L1s.
    back_invalidate,
    /// An upgrade from an L1 that lost its copy while the upgrade travelled.
    upgrade_lost,
    /// The filter knows that every holder has a clean Shared copy.
    snoop_skipped,
    snoop,
    memory_read,
    memory_write,
    llc_write,
    /// A DMA write that goes to memory leaves the LLC's copy out of date.
    llc_dropped,
    /// The line arriving in the requester's L1, or its state changing there.
    fill,
    load_done,
    store_done,
    dma_read_done,
    dma_write_done,
    finished,
};

/// Where a snoop found the line.
pub const Found = enum { l1, write_back, nowhere };

pub const Note = struct {
    kind: Kind,
    /// The master the step belongs to.
    master: u8,
    /// The CPU a snoop or back-invalidation went to.
    target: ?u8 = null,
    addr: u32 = 0,
    set: ?u32 = null,
    way: ?u32 = null,
    from: ?Mesi = null,
    to: ?Mesi = null,
    request: ?Request = null,
    snoop: ?Snoop = null,
    found: ?Found = null,
    /// Data moved with the message, or the line was dirty.
    dirty: bool = false,
    value: ?u32 = null,
    /// A load whose value is not that of the latest store: a model bug.
    wrong: bool = false,
};

pub const Trace = struct {
    notes: [max_notes]Note = undefined,
    len: u32 = 0,

    pub fn clear(t: *Trace) void {
        t.len = 0;
    }

    pub fn add(t: *Trace, n: Note) void {
        if (t.len == max_notes) return;
        t.notes[t.len] = n;
        t.len += 1;
    }

    pub fn slice(t: *const Trace) []const Note {
        return t.notes[0..t.len];
    }
};
