# A CPU writes a buffer, and a DMA engine reads it, as a NIC sending it would.
cpus 1
dmas 1

cpu0 store 0x2000 11
cpu0 store 0x2040 22
dma0 wait 60
dma0 read 0x2000 128    # two lines, each Modified in cpu0's L1
