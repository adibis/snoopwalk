# One CPU and a small L1: 1K, two ways, 64-byte lines, so 8 sets.
cpus 1
l1 1K ways 2 lru

cpu0 load 0x0
cpu0 load 0x4       # the same line: a hit
cpu0 load 0x400     # 1K further on, and set 0 again: the other way
cpu0 load 0x0       # a hit, which makes 0x400 the older line of the set
cpu0 load 0x800     # set 0 a third time: the older line, 0x400, goes
cpu0 load 0x400     # so this misses
