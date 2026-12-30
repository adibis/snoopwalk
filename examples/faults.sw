# Three accesses the tables do not allow: an address with no mapping, and
# a write to a read-only page from a CPU and from a DMA engine.
translate on
cpus 1
dmas 1
l1 4K ways 8
llc 16K ways 8
map 0x400000 0x8000 ro

cpu0 load 0x401000              # no mapping
cpu0 store 0x400000 1           # read-only
cpu0 load 0x400000
dma0 wait 200
dma0 write 0x400000 64 5        # the SMMU aborts it, and records an event
