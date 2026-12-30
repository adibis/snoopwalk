# One CPU reads a virtual address. Its TLB is empty, so the MMU walks the
# page tables: four levels, each an ordinary read through cpu0's L1.
translate on
cpus 1
l1 4K ways 8         # room for the tables and the page: see Walks share the caches
llc 16K ways 8
map 0x400000 0x8000

cpu0 load 0x400010
cpu0 load 0x400014    # the same page: the TLB has it now
