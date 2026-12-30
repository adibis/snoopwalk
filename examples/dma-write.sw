# Two CPUs hold copies of a buffer; a DMA engine writes it, as a NIC
# receiving data would, and then a CPU reads what arrived.
cpus 2
dmas 1
dma_writes memory

cpu0 load 0x3000
cpu1 load 0x3000
cpu0 store 0x3040 9
dma0 wait 80
dma0 write 0x3000 128 0xCAFE0001   # every cached copy has to go first
cpu1 wait 260
cpu1 load 0x3000
