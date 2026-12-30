# Two CPUs hold one line Shared, and both store to it at the same tick.
cpus 2

cpu0 load 0x1000
cpu1 load 0x1000
cpu0 wait 112
cpu1 wait 100
cpu0 store 0x1000 1   # both see Shared and send an upgrade
cpu1 store 0x1000 2
cpu0 wait 60
cpu0 load 0x1000      # the last store wins
