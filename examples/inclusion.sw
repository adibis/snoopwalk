# cpu0 keeps two lines in its L1. cpu1 then streams 1K through a 1K LLC.
cpus 2
l1 256 ways 2 lru
llc 1K ways 2 lru
inclusive on

cpu0 load 0x0
cpu0 load 0x40
cpu1 wait 60
cpu1 load 0x8000 repeat 16 stride 64
cpu0 wait 600
cpu0 load 0x0    # is it still in cpu0's L1?
cpu0 load 0x40
