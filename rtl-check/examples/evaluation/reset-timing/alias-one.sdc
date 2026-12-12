# Ignore the lane 1 asynchronous clear only for core-to-core recovery.
set_false_path -setup -from [get_clocks core] -through [get_pins {capture[1]~reg0|clrn}] -to [get_clocks core]
