# Two CPUs read the same virtual page. The tables are memory like any
# other, so the second walk finds them in the LLC.
translate on
cpus 2
llc 8K ways 8
map 0x400000 0x8000

cpu0 load 0x400000
cpu1 wait 200
cpu1 load 0x400000
