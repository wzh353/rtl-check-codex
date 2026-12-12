# Ignore paths between modes. Paths in each mode must still be checked.
set_clock_groups -asynchronous -group [get_clocks core] -group [get_clocks slow]
