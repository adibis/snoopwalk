# Three CPUs and no shared cache. cpu0 writes a line, then cpu1 and cpu2 read
# it.
protocol moesi
llc none
cpus 3

cpu0 store 0x2000 5       # Modified in cpu0's L1
cpu1 wait 40
cpu1 load 0x2000          # cpu0 hands over the 5 and keeps it, Owned
cpu2 wait 80
cpu2 load 0x2000          # cpu0 answers again: memory is never written
