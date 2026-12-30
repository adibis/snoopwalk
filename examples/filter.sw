# Four CPUs; one writes a line, then the other three read it.
cpus 4

cpu0 store 0x1000 5
cpu1 wait 40
cpu1 load 0x1000      # one snoop, to cpu0, which has it Modified
cpu2 wait 80
cpu2 load 0x1000      # two holders: both Shared, so nobody is snooped
cpu3 wait 120
cpu3 load 0x1000
