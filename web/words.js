// SPDX-License-Identifier: MIT

// What the page calls things, and the sentence for each thing that happens.

export const STATES = { invalid: "Invalid", shared: "Shared", exclusive: "Exclusive", modified: "Modified", owned: "Owned", forward: "Forward" };
export const LETTERS = { invalid: "I", shared: "S", exclusive: "E", modified: "M", owned: "O", forward: "F" };
export const PROTOCOLS = { msi: "MSI", mesi: "MESI", moesi: "MOESI", mesif: "MESIF" };
export const dirty = (st) => st === "modified" || st === "owned";
export const REQUESTS = {
  read_shared: "read shared", read_unique: "read unique", upgrade: "upgrade", write_back: "write back", evict: "evict",
  dma_read: "DMA read", dma_write: "DMA write",
};
export const SNOOPS = { share: "share", invalidate: "invalidate", read: "read" };
export const POLICIES = { lru: "LRU", fifo: "FIFO", plru: "tree PLRU" };
export const STATUSES = { running: "running", done: "finished", invalid: "not started", stopped: "stopped", broken: "broken" };
export const RACES = { broken: "broken", drain: "drain", epoch: "epoch" };

export const hex = (n) => `0x${n.toString(16).toUpperCase()}`;
// Small numbers read as written; larger ones in hex, where an address
// shows as an address.
export const value = (n) => (n < 256 ? String(n) : hex(n));
export const size = (n) => (n >= 1024 && n % 1024 === 0 ? `${n / 1024}K` : String(n));
export const plural = (n, word) => `${n} ${word}${n === 1 ? "" : "s"}`;
export const cpuName = (i) => `cpu${i}`;

// Translation: Arm's 4K pages and four levels. A virtual address is at most
// 48 bits, well inside what a JavaScript number holds exactly.
export const SHIFTS = [39, 30, 21, 12];
export const tableIndex = (va, level) => Math.floor(va / 2 ** SHIFTS[level]) % 512;
/** What a table entry says, in the layout the model writes. */
export function decode(d, level) {
  if (d % 4 !== 3) return { valid: false };
  const out = Math.floor(d / 4096) * 4096 % 2 ** 48;
  return { valid: true, out, table: level < 3, readOnly: Math.floor(d / 128) % 2 === 1 };
}
export const meaning = (d, level) => {
  const e = decode(d, level);
  if (!e.valid) return "not valid";
  return e.table ? `the level ${level + 1} table is at ${hex(e.out)}` : `the page is at ${hex(e.out)}${e.readOnly ? ", read-only" : ""}`;
};

/** A cache's shape in a few words. */
export const shape = (c) => `${size(c.bytes)}, ${c.ways === 1 ? "direct-mapped" : `${c.ways}-way`}, ${plural(c.sets, "set")}`;

/** The L1s a filter bit mask names. */
export const holders = (bits, cpus) => [...Array(cpus).keys()].filter((c) => bits & (1 << c)).map(cpuName);
export const list = (names) => (names.length <= 1 ? names.join("") : `${names.slice(0, -1).join(", ")} and ${names.at(-1)}`);

/** The steps worth stopping at. */
export const KEY = new Set(["snoop", "back_invalidate", "upgrade_lost", "write_back_stale", "waits", "llc_victim", "snoop_skipped", "way_waits", "tlb_miss", "fault", "walk_dropped", "drain_waits", "invalidate"]);
export const isKey = (n) => n.wrong || n.stale || n.outdated || (KEY.has(n.kind) && !(n.kind === "snoop" && n.found === "nowhere"));

/** Who does the translating for a master. */
const translator = (m) => (m.cpu ? `${m.name}'s MMU` : `The SMMU, for ${m.name},`);
const entries = (n) => (n === 1 ? "1 entry" : `${n} entries`);
/** A translation used that the tables no longer give: allowed, or a bug. */
function verdict(n) {
  if (n.stale) return " This translation should be gone: an invalidate for the page has completed. Nothing stopped the late fill, which is the bug walk_race broken shows.";
  if (n.outdated) return " The tables no longer say so: the page was remapped, and no invalidate has reached this TLB since. The old translation is still allowed.";
  return "";
}

/** One sentence for a note. "m" is the name of the master the step belongs to. */
export function sentence(n, state) {
  const master = state.masters[n.master];
  // A walk's reads belong to the MMU or the SMMU doing it.
  const walking = n.level != null && !["walk_cache_hit", "walk_read", "walk_step", "fault"].includes(n.kind);
  const m = master.name;
  const va = n.va != null ? hex(n.va) : "";
  // A translated access names its virtual address first; a remap's store
  // names the entry it writes.
  const remap = n.va != null && (state.translation?.tables ?? []).some((tb) => n.addr >= tb.addr && n.addr < tb.addr + 4096);
  const at = n.va == null ? hex(n.addr) : remap ? `the level 3 entry for ${va}, at ${hex(n.addr)}` : `${va} (physical ${hex(n.addr)})`;
  const t = n.target != null ? cpuName(n.target) : "";
  const a = hex(n.addr);
  const where = n.set != null && n.way != null ? `set ${n.set}, way ${n.way}` : n.set != null ? `set ${n.set}` : "";
  switch (n.kind) {
    case "l1_hit":
      if (walking) return `The read of the level ${n.level} entry at ${a} hits in ${master.name}'s L1 (${where}), where the line is ${STATES[n.from]}.`;
      if (n.from === n.to) return `${m} loads ${at} and hits in its L1 (${where}), where the line is ${STATES[n.from]}.`;
      if (n.from === "exclusive") return `${m} stores to ${at} and hits in its L1. The line is Exclusive, so no other L1 has it: it turns Modified without a message to anyone.`;
      return `${m} stores to ${at} and hits in its L1, where the line is already Modified.`;
    case "l1_miss":
      if (walking) return `The read of the level ${n.level} entry at ${a} misses in ${master.name}'s L1, so it asks the LLC for a copy, as a load would: a read shared.`;
      if (n.request === "upgrade") {
        const why = state.config.protocol === "msi" ? " MSI has no Exclusive, so a line read first is Shared even when no other L1 has it." : n.from === "shared" ? "" : ` Other L1s may hold copies, and they have to be invalidated first.`;
        return `${m} stores to ${at}. Its L1 holds the line ${STATES[n.from]}, which does not allow a write, so it asks the LLC for an upgrade.${why}`;
      }
      return n.request === "read_shared"
        ? `${m} loads ${at}. Its L1 misses in ${where}, so it asks the LLC for a copy to read: a read shared.`
        : `${m} stores to ${at}. Its L1 misses in ${where}, so it asks the LLC for the only copy, which it may write: a read unique.`;
    case "l1_victim":
      return n.dirty
        ? `The set is full: way ${n.way} gives up ${a}, which is ${STATES[n.from]}, so a write back carries its data to the LLC first.`
        : `The set is full: way ${n.way} gives up ${a}, which is clean, so an evict tells the snoop filter.`;
    case "write_back_arrived":
      return n.set != null ? `${m}'s write back of ${a} reaches the LLC, which keeps the data in ${where}, marked dirty.` : `${m}'s write back of ${a} reaches the LLC, which does not hold the line: the data goes on to memory.`;
    case "write_back_stale":
      return `${m}'s ${REQUESTS[n.request]} of ${a} reaches the LLC after a snoop took the line from it. Nothing is left to write, so the LLC discards it.`;
    case "evict_arrived":
      return `${m}'s evict of ${a} reaches the LLC, and the snoop filter forgets ${m}.`;
    case "waits":
      return `${m}'s ${REQUESTS[n.request]} for ${a} reaches the LLC while ${state.masters[n.target].name}'s request for the same line is in progress. It waits: the LLC takes one request per line at a time.`;
    case "accepted":
      if (walking) return master.cpu ? `The LLC takes ${m}'s read shared for ${a}, for its walk.` : `The LLC takes the SMMU's read of ${a}, the line holding the level ${n.level} entry.`;
      return `The LLC takes ${m}'s ${REQUESTS[n.request]} for ${a}.`;
    case "llc_hit":
      return `The LLC holds ${a} in ${where}${n.dirty ? ", dirty" : ""}.`;
    case "llc_miss":
      if (!state.config.shared_llc) return `There is no shared cache. The home takes ${a} in order and knows which L1s hold it, but keeps no data.`;
      return n.way != null ? `The LLC misses on ${a} and gives it way ${n.way} of set ${n.set}.` : `The LLC misses on ${a} and keeps no copy for this request.`;
    case "way_waits":
      return `Every way of LLC set ${n.set} holds a line another request is using. ${m}'s request waits for one to finish.`;
    case "llc_victim":
      return `That way held ${a}, which leaves the LLC${n.dirty ? ", written to memory first because it was dirty" : ""}.`;
    case "llc_dropped":
      return `The LLC's copy of ${a} is now out of date, and is dropped.`;
    case "back_invalidate": {
      const from = n.found === "write_back" ? `a write back on its way from ${t}` : `${t}'s ${STATES[n.from]} copy`;
      return `The LLC is inclusive, so ${from} has to go too${n.dirty ? ", its data to memory" : ""}.`;
    }
    case "upgrade_lost":
      return `${m}'s upgrade reaches the LLC, but ${m} no longer holds ${a}: another request invalidated it while the upgrade was on its way. The LLC answers it as a read unique, with data.`;
    case "snoop_skipped":
      return n.target != null
        ? `The snoop filter knows ${t}'s copy answers for ${a}, so only ${t} is snooped. ${n.value === 1 ? "The other copy is" : `The other ${n.value} copies are`} Shared and clean, and left alone.`
        : `The snoop filter shows ${plural(n.value, "L1")} holding ${a}, all Shared and clean. Nobody has data to give, so nobody is snooped.`;
    case "snoop": {
      const head = `${n.snoop === "invalidate" ? "An" : "A"} ${SNOOPS[n.snoop]} snoop to ${t}, for ${walking ? `the ${master.cpu ? "" : "SMMU's "}read of a level ${n.level} table entry` : `${m}'s ${REQUESTS[master.request]}`}`;
      if (n.found === "nowhere") return `${head}: it holds nothing.${state.config.filter ? "" : " With the filter off, every L1 is asked."}`;
      if (n.found === "write_back") return `${head} finds ${a} not in its L1 but in a write back still on its way. ${n.dirty ? "It takes the data from there" : "It takes the line from there"}${n.snoop === "read" ? ", and the write back goes on." : ", and the write back now has nothing to do."}`;
      const to = walking && !master.cpu ? "the SMMU" : m;
      const data = n.forwarded
        ? n.dirty ? `, and its data goes straight to ${to}` : `, and its clean data goes straight to ${to}`
        : n.dirty ? (state.masters[n.master].cpu ? ", and its data goes to the LLC" : "; its dirty data is discarded, since the DMA write replaces the whole line") : "";
      if (n.to === "owned") return `${head}: its ${STATES[n.from]} copy ${n.from === "owned" ? "stays" : "becomes"} Owned${data}. The line stays dirty and is shared, and this copy answers for it, so nothing is written back.`;
      if (n.from === n.to) return `${head}: its ${STATES[n.from]} copy stays${data}.`;
      return `${head}: its ${STATES[n.from]} copy becomes ${STATES[n.to]}${data}.`;
    }
    case "memory_read":
      return `Memory returns ${a}${n.set != null ? ", and the LLC keeps a copy" : ""}.`;
    case "memory_write": {
      const r = state.masters[n.master].request;
      if (!state.config.shared_llc && ["read_shared", "read_unique", "upgrade"].includes(r)) return `With no shared cache to keep the dirty data, it is written to memory.`;
      return `${a} is written to memory.`;
    }
    case "llc_write":
      return `The DMA data lands in the LLC, dirty. Memory is not written.`;
    case "fill":
      if (walking) return `${master.name}'s L1 takes ${a}, a line of the level ${n.level} table, as ${STATES[n.to]}.`;
      if (n.request === "upgrade") return `The upgrade is granted: ${m}'s ${STATES[n.from]} copy becomes Modified.`;
      if (n.to === "forward") return `${m}'s L1 takes ${a} as Forward: other L1s have it too, and this newest copy answers the next read.`;
      if (n.to === "shared" && state.config.protocol === "msi" && !state.masters.some((o, i) => i !== n.master && o.cpu && state.l1s[i].some((l) => l.addr === n.addr))) return `${m}'s L1 takes ${a} as Shared. No other L1 has it, but MSI has no Exclusive.`;
      if (n.to === "exclusive") return `${m}'s L1 takes ${a} as Exclusive: no other L1 has it.`;
      if (n.to === "shared") return `${m}'s L1 takes ${a} as Shared: another L1 has it too.`;
      return `${m}'s L1 takes ${a} as Modified.`;
    case "load_done":
      return n.wrong ? `${m} reads ${value(n.value)}, which is not what the latest store wrote: a bug in Snoopwalk.` : `${m} reads ${value(n.value)}.`;
    case "store_done":
      if (n.desc != null) return `${m} writes ${hex(n.desc)} into the level 3 entry for ${va}: ${meaning(n.desc, 3)}. Every TLB that holds the old translation keeps it until an invalidate reaches it.`;
      return `${m} writes ${value(n.value)}.`;
    case "dma_read_done":
      return n.wrong ? `${m} gets ${a}, out of date: a bug in Snoopwalk.` : `${m} gets the line at ${a}${n.va != null ? `, virtual ${va}` : ""}; its first word is ${value(n.value)}.`;
    case "tlb_hit":
      return `${translator(master)} finds ${va}'s page in its TLB: it maps to ${hex(n.addr)}${n.read_only ? ", read-only" : ""}.${verdict(n)}`;
    case "tlb_miss":
      return `${translator(master)} has no TLB entry for ${va}'s page, so it walks the page tables.`;
    case "walk_cache_hit":
      return `Its walk cache holds the level ${n.level} entry for ${va}, so the walk starts at the level ${n.level + 1} table, at ${hex(n.addr)}, and skips ${plural(n.level + 1, "read")}.`;
    case "walk_read": {
      const how = master.cpu ? `through ${master.name}'s L1, like a load` : "sent to the LLC as a DMA read, ordered and snooped like any other";
      return `The walk reads the level ${n.level} entry for ${va}: entry ${tableIndex(n.va, n.level)} of its table, at ${a}, ${how}.`;
    }
    case "walk_step":
      return `The level ${n.level} entry at ${a} reads ${hex(n.desc)}: ${meaning(n.desc, n.level)}.`;
    case "tlb_fill":
      return `The walk's translation reaches the TLB: ${va}'s page maps to ${hex(n.addr)}${n.read_only ? ", read-only" : ""}.${verdict(n)}`;
    case "fault": {
      const why = n.fault === "permission" ? "the page is read-only" : `the level ${n.level} entry is not valid, so nothing is mapped there`;
      return master.cpu
        ? `${m}'s access to ${va} faults: ${why}. The CPU takes the fault and goes on with its next statement.`
        : `The SMMU aborts ${m}'s transfer at ${va}: ${why}. It records the fault in its event queue for software to read.`;
    }
    case "walk_dropped":
      return `The walk's translation for ${va} is ready, but an invalidate has run since the walk began. Under epoch the fill is thrown away and the walk starts again.`;
    case "drain_waits": {
      const where = n.domain === "smmu" ? "the SMMU" : "the CPUs' MMUs";
      return n.value != null
        ? `The invalidate for ${va} reaches ${where} while ${plural(n.value, "walk")} ${n.value === 1 ? "is" : "are"} in flight. Under drain it waits for ${n.value === 1 ? "it" : "them"} to finish, and no new walk starts until it has run.`
        : `${m}'s TLB misses on ${va}, but an invalidate is draining ${where}: the walk waits until it has run.`;
    }
    case "invalidate":
      return n.domain === "cpus"
        ? `${m}'s TLBI for ${va} reaches every CPU's MMU and removes ${entries(n.value)} from their TLBs and walk caches. The SMMU is not told.`
        : `${m}'s CMD_TLBI_NH_VA for ${va} runs in the SMMU and removes ${entries(n.value)} from its TLB and walk cache.`;
    case "invalidate_done":
      return n.domain === "cpus"
        ? `The DSB completes: every CPU's MMU has dropped ${va}'s old translation.`
        : `CMD_SYNC completes: software may now rely on the SMMU having dropped ${va}'s old translation, and reuse the old page.`;
    case "dma_write_done":
      return `${m}'s write of ${a} is done.`;
    case "finished":
      return `${m} has no more to do.`;
    default:
      return n.kind;
  }
}

export const TERMS = [
  ["Line", "The unit a cache holds and coherence tracks: one line size for the whole system here."],
  ["Set and way", "An address picks one set; the line can sit in any of its ways. A full set has to give a way up."],
  ["MESI", "An L1's copy is Modified (the only copy, newer than memory), Exclusive (the only copy, clean), Shared (one of several, clean) or Invalid."],
  ["MSI", "MESI without Exclusive. A line read first is Shared even when no other L1 has it, so its first store costs an upgrade."],
  ["MOESI", "MESI with Owned: a dirty line another L1 reads stays dirty in the first L1, which hands the data over itself. Nothing is written back until the Owned copy leaves."],
  ["MESIF", "MESI with Forward: of the clean copies of a line, the newest answers reads with its data, so a read finds the line in a neighbour's L1 even when the LLC has dropped it."],
  ["Forwarding", "A snooped L1 sending its data straight to the requester, rather than through the LLC."],
  ["Snoop", "A message from the LLC to an L1 about its copy of a line: share it, invalidate it, or only hand over its data."],
  ["Snoop filter", "The LLC's record of which L1s may hold each line, so that it snoops only those."],
  ["Inclusive", "Every line in an L1 is also in the LLC. An LLC that evicts a line has to remove it from the L1s too: a back-invalidation."],
  ["Write back", "A Modified line leaving an L1 carries its data to the LLC."],
  ["Upgrade", "A store to a Shared line asks for the other copies to go, without asking for the data."],
  ["Page table walk", "Reading a virtual address's table entries, one level at a time, to find its physical page. Here each read is an ordinary memory read, through the caches."],
  ["TLB", "A small cache of finished translations, one entry a page. A hit needs no walk."],
  ["Walk cache", "A cache of the table entries above the last level, so a walk for a nearby page can start lower down."],
  ["SMMU", "The MMU for masters that are not CPUs. Here one SMMU translates for every DMA engine, with its own TLB and walk cache, and records faults in an event queue."],
  ["Invalidate", "Software's word that a mapping changed: TLBI and DSB for the CPUs, CMD_TLBI and CMD_SYNC for the SMMU. Nothing invalidates a TLB by itself when a table is written."],
  ["Walk race", "A walk that read an entry before it changed can fill the TLB after the invalidate ran. broken lets it; drain holds the invalidate until walks in flight finish; epoch drops a fill that began before the invalidate."],
];

export const LEFT_OUT = [
  ["One request per master", "Each master waits for one load, store or line of DMA before it starts the next. No store buffers, prefetchers or out-of-order cores."],
  ["No memory-ordering model", "Each master's requests are in program order, so there are no barriers."],
  ["One LLC", "No slices or mesh: one home for every line, so the point that orders requests is in view."],
  ["An exact filter", "The filter knows every line, so it never evicts. Real filters are smaller."],
  ["Whole-line DMA writes", "A DMA write covers whole lines. Partial lines, which need a read-modify-write at the LLC, are left for later."],
  ["Made-up latencies", "Ticks for each part, set by the program. No real part's numbers."],
  ["One stage, one address space", "No stage-2 translation, no ASIDs or VMIDs: every CPU runs in one address space, and the SMMU uses it or its own."],
  ["No block mappings", "Every mapping is a 4K page. A 2M or 1G block could not point inside 256K of memory."],
  ["No stream table", "Each DMA engine is a stream that translates or bypasses. Stream table entries, context descriptors and their caches are left out, and so is the command queue in memory."],
  ["No ATS", "A device keeps no translations of its own."],
  ["Page-table writes go straight to memory", "A remap stores to its table entry by physical address. A kernel would use a mapping of its own."],
];
