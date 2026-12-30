# cpu0 points a page somewhere new: a store to its level 3 entry, which
# stays Modified in cpu0's L1. The SMMU's walk has to fetch it from there.
translate on
cpus 1
dmas 1
l1 4K ways 8
llc 16K ways 8
map 0x400000 0x8000

cpu0 remap 0x400000 0x9000
dma0 wait 200
dma0 read 0x400000 64
