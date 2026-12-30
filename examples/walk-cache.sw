# Three pages next to each other, and one far away. The walk cache keeps
# the table entries above the last level, so a neighbour's walk is short.
translate on
cpus 1
l1 4K ways 8
llc 16K ways 8
map 0x400000 0x8000
map 0x401000 0x9000
map 0x402000 0xA000
map 0x7F00000000 0xB000

cpu0 load 0x400000
cpu0 load 0x401000
cpu0 load 0x402000
cpu0 load 0x7F00000000   # shares only the level 0 entry
