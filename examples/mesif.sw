# Three CPUs read one line. The LLC is small and not inclusive, so it drops
# the line in between.
protocol mesif
cpus 3
l1 256 ways 2
llc 1K ways 1
inclusive off

cpu0 load 0x0             # Exclusive in cpu0's L1
cpu1 wait 40
cpu1 load 0x0             # cpu0 answers: cpu1's copy is Forward, cpu0's Shared
cpu2 wait 80
cpu2 load 0x400           # takes the LLC's only way in set 0: 0x0 leaves the LLC
cpu2 load 0x0             # cpu1's Forward copy answers, not memory
