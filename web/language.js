// SPDX-License-Identifier: MIT

// The statements a program is made of, as the guide lists them, and where a
// new one belongs. A test holds this list against the parser.

// "add" is the line the guide adds, and "initial" reads the default from the
// configuration.
export const STATEMENTS = [
  ["CPUs", "A CPU does one load or store at a time, each of four bytes, in the order written. Different CPUs run at once.", [
    { form: "cpu0 load A", add: "cpu0 load 0x1000", says: "Load the word at address A, a multiple of 4." },
    { form: "cpu0 store A V", add: "cpu0 store 0x1000 7", says: "Store the value V at A." },
    { form: "… repeat N stride S", add: "cpu1 load 0x8000 repeat 16 stride 64", says: "At the end of a load or store: do it N times, S bytes further each time. Streams through a cache." },
    { form: "cpu0 wait T", add: "cpu0 wait 50", says: "Let T ticks pass before the next statement." },
  ]],
  ["DMA engines", "No cache of their own. Add them with dmas.", [
    { form: "dma0 read A N", add: "dma0 read 0x2000 64", says: "Read N bytes from A, a line at a time, wherever the latest copy is." },
    { form: "dma0 write A N V", add: "dma0 write 0x2000 64 0x55", says: "Write V into every word of N bytes from A. Whole lines only: A and N are multiples of the line size." },
    { form: "dma0 wait T", add: "dma0 wait 50", says: "Let T ticks pass." },
  ]],
  ["Settings", "Settings may go anywhere, and apply to the whole run.", [
    { form: "protocol P", add: "protocol moesi", says: "The coherence protocol: msi, mesi, moesi or mesif.", initial: (c) => c.protocol },
    { form: "cpus N", add: "cpus 4", says: "CPUs, each with its own L1: 1 to 4.", initial: (c) => c.cpus },
    { form: "dmas N", add: "dmas 1", says: "DMA engines: up to 8 masters in all.", initial: (c) => c.dmas },
    { form: "line N", add: "line 32", says: "Bytes in a line, for every cache: 16, 32, 64 or 128.", initial: (c) => c.line },
    { form: "l1 SIZE ways N [policy]", add: "l1 1K ways 2 lru", says: "Each L1's size and ways. The policy is lru, fifo or plru.", initial: (c) => `${c.l1.bytes / 1024}K ways ${c.l1.ways} ${c.l1.policy}` },
    { form: "llc SIZE ways N [policy]", add: "llc 8K ways 4 lru", says: "The shared LLC's size and ways, at most 64K. llc none leaves it out: dirty data an L1 gives up then goes to memory.", initial: (c) => (c.shared_llc ? `${c.llc.bytes / 1024}K ways ${c.llc.ways} ${c.llc.policy}` : "none") },
    { form: "filter on|off", add: "filter off", says: "With the snoop filter off, every request snoops every other L1.", initial: (c) => (c.filter ? "on" : "off") },
    { form: "inclusive on|off", add: "inclusive off", says: "Whether the LLC keeps a copy of every line the L1s hold, and pulls theirs when it evicts its own.", initial: (c) => (c.inclusive ? "on" : "off") },
    { form: "dma_writes llc|memory", add: "dma_writes llc", says: "Where a DMA write leaves its line.", initial: (c) => (c.dma_allocate ? "llc" : "memory") },
    { form: "latency PART T", add: "latency memory 40", says: "Ticks for l1, hop (to or from the LLC), llc, snoop, memory, tlb (a TLB lookup) or fill (from a walk's last read to its TLB fill).", initial: (c) => Object.entries(c.latency).map(([k, v]) => `${k} ${v}`).join(", ") },
  ]],
  ["Translation", "With translate on, CPUs and DMA engines use virtual addresses. Each CPU's MMU and the DMA engines' shared SMMU translate them by walking page tables in memory: 4K pages, four levels, the Arm layout.", [
    { form: "translate on|off", add: "translate on", says: "Whether addresses are virtual.", initial: (c) => (c.translate ? "on" : "off") },
    { form: "map VA PA [ro]", add: "map 0x400000 0x8000", says: "Map the 4K virtual page VA to the physical page PA, before the run. ro makes it read-only. The SMMU uses these tables too, unless the program gives it its own with iomap." },
    { form: "iomap VA PA [ro]", add: "iomap 0x400000 0x9000", says: "A map in the SMMU's own tables, for the DMA engines alone." },
    { form: "bypass dmaN", add: "bypass dma0", says: "The DMA engine's addresses are physical: its stream bypasses the SMMU." },
    { form: "tlb N", add: "tlb 2", says: "Entries in each TLB, 0 to 16.", initial: (c) => String(c.tlb) },
    { form: "walk_cache N", add: "walk_cache 0", says: "Entries in each walk cache, which keeps table entries above the last level, 0 to 16.", initial: (c) => String(c.walk_cache) },
    { form: "walk_race P", add: "walk_race epoch", says: "What stops a walk an invalidate overtook from filling the TLB after it: broken (nothing), drain or epoch.", initial: (c) => c.walk_race },
    { form: "cpu0 remap VA PA [ro]", add: "cpu0 remap 0x400000 0x9000", says: "Store a new page entry for VA, as the kernel would: an ordinary store, through the CPU's L1. The TLBs keep the old translation until an invalidate reaches them." },
    { form: "cpu0 unmap VA", add: "cpu0 unmap 0x400000", says: "Store an entry that is not valid." },
    { form: "cpu0 tlbi VA", add: "cpu0 tlbi 0x400000", says: "Invalidate VA in every CPU's TLB and walk cache, and wait for it: TLBI VAE1IS and DSB. The SMMU is not told." },
    { form: "cpu0 smmu_tlbi VA", add: "cpu0 smmu_tlbi 0x400000", says: "Invalidate VA in the SMMU, and wait for it: CMD_TLBI_NH_VA and CMD_SYNC." },
  ]],
];

export const WRITING = "One statement a line. # starts a comment. A number may be hexadecimal after 0x, and a size may end in K. Memory is 256K, so physical addresses go up to 0x3FFFF. It starts with every word holding its own address, so a load shows where its data came from. With translate on, the page tables take pages at the top of memory, from 0x3F000 down.";

const isMaster = (word) => /^(cpu|dma)[0-7]$/.test(word ?? "");
const SETTINGS = new Set(STATEMENTS.flatMap(([, , list]) => list.map((s) => s.add.split(" ")[0])).filter((word) => !isMaster(word)));
// Settings a program may give more than once.
const MANY = new Set(["map", "iomap", "bypass"]);
const words = (line) => line.split("#")[0].trim().split(/\s+/).filter(Boolean);

/** The kinds of statement a program uses, sorted: only words the language
    knows, so whatever else a reader types never leaves the page. */
export function verbs(source) {
  return [...new Set(source.split("\n").map(words).map(([first, second]) => (isMaster(first) ? `${first.slice(0, 3)} ${second ?? ""}`.trim() : first))
    .filter((verb) => SETTINGS.has(verb) || /^(cpu|dma) (load|store|read|write|wait|remap|unmap|tlbi|smmu_tlbi)$/.test(verb)))].sort();
}

/** Adds a statement where it belongs: a setting replaces one already given or
    goes after the others; a master's statement goes last. Returns the new
    text and the index of the added line. */
export function addStatement(source, statement) {
  const lines = source.trim() === "" ? [] : source.split("\n");
  const [verb] = words(statement);
  if (SETTINGS.has(verb)) {
    const given = MANY.has(verb) ? -1 : lines.findIndex((line) => words(line)[0] === verb && (verb !== "latency" || words(line)[1] === words(statement)[1]));
    if (given >= 0) {
      lines[given] = statement;
      return { text: lines.join("\n"), line: given };
    }
    const after = lines.findLastIndex((line) => SETTINGS.has(words(line)[0]));
    lines.splice(after + 1, 0, statement);
    return { text: lines.join("\n"), line: after + 1 };
  }
  lines.push(statement);
  return { text: lines.join("\n"), line: lines.length - 1 };
}

/** Makes one of the changes suggested beside an example: "lines" maps a line,
    however it is spaced, to what takes its place, and "add" is a statement. */
export function change(source, { lines = {}, add }) {
  const plain = (line) => words(line).join(" ");
  const left = new Map(Object.entries(lines));
  const text = source.trimEnd().split("\n").flatMap((line) => {
    if (!left.has(plain(line))) return [line];
    const to = left.get(plain(line));
    left.delete(plain(line));
    return to === null ? [] : to.split("\n");
  }).join("\n");
  if (left.size > 0) throw new Error(`the program has no line ${[...left.keys()].join(", ")}`);
  return add ? addStatement(text, add).text : text;
}
