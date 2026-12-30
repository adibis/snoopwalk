# One CPU updates three lines: a load, then a store, to each.
protocol msi
cpus 2

cpu0 load 0x1000          # no other L1 has it, but MSI has no Exclusive: Shared
cpu0 store 0x1000 1       # Shared does not allow a write: an upgrade
cpu0 load 0x1040
cpu0 store 0x1040 2
cpu0 load 0x1080
cpu0 store 0x1080 3
