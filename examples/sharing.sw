# Two CPUs read one line, then one of them writes it.
cpus 2

cpu0 load 0x1000      # no other L1 has the line: Exclusive
cpu1 wait 40
cpu1 load 0x1000      # cpu0's copy is snooped: both end Shared
cpu1 wait 20
cpu1 store 0x1000 7   # Shared is not enough to write: an upgrade
cpu0 wait 100
cpu0 load 0x1000      # the 7 comes from cpu1's Modified copy
