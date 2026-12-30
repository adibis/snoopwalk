# A CPU writes a buffer at a virtual address, and a DMA engine reads it
# through the SMMU, which walks the same tables the CPU uses.
translate on
cpus 1
dmas 1
l1 4K ways 8
llc 16K ways 8
map 0x400000 0x8000

cpu0 store 0x400000 11
cpu0 store 0x400040 22
dma0 wait 200
dma0 read 0x400000 128
