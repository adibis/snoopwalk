# cpu0 moves a buffer to a new page and invalidates the CPUs' TLBs, but
# never the SMMU's. The DMA engine goes on reading the old page.
translate on
cpus 1
dmas 1
l1 4K ways 8
llc 16K ways 8
map 0x400000 0x8000

cpu0 load 0x400000              # each TLB now holds the mapping
dma0 read 0x400000 64
cpu0 wait 300
cpu0 remap 0x400000 0x9000
cpu0 tlbi 0x400000
cpu0 store 0x400000 7           # lands in the new page, 0x9000
dma0 wait 600
dma0 read 0x400000 64
