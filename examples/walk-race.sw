# The SMMU's walk reads the old entry. Before its translation reaches the
# TLB, cpu0 remaps the page and invalidates it in the SMMU. What happens to
# the late fill is the walk_race setting.
translate on
cpus 1
dmas 1
walk_race broken
latency fill 300     # the walk's last step, held, as a test would hold it
map 0x400000 0x8000

dma0 read 0x400000 4
cpu0 wait 140
cpu0 remap 0x400000 0x9000
cpu0 smmu_tlbi 0x400000
dma0 wait 10
dma0 read 0x400000 4
