# cpu0's L1 holds one line. It writes 0x0, then loads 0x40, which pushes the
# Modified 0x0 out just as cpu1's read of 0x0 is at the LLC.
cpus 2
l1 64 ways 1

cpu0 store 0x0 3
cpu0 wait 15
cpu0 load 0x40
cpu1 wait 37
cpu1 load 0x0
