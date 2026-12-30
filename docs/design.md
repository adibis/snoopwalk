# Snoopwalk design

Snoopwalk is a step-by-step model of an SoC memory system: several masters
sharing one last-level cache, the coherence protocol that keeps their copies
in step, and the address translation in front of it. It is the
companion to [chipdv.io](https://chipdv.io), the way Verboce is to rnic.io.
The name is the two things it shows: a cache being snooped, and a page table
being walked.

This file says what the model contains and why. The README says how to run
it, and the page's Guide lists every statement a program can use.

## What a reader should be able to see

Every choice below serves one of these. A feature that makes none of them
visible is out.

1. Where an address lands: its tag, set and offset, for the cache sizes the
   reader chose, and why two addresses that look far apart fight over one
   set.
2. What a miss costs: which structures it passes through, which other
   masters it disturbs, and how many ticks each part takes.
3. How the copies stay in step: every state change in every cache, the
   request that caused it and the snoops it sent, under MSI, MESI, MOESI or
   MESIF.
4. What a DMA master does to the CPUs' caches, with no cache of its own: a
   read that has to fetch a dirty line from a CPU, a write that has to
   remove every copy.
5. What a shared cache does to its users: one master's traffic evicting
   another's lines, and, with an inclusive cache, pulling them out of the
   L1s too.
6. Races that only exist because there is more than one master: two stores
   to one shared line, a write-back crossing a snoop.
7. What translation costs and where it meets the caches: a walk's reads
   going through the same L1s and LLC as data, an SMMU walk snooping a
   table entry out of a CPU's cache, a TLB holding a mapping software has
   changed, and a walk that an invalidate overtakes.

## The system

```
 cpu0   cpu1  ...  cpu3     dma0  ...           up to 8 masters, at most 4 CPUs
  |      |          |        |
 L1     L1         L1        |                  one private L1 per CPU
  |      |          |        |
 ==================================  interconnect, point of coherence
              shared LLC + snoop filter
                    |
                  memory
```

- **Masters.** Up to 8, of which 1 to 4 are CPUs and the rest DMA engines.
  Each master has at most one request outstanding and runs its own lines of
  the program in order. Different masters run at the same time, so their
  requests can race.
- **L1.** One per CPU, a data cache only: size, ways and replacement are
  set by the program, the line size is the system's. Write-back and
  write-allocate, because MESI needs both.
- **DMA engines.** No cache. A DMA read takes the current data wherever it
  is, including from a CPU that holds the line modified, and leaves every
  copy where it was. A DMA write of whole lines removes every cached copy;
  whether the written line is then kept in the LLC or sent to memory is a
  setting, because both exist in real SoCs and the difference shows on the
  next CPU read.
- **Shared LLC.** Size, ways and replacement set by the program. It is the
  point of coherence: every request for a line is ordered there, and
  requests for different lines proceed independently.
- **Snoop filter.** The LLC records, for each line, which L1s may hold it.
  With the filter on, a request snoops only those; with it off, every
  request snoops every other L1. The count of snoops is the visible
  difference. The filter is exact and covers all of memory, so it never
  evicts; a filter with its own capacity is a later candidate. It also
  knows that two or more holders can only both be Shared, so a read of
  such a line snoops nobody.
- **Inclusion.** Inclusive (every line in an L1 is also in the LLC) or not.
  An inclusive LLC that evicts a line has to remove it from every L1 that
  holds it, a back-invalidation, which is how one master's streaming evicts
  another's working set.
- **Memory.** Real bytes, a few tens of KB. Loads return the value the
  latest store left, so a coherence bug would show as a wrong number.

## The protocol

The L1s run one of four protocols, chosen with the `protocol` setting, so
that one program can be run under each and the runs compared:

| Protocol | States | What it changes |
|---|---|---|
| MSI | M S I | No Exclusive: a line read first is Shared even with no other holder, so its first store needs an upgrade. |
| MESI | M E S I | The default. A sole reader gets Exclusive and may store without asking. |
| MOESI | M O E S I | A snooped Modified line becomes Owned: dirty and shared. The Owned copy answers reads with its data and is written back only when it leaves, so the LLC's copy can be out of date. |
| MESIF | M E S I F | A read that finds other holders gets Forward, and the copy that answered drops to Shared. The Forward copy answers reads with its data, so a line the LLC has dropped comes from a neighbour, not memory. |

`llc none` leaves the shared cache out. The home still orders requests for
each line and the snoop filter still tracks copies, but no data is kept:
reads that no L1 answers go to memory, and dirty data an L1 gives up is
written to memory. That is where MOESI's Owned state pays, and the page's
first tab runs every program under all four protocols so the difference
shows in numbers.

The snoop filter records which copy answers for a line (any state but
Shared), as a directory records an owner, and sends a read only to that
copy; Shared copies are clean and are not snooped by a read. Data a snoop
returns goes straight to the requester when the copy that gave it stays
responsible for the line (Owned, Forward, or any copy for a DMA read);
dirty data from a copy that gives up responsibility goes to the LLC, which
turns dirty.

The requests an L1 or a DMA engine sends to the LLC are
named by what they ask for, in hardware voice, with the AMBA CHI name each
one corresponds to in the docs, not in the model:

| Request | Sent by | When | CHI analogue |
|---|---|---|---|
| read shared | L1 | load miss | ReadShared |
| read unique | L1 | store miss | ReadUnique |
| upgrade | L1 | store to a line held Shared, Owned or Forward | CleanUnique |
| write back | L1 | evicting a Modified or Owned line | WriteBackFull |
| evict | L1 | evicting a clean line, so the filter stays exact | Evict |
| DMA read | DMA | coherent read, no allocation in the requester | ReadOnce |
| DMA write | DMA | coherent write of whole lines | WriteUnique |

Snoops the LLC sends to an L1: **share** (give data if dirty, keep a Shared
copy), **invalidate** (drop the copy, give data if dirty) and **read**
(give data if dirty, keep the copy as it was, for a DMA read).

An upgrade that loses a race, because another master's store invalidated
the line first, arrives at the LLC from an L1 that no longer holds the line.
The LLC answers it as a read unique. That case is one of the reasons the
model exists, so it is shown rather than hidden.

## Translation

`translate on` makes every address in the program virtual. Each CPU has an
MMU, a TLB and a walk cache; the DMA engines share one SMMU with its own
TLB and walk cache, and a DMA engine named in `bypass` keeps physical
addresses.

```
 cpu0 ... cpu3            dma0 ...
  |         |               |
 MMU       MMU     SMMU (one, for every DMA engine)
  |         |               |
 L1        L1               |
  |         |               |
 ======== interconnect, shared LLC, memory (the tables live here) ========
```

- **Tables.** Arm's layout with a 4K granule: four levels, 48-bit virtual
  addresses, 8-byte descriptors carrying valid, table or page, read-only,
  the access flag and the output address. The program's `map` statements
  build them into memory before the run, from 0x3F000 downwards, a page per
  table. The SMMU uses the CPUs' tables, as with shared virtual
  addressing, unless the program gives it its own with `iomap`.
- **Walks are memory reads.** A CPU's walk reads each entry through its own
  L1, as a load. The SMMU's walk reads each entry as a DMA read at the LLC,
  so it snoops like any DMA read: an entry a CPU has just written is
  fetched from that CPU's L1. Every walk read is checked against the latest
  data, like a load.
- **TLB and walk cache.** Fully associative, least recently used, 0 to 16
  entries each. The TLB holds finished translations, a page each; the walk
  cache holds entries from levels 0 to 2, so a nearby page's walk starts
  lower down. No negative entries: a fault is walked again next time.
- **Faults.** An entry that is not valid, or a write to a read-only page.
  A CPU takes the fault and goes on with its next statement. The SMMU aborts
  the DMA transfer and records an event in its queue.
- **Changing a mapping.** `remap` and `unmap` store a new level 3 entry
  through the CPU's L1. No TLB notices: the hardware does not snoop
  translation caches. `tlbi` invalidates by address in every CPU's TLB and
  walk cache and waits, as TLBI VAE1IS and DSB do; it does not reach the
  SMMU, as when the SMMU does not take part in broadcast maintenance.
  `smmu_tlbi` is CMD_TLBI_NH_VA and CMD_SYNC.
- **The walk race.** A walk that read an entry before a remap can fill its
  TLB after the invalidate ran. `latency fill` sets the time from a walk's
  last read to its fill, the window a test would hold open. `walk_race`
  picks what closes it: `broken` (nothing), `drain` (the invalidate waits
  for walks in flight and holds new ones back) or `epoch` (each walk
  carries the count of invalidates at its start, and a fill with an old
  count is dropped and the walk done again).
- **The rule the check enforces.** A translation the tables no longer give
  may be used until an invalidate for its page has completed in that
  domain; after that, never. Under `broken` the page shows the violation;
  under `drain` and `epoch` it stops the run as a model bug, and random
  programs are run against it.

## Time

Ticks, not nanoseconds: L1 lookup, LLC lookup, snoop, and memory each take a
set number. A step is one event: a lookup, a message arriving, a state
change. As in Verboce there is no event queue: each step works out the
earliest thing that can happen from the current state, and going back means
running again from the start, which is exact because nothing is random.
Replacement is LRU, FIFO or tree pseudo-LRU; there is no random policy.

## The core's rules

Taken from Verboce, for the same reasons:

- The core allocates nothing and uses no operating-system interface, so the
  same code runs in the tests and in the browser.
- Fixed upper bounds everywhere: 8 masters, 4 CPUs, caches of at most
  64 KB, lines of 16 to 128 bytes, ways up to 16.
- Anything the page shows that can be worked out from the state is worked
  out in the core, so the page cannot disagree with it.
- Every program shown to readers is run by the tests.

## Stages

1. **Caches and coherence.** Everything above. Done when every behaviour in
   "What a reader should be able to see" has an example program, and the
   tests check that every load returns the value of the latest store.
2. **Translation.** Everything in "Translation" above. Candidates for a
   later round: the Stream Table and Context Descriptors with their caches
   and CMD_CFGI, a command queue that lives in memory, leaf-only
   invalidates, stage-2 translation, and ATS.
3. **RDMA-shaped masters.** A DMA engine driven the way an RNIC drives
   one: a stream of incoming writes landing in a CPU's buffer, and the
   choice of keeping them in the LLC or not.

Stage 3 gets its own design pass before it starts.

## What it leaves out

- Instruction caches, prefetchers, store buffers and out-of-order cores.
  Every CPU here does one load or store at a time.
- Memory-ordering models. Each master's requests are in program order;
  there are no barriers to get wrong, because there is nothing to reorder.
- Multiple LLC slices, a mesh, and directory caches smaller than the LLC.
  One home for every line keeps the ordering point visible.
- Partial-line DMA writes, which need a read-modify-write at the LLC. A
  candidate once stage 1 is done.
- Any vendor's actual latencies or sizes.
- For translation: ASIDs and VMIDs, block mappings (a 2M block could not
  point inside 256K of memory), hardware updates of the access and dirty
  flags, and the kernel's own mapping of the tables, so a remap stores to
  its entry by physical address.
